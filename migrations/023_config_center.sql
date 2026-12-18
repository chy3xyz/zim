-- Phase 120: config-center documents (open-im-chat /config/* parity).
-- Named JSON documents (one per zim config section) stored by the admin
-- config manager. A missing row means "fall back to the config.yaml value";
-- reset deletes the row. The enable flag lives in client_configs
-- (key 'config_manager_enabled'), mirroring Go's etcd enable key.

CREATE TABLE IF NOT EXISTS config_documents (
    name       TEXT PRIMARY KEY,
    data       TEXT NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
