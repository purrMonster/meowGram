-- The private chat each bot last used for each person. When the person has left
-- it, this row is what stops the bot from opening another one.
CREATE TABLE IF NOT EXISTS bot_direct_chats (
    bot_id          UUID NOT NULL REFERENCES bot_principals(id) ON DELETE RESTRICT,
    human_sub       VARCHAR(255) NOT NULL REFERENCES users(authelia_sub) ON DELETE CASCADE,
    conversation_id UUID NOT NULL REFERENCES conversations(id) ON DELETE RESTRICT,
    PRIMARY KEY (bot_id, human_sub)
);
