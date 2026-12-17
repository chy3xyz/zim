-- Phase 118: open-im-chat admin parity — IP forbiddens, per-user login IP
-- limits, invitation codes, applets. Client-config KV reuses the existing
-- client_configs table; statistics read existing users/auth_tokens rows.

CREATE TABLE IF NOT EXISTS ip_forbidden (
    ip             TEXT PRIMARY KEY,
    limit_register BOOLEAN NOT NULL DEFAULT FALSE,
    limit_login    BOOLEAN NOT NULL DEFAULT FALSE,
    create_time    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS user_ip_limit_login (
    user_id     TEXT NOT NULL,
    ip          TEXT NOT NULL,
    create_time TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, ip)
);

CREATE TABLE IF NOT EXISTS invitation_codes (
    code         TEXT PRIMARY KEY,
    used_user_id TEXT NOT NULL DEFAULT '',
    create_time  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS applets (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL DEFAULT '',
    app_id      TEXT NOT NULL DEFAULT '',
    icon        TEXT NOT NULL DEFAULT '',
    url         TEXT NOT NULL DEFAULT '',
    md5         TEXT NOT NULL DEFAULT '',
    size        BIGINT NOT NULL DEFAULT 0,
    version     TEXT NOT NULL DEFAULT '',
    priority    INTEGER NOT NULL DEFAULT 0,
    status      INTEGER NOT NULL DEFAULT 0,
    create_time TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
