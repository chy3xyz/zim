-- Real incremental sync: per-(scope, owner) monotonic version heads plus a
-- compact change log. Triggers write both in the same transaction as the
-- business row, so deletes (which timestamps can never represent) are visible.

CREATE TABLE IF NOT EXISTS sync_heads (
    scope      TEXT NOT NULL,
    owner_key  TEXT NOT NULL,
    version    BIGINT NOT NULL DEFAULT 1,
    version_id TEXT NOT NULL DEFAULT gen_random_uuid()::text,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (scope, owner_key)
);

CREATE TABLE IF NOT EXISTS sync_changes (
    scope       TEXT NOT NULL,
    owner_key   TEXT NOT NULL,
    entity_id   TEXT NOT NULL,
    state       SMALLINT NOT NULL, -- 1 insert, 2 delete, 3 update
    version     BIGINT NOT NULL,
    sort_change BOOLEAN NOT NULL DEFAULT FALSE,
    changed_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (scope, owner_key, entity_id)
);

CREATE INDEX IF NOT EXISTS idx_sync_changes_lookup
    ON sync_changes(scope, owner_key, version);

DROP FUNCTION IF EXISTS zim_sync_change(TEXT, TEXT, TEXT, SMALLINT, BOOLEAN);

CREATE OR REPLACE FUNCTION zim_sync_change(
    p_scope TEXT,
    p_owner TEXT,
    p_entity TEXT,
    p_state INTEGER,
    p_sort BOOLEAN DEFAULT FALSE
) RETURNS VOID AS $$
DECLARE
    v_version BIGINT;
    v_id TEXT;
BEGIN
    INSERT INTO sync_heads(scope, owner_key, version, version_id)
    VALUES (p_scope, p_owner, 1, gen_random_uuid()::text)
    ON CONFLICT (scope, owner_key) DO UPDATE
        SET version = sync_heads.version + 1, updated_at = NOW()
    RETURNING version, version_id INTO v_version, v_id;

    INSERT INTO sync_changes(scope, owner_key, entity_id, state, version, sort_change)
    VALUES (p_scope, p_owner, p_entity, p_state, v_version, p_sort)
    ON CONFLICT (scope, owner_key, entity_id) DO UPDATE
        SET state = EXCLUDED.state,
            version = EXCLUDED.version,
            sort_change = EXCLUDED.sort_change,
            changed_at = NOW();
END;
$$ LANGUAGE plpgsql;

-- friends ---------------------------------------------------------------
CREATE OR REPLACE FUNCTION zim_friend_sync_trigger() RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM zim_sync_change('friend', OLD.owner_user_id, OLD.friend_user_id, 2, FALSE);
        RETURN OLD;
    ELSIF TG_OP = 'INSERT' THEN
        PERFORM zim_sync_change('friend', NEW.owner_user_id, NEW.friend_user_id, 1, FALSE);
        RETURN NEW;
    ELSE
        PERFORM zim_sync_change('friend', NEW.owner_user_id, NEW.friend_user_id, 3,
            NEW.is_pinned IS DISTINCT FROM OLD.is_pinned);
        RETURN NEW;
    END IF;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS zim_friend_sync ON friends;
CREATE TRIGGER zim_friend_sync AFTER INSERT OR UPDATE OR DELETE ON friends
    FOR EACH ROW EXECUTE FUNCTION zim_friend_sync_trigger();

-- blacks ---------------------------------------------------------------
CREATE OR REPLACE FUNCTION zim_black_sync_trigger() RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM zim_sync_change('black', OLD.owner_user_id, OLD.block_user_id, 2, FALSE);
        RETURN OLD;
    ELSIF TG_OP = 'INSERT' THEN
        PERFORM zim_sync_change('black', NEW.owner_user_id, NEW.block_user_id, 1, FALSE);
        RETURN NEW;
    ELSE
        PERFORM zim_sync_change('black', NEW.owner_user_id, NEW.block_user_id, 3, FALSE);
        RETURN NEW;
    END IF;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS zim_black_sync ON blacks;
CREATE TRIGGER zim_black_sync AFTER INSERT OR UPDATE OR DELETE ON blacks
    FOR EACH ROW EXECUTE FUNCTION zim_black_sync_trigger();

-- group members + join groups ------------------------------------------
CREATE OR REPLACE FUNCTION zim_group_member_sync_trigger() RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM zim_sync_change('group_member', OLD.group_id, OLD.user_id, 2, FALSE);
        PERFORM zim_sync_change('join_group', OLD.user_id, OLD.group_id, 2, FALSE);
        RETURN OLD;
    ELSIF TG_OP = 'INSERT' THEN
        PERFORM zim_sync_change('group_member', NEW.group_id, NEW.user_id, 1, FALSE);
        PERFORM zim_sync_change('join_group', NEW.user_id, NEW.group_id, 1, FALSE);
        RETURN NEW;
    ELSE
        PERFORM zim_sync_change('group_member', NEW.group_id, NEW.user_id, 3,
            NEW.role_level IS DISTINCT FROM OLD.role_level);
        PERFORM zim_sync_change('join_group', NEW.user_id, NEW.group_id, 3, FALSE);
        RETURN NEW;
    END IF;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS zim_group_member_sync ON group_members;
CREATE TRIGGER zim_group_member_sync AFTER INSERT OR UPDATE OR DELETE ON group_members
    FOR EACH ROW EXECUTE FUNCTION zim_group_member_sync_trigger();

-- Group info update fans out a join_group update to every member.
CREATE OR REPLACE FUNCTION zim_group_sync_trigger() RETURNS TRIGGER AS $$
DECLARE
    m RECORD;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        FOR m IN SELECT user_id FROM group_members WHERE group_id = NEW.group_id LOOP
            PERFORM zim_sync_change('join_group', m.user_id, NEW.group_id, 3, FALSE);
        END LOOP;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        FOR m IN SELECT user_id FROM group_members WHERE group_id = OLD.group_id LOOP
            PERFORM zim_sync_change('group_member', OLD.group_id, m.user_id, 2, FALSE);
            PERFORM zim_sync_change('join_group', m.user_id, OLD.group_id, 2, FALSE);
        END LOOP;
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS zim_group_sync ON groups;
CREATE TRIGGER zim_group_sync AFTER UPDATE OR DELETE ON groups
    FOR EACH ROW EXECUTE FUNCTION zim_group_sync_trigger();

-- conversations --------------------------------------------------------
CREATE OR REPLACE FUNCTION zim_conversation_sync_trigger() RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM zim_sync_change('conversation', OLD.owner_user_id, OLD.conversation_id, 2, FALSE);
        RETURN OLD;
    ELSIF TG_OP = 'INSERT' THEN
        PERFORM zim_sync_change('conversation', NEW.owner_user_id, NEW.conversation_id, 1, FALSE);
        RETURN NEW;
    ELSE
        PERFORM zim_sync_change('conversation', NEW.owner_user_id, NEW.conversation_id, 3,
            NEW.is_pinned IS DISTINCT FROM OLD.is_pinned
            OR NEW.has_read_seq IS DISTINCT FROM OLD.has_read_seq);
        RETURN NEW;
    END IF;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS zim_conversation_sync ON conversations;
CREATE TRIGGER zim_conversation_sync AFTER INSERT OR UPDATE OR DELETE ON conversations
    FOR EACH ROW EXECUTE FUNCTION zim_conversation_sync_trigger();
