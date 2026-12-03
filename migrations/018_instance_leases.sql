-- Cross-replica coordination: one row per scheduled job, held by one instance.
-- A lease expires so a crashed instance cannot block the job forever.

CREATE TABLE IF NOT EXISTS zim_leases (
    name       TEXT PRIMARY KEY,
    owner      TEXT NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_zim_leases_expiry ON zim_leases(expires_at);
