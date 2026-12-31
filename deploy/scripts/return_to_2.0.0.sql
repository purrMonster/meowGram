-- Lets meowGram 2.0.0 start again on a v3 database, keeping every message.
-- Works only while nobody has written in a group: 2.0.0 shows every message to
-- every person. Once a group has a message, this stops and changes nothing; go
-- forward to a fixed v3, or restore the backup taken before the upgrade.
--
-- Stop the server first and take a backup. Then, from the deploy folder:
--   docker compose exec -T postgres psql -U meowgram -d meowgram \
--     -v ON_ERROR_STOP=1 < scripts/return_to_2.0.0.sql
-- Starting v3 again later brings the database forward by itself. From 3.1
-- (schema 11) the Web Push table stays, from 3.2 (schema 12) the table of bots'
-- private chats, and from schema 13 the Shortcut keys: 2.0.0 ignores them, and v3
-- keeps them.
BEGIN;
SET LOCAL lock_timeout = '5s';
LOCK TABLE schema_migrations, messages IN ACCESS EXCLUSIVE MODE;
DO $$
BEGIN
    IF (SELECT count(*) FROM schema_migrations) <> 1
       OR NOT EXISTS (SELECT 1 FROM schema_migrations WHERE version IN (10, 11, 12, 13) AND NOT dirty) THEN
        RAISE EXCEPTION 'Stopped: this is not a clean v3 database (schema 10 to 13). Nothing was changed.';
    END IF;
    IF EXISTS (SELECT 1 FROM messages WHERE channel_id IS NOT NULL) THEN
        RAISE EXCEPTION 'Stopped: a group has messages, and 2.0.0 would show them to everyone. Nothing was changed.';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_stat_activity
               WHERE datname = current_database() AND pid <> pg_backend_pid() AND backend_type = 'client backend') THEN
        RAISE EXCEPTION 'Stopped: something is still connected to the database. Stop the server first. Nothing was changed.';
    END IF;
END $$;
UPDATE schema_migrations SET version = 6;
COMMIT;
