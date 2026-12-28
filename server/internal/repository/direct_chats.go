package repository

import (
	"context"
	"database/sql"
	"errors"
)

// ErrRecipientUnavailable is the one answer for a person the bot can't write to:
// unknown here, or no longer in their private chat with the bot.
var ErrRecipientUnavailable = errors.New("recipient unavailable")

func directRefs(bot, person string) []PrincipalRef {
	refs := []PrincipalRef{{"bot", bot}, {"human", person}}
	sortRefs(refs)
	return refs
}

// directChat finds or opens the private chat of one bot and one person: a chat
// whose members are exactly those two, so a message never reaches anyone else.
// bot_direct_chats remembers which chat that was. It keeps a renamed chat in use,
// and it is how a person who left (or removed the bot) stays left: the bot never
// opens another chat for them, only the person can by starting one.
// The caller holds lockSets(directRefs), which every change to such a chat takes.
func directChat(ctx context.Context, tx *sql.Tx, bot, person string) (string, error) {
	refs := directRefs(bot, person)
	if err := selectedExist(ctx, tx, refs); err != nil {
		if errors.Is(err, ErrConversationInput) {
			return "", ErrRecipientUnavailable
		}
		return "", err
	}
	var last string
	err := tx.QueryRowContext(ctx, "SELECT conversation_id FROM bot_direct_chats WHERE bot_id=$1 AND human_sub=$2", bot, person).Scan(&last)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return "", err
	}
	var members []PrincipalRef
	if last != "" {
		if members, err = memberRefs(ctx, tx, last); err != nil {
			return "", err
		}
		if sameRefs(members, refs) {
			return last, nil
		}
	}
	id, err := findUnnamed(ctx, tx, refs)
	if err != nil {
		return "", err
	}
	if id == "" {
		if last != "" && !(includes(members, refs[0]) && includes(members, refs[1])) {
			return "", ErrRecipientUnavailable
		}
		if id, err = insertConversation(ctx, tx, nil, PrincipalRef{"bot", bot}, refs); err != nil {
			return "", err
		}
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO bot_direct_chats(bot_id,human_sub,conversation_id) VALUES($1,$2,$3)
  ON CONFLICT(bot_id,human_sub) DO UPDATE SET conversation_id=EXCLUDED.conversation_id`, bot, person, id)
	return id, err
}
