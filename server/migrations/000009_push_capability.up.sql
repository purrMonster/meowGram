-- A device keeps lounge-only alerts until an upgraded app declares that it
-- understands conversations. Older apps never send the capability.
ALTER TABLE push_devices ADD COLUMN IF NOT EXISTS supports_conversations BOOLEAN NOT NULL DEFAULT false;
