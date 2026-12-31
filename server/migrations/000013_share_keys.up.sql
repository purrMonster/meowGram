-- Setup codes for the iPhone Shortcut: at most one per person. Only the SHA-256
-- of the key is kept, so the database never holds anything that opens the server.
CREATE TABLE IF NOT EXISTS share_keys (
    user_sub     VARCHAR(255) PRIMARY KEY REFERENCES users(authelia_sub) ON DELETE CASCADE,
    key_hash     BYTEA NOT NULL UNIQUE,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    last_used_at TIMESTAMPTZ
);
