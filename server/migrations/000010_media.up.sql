-- One row per upload. The file itself lives only in Immich; provider_asset_id is
-- never sent to a client. Two rows may name the same asset, because Immich stores
-- identical bytes once, so an asset must never be deleted along with a row.
CREATE TABLE IF NOT EXISTS media_assets (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    uploader_sub VARCHAR(255) NOT NULL REFERENCES users(authelia_sub) ON DELETE CASCADE,
    upload_key UUID NOT NULL,
    state TEXT NOT NULL DEFAULT 'uploading',
    kind TEXT NOT NULL,
    mime TEXT NOT NULL,
    caption TEXT NOT NULL DEFAULT '',
    size_bytes BIGINT,
    provider_asset_id UUID,
    message_id UUID UNIQUE REFERENCES messages(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    attempted_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT media_assets_upload_key UNIQUE (uploader_sub, upload_key),
    CONSTRAINT media_assets_state_check CHECK (state IN ('uploading', 'failed', 'stored')),
    CONSTRAINT media_assets_kind_check CHECK (kind IN ('image', 'video')),
    CONSTRAINT media_assets_stored_check CHECK (state <> 'stored' OR (provider_asset_id IS NOT NULL AND size_bytes IS NOT NULL)),
    CONSTRAINT media_assets_message_check CHECK (message_id IS NULL OR state = 'stored')
);
