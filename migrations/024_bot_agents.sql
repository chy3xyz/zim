-- Phase 121: self-hosted bot agents (OpenAI-compatible answer bots).
-- One row per bot account; the agent also owns a robot user row in `users`
-- (app_manager_level = 2) so it can send and receive IM messages. `api_key`
-- is the upstream LLM credential (hidden by the /agent/page listing).

CREATE TABLE IF NOT EXISTS bot_agents (
    user_id     TEXT PRIMARY KEY,
    nickname    TEXT NOT NULL DEFAULT '',
    face_url    TEXT NOT NULL DEFAULT '',
    url         TEXT NOT NULL DEFAULT '',
    api_key     TEXT NOT NULL DEFAULT '',
    identity    TEXT NOT NULL DEFAULT '',
    model       TEXT NOT NULL DEFAULT '',
    prompts     TEXT NOT NULL DEFAULT '',
    create_time TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
