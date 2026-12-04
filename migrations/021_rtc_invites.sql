-- ============================================
-- RTC INVITES (Phase 95)
-- ============================================
-- Tracks who was invited to a meeting room so `POST /rtc-meeting/cancel`
-- can deliver a 1004 signalType=5 (cancel) to callees who never joined.
-- The room roster (`rtc_participants`) only contains users that joined, so
-- it cannot answer "who was ringing?" on its own.
--
-- Rows are removed when the meeting closes / ends / is cancelled.

CREATE TABLE IF NOT EXISTS rtc_invites (
    room_id        VARCHAR(64) NOT NULL,
    user_id        VARCHAR(64) NOT NULL,
    inviter_user_id VARCHAR(64) NOT NULL DEFAULT '',
    -- 1=pending, 2=accepted, 3=rejected (informational; fan-out uses all rows)
    status         SMALLINT NOT NULL DEFAULT 1,
    invited_at     BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, user_id)
);
CREATE INDEX IF NOT EXISTS idx_rtc_invites_room ON rtc_invites(room_id);
