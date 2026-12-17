-- Phase 119: multi-admin accounts (open-im-chat parity).
-- The seeded super admin (user_id 'admin', level 100) is mirrored here at
-- startup by ensureAdminSeed; secondary admins (level 80) are managed via
-- /account/add_admin etc. Passwords are stored as hashes compatible with
-- the users table (PBKDF2, or verbatim 32-char MD5 from the admin panel).

CREATE TABLE IF NOT EXISTS admin_accounts (
    user_id       TEXT PRIMARY KEY,
    account       TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    nickname      TEXT NOT NULL DEFAULT '',
    face_url      TEXT NOT NULL DEFAULT '',
    level         INTEGER NOT NULL DEFAULT 80,
    create_time   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
