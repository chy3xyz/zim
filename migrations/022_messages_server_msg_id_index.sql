-- Cross-replica WebSocket fanout re-reads the message body by server_msg_id
-- on every receiving replica (src/modules/ws_fanout.zig). Without this index
-- that lookup is a sequential scan of `messages`: on a 49k-row table it cost
-- ~45 ms of CPU per notification, which saturates PostgreSQL and throttles
-- the whole cluster (two scans per message, one per non-originating replica).
CREATE INDEX IF NOT EXISTS idx_messages_server_msg_id ON messages(server_msg_id);
