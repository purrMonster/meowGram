-- Web Push: one row per browser or Home Screen app that turned notifications on.
-- The endpoint is the push service's address for that device; whoever holds it
-- and the keys can send it alerts, so it is never shown or logged.
CREATE TABLE IF NOT EXISTS web_push_subscriptions (
    endpoint   TEXT PRIMARY KEY,
    user_sub   VARCHAR(255) NOT NULL,
    p256dh     TEXT NOT NULL,
    auth       TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_web_push_subscriptions_user ON web_push_subscriptions (user_sub, updated_at);
