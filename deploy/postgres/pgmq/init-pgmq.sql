-- Runs once on a fresh PostgreSQL data directory (official image
-- /docker-entrypoint-initdb.d hook). The script is idempotent, so it can also
-- be applied to an existing database:
--
--   docker compose exec -T postgres psql -U zim -d zim \
--     < deploy/postgres/pgmq/init-pgmq.sql

CREATE EXTENSION IF NOT EXISTS pgmq;

-- Queues consumed by src/modules/push (keep names in sync with
-- PushService.sendPush/queueOfflinePush). pgmq.create() rejects an existing
-- queue, hence the existence check.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pgmq.list_queues() WHERE queue_name = 'push_notification'
    ) THEN
        PERFORM pgmq.create('push_notification');
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pgmq.list_queues() WHERE queue_name = 'offline_push'
    ) THEN
        PERFORM pgmq.create('offline_push');
    END IF;
END $$;
