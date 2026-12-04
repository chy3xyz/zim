-- ============================================
-- ADMIN SURFACE: app versions + default friends/groups (Phase 94)
-- ============================================
-- Completes the open-im-chat style admin APIs used by ui/admin:
--   /application/{add,update,delete}_version, /application/page_versions
--   /default/user/{add,del,search}, /default/group/{add,del,search}
--
-- notification_accounts already exists in 001_initial.sql; app_logs already
-- exists in 005_third_party.sql (log deletion reuses it).

CREATE TABLE IF NOT EXISTS app_versions (
    id          TEXT PRIMARY KEY DEFAULT gen_random_uuid()::text,
    platform    VARCHAR(64) NOT NULL DEFAULT '',
    version     VARCHAR(64) NOT NULL DEFAULT '',
    url         TEXT NOT NULL DEFAULT '',
    description TEXT NOT NULL DEFAULT '',
    is_force    BOOLEAN NOT NULL DEFAULT FALSE,
    is_latest   BOOLEAN NOT NULL DEFAULT FALSE,
    is_hot      BOOLEAN NOT NULL DEFAULT FALSE,
    create_time TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_app_versions_platform ON app_versions(platform, create_time DESC);

-- Users automatically befriended when a new account registers (managed by the
-- admin panel; the IM registration path can consume this list later).
CREATE TABLE IF NOT EXISTS default_users (
    user_id     VARCHAR(64) PRIMARY KEY,
    create_time TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Groups automatically joined when a new account registers.
CREATE TABLE IF NOT EXISTS default_groups (
    group_id    VARCHAR(64) PRIMARY KEY,
    create_time TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
