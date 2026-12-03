-- Version-log retention + OpenIM-style VersionGroupChangeID sentinel.

ALTER TABLE sync_heads ADD COLUMN IF NOT EXISTS min_version BIGINT NOT NULL DEFAULT 1;
CREATE INDEX IF NOT EXISTS idx_sync_changes_changed_at ON sync_changes(changed_at);

-- Group-info changes are represented inside the group_member scope by a
-- sentinel entity. Clients use it to know that the response must carry the
-- latest GroupInfo, even when no member row itself changed.
CREATE OR REPLACE FUNCTION zim_group_sync_trigger() RETURNS TRIGGER AS $$
DECLARE
    m RECORD;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        PERFORM zim_sync_change('group_member', NEW.group_id, '__group__', 3, FALSE);
        FOR m IN SELECT user_id FROM group_members WHERE group_id = NEW.group_id LOOP
            PERFORM zim_sync_change('join_group', m.user_id, NEW.group_id, 3, FALSE);
        END LOOP;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        PERFORM zim_sync_change('group_member', OLD.group_id, '__group__', 2, FALSE);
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
