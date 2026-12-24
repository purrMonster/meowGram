package repository

import (
	"context"
	"database/sql"
	"errors"
	"meowgram/server/internal/model"
	"time"
)

// Caller identity is supplied only by the verified OIDC/LDAP middleware.
func readableChannel(ctx context.Context, tx *sql.Tx, p SendPrincipal, channel *string, lock bool) error {
	if p.Kind != "human" && p.Kind != "bot" {
		return ErrConversationForbidden
	}
	if channel == nil {
		return nil
	}
	if _, err := ParseChannel(*channel); err != nil {
		return err
	}
	if lock {
		var id string
		err := tx.QueryRowContext(ctx, "SELECT id FROM conversations WHERE id=$1 FOR SHARE", *channel).Scan(&id)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrConversationForbidden
		}
		if err != nil {
			return err
		}
	}
	var allowed bool
	err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM conversation_members m
  WHERE m.conversation_id=$1 AND m.member_kind=$2 AND coalesce(m.human_sub,m.bot_id::text)=$3)
  AND EXISTS(SELECT 1 FROM conversation_members h WHERE h.conversation_id=$1 AND h.member_kind='human')`, channel, p.Kind, p.ID).Scan(&allowed)
	if err != nil {
		return err
	}
	if !allowed {
		return ErrConversationForbidden
	}
	return nil
}
func principalRevision(ctx context.Context, tx *sql.Tx, p SendPrincipal) (int64, error) {
	query := "SELECT membership_version FROM users WHERE authelia_sub=$1"
	if p.Kind == "bot" {
		query = "SELECT membership_version FROM bot_principals WHERE id=$1"
	} else if p.Kind != "human" {
		return 0, ErrConversationForbidden
	}
	var version int64
	err := tx.QueryRowContext(ctx, query, p.ID).Scan(&version)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrConversationForbidden
	}
	return version, err
}

const scopedMessageColumns = `m.id,coalesce(m.sender_id,m.bot_principal_id::text),coalesce(u.username,b.username),m.text_content,m.created_at,
 CASE WHEN m.bot_principal_id IS NULL THEN 'human' ELSE 'bot' END,m.channel_id,a.id,a.kind,a.mime,a.size_bytes,a.caption`
const scopedMessageJoins = ` LEFT JOIN users u ON u.authelia_sub=m.sender_id LEFT JOIN bot_principals b ON b.id=m.bot_principal_id
 LEFT JOIN media_assets a ON a.message_id=m.id `

func scanScopedMessages(rows *sql.Rows) ([]*model.Message, error) {
	defer rows.Close()
	messages := []*model.Message{}
	for rows.Next() {
		var m model.Message
		var id, kind, mime, caption *string
		var size *int64
		if err := rows.Scan(&m.ID, &m.SenderID, &m.Username, &m.TextContent, &m.CreatedAt, &m.SenderKind, &m.ChannelID, &id, &kind, &mime, &size, &caption); err != nil {
			return nil, err
		}
		if id != nil {
			m.Media = &model.Media{ID: *id, Kind: *kind, Mime: *mime, Size: *size, Caption: *caption}
		}
		m.CreatedAt = m.CreatedAt.UTC()
		messages = append(messages, &m)
	}
	return messages, rows.Err()
}

// A revision and the corresponding authorized page come from one MVCC snapshot.
// Clients restart an epoch backfill when the revision changes; no channel list
// supplied by a caller or encoded cursor is ever trusted as authorization.
func (r *MessageRepository) GetScopedMessagesAfter(ctx context.Context, p SendPrincipal, channel *string, memberScope bool, after time.Time, afterID string, limit int) ([]*model.Message, int64, error) {
	if memberScope && channel != nil {
		return nil, 0, ErrConversationInput
	}
	if limit <= 0 || limit > 500 {
		limit = 500
	}
	tx, err := r.db.BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelRepeatableRead, ReadOnly: true})
	if err != nil {
		return nil, 0, err
	}
	defer tx.Rollback()
	if err = readableChannel(ctx, tx, p, channel, false); err != nil {
		return nil, 0, err
	}
	var version int64
	if memberScope {
		version, err = principalRevision(ctx, tx, p)
		if err != nil {
			return nil, 0, err
		}
	}
	rows, err := tx.QueryContext(ctx, "SELECT "+scopedMessageColumns+" FROM messages m"+scopedMessageJoins+`
 WHERE (($4::boolean=false AND m.channel_id IS NOT DISTINCT FROM $5::uuid)
 OR ($4=true AND (m.channel_id IS NULL OR (
  EXISTS(SELECT 1 FROM conversation_members cm WHERE cm.conversation_id=m.channel_id AND cm.member_kind=$6 AND coalesce(cm.human_sub,cm.bot_id::text)=$7)
  AND EXISTS(SELECT 1 FROM conversation_members h WHERE h.conversation_id=m.channel_id AND h.member_kind='human')))))
 AND (m.created_at>$1 OR (m.created_at=$1 AND ($2::text='' OR m.id>NULLIF($2::text,'')::uuid)))
 ORDER BY m.created_at,m.id LIMIT $3`, after, afterID, limit, memberScope, channel, p.Kind, p.ID)
	if err != nil {
		return nil, 0, err
	}
	messages, err := scanScopedMessages(rows)
	if err != nil {
		return nil, 0, err
	}
	if err = tx.Commit(); err != nil {
		return nil, 0, err
	}
	return messages, version, nil
}

// CanRead reports whether p may currently read channel (nil: the lounge). It
// returns ErrConversationForbidden for a non-member and for an unknown group.
func (r *MessageRepository) CanRead(ctx context.Context, p SendPrincipal, channel *string) error {
	tx, err := r.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return err
	}
	defer tx.Rollback()
	return readableChannel(ctx, tx, p, channel, false)
}

// GetRecentChannel authorizes and reads the newest messages of one conversation
// in a single snapshot, oldest first.
func (r *MessageRepository) GetRecentChannel(ctx context.Context, p SendPrincipal, channel *string, limit int) ([]*model.Message, error) {
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	tx, err := r.db.BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelRepeatableRead, ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if err = readableChannel(ctx, tx, p, channel, false); err != nil {
		return nil, err
	}
	filter, args := "channel_id IS NULL", []any{limit}
	if channel != nil {
		filter, args = "channel_id=$2", append(args, *channel)
	}
	rows, err := tx.QueryContext(ctx, "SELECT "+scopedMessageColumns+` FROM (
  SELECT * FROM messages WHERE `+filter+` ORDER BY created_at DESC,id DESC LIMIT $1) m`+scopedMessageJoins+`
 ORDER BY m.created_at,m.id`, args...)
	if err != nil {
		return nil, err
	}
	return scanScopedMessages(rows)
}

// CreateScoped commits a live-socket message. Membership is checked under the
// conversation lock, so a send can never land after a committed removal.
func (r *MessageRepository) CreateScoped(ctx context.Context, p SendPrincipal, text string, channel *string) (*model.Message, error) {
	if p.Kind != "human" || p.ID == "" || text == "" {
		return nil, ErrConversationInput
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if err = readableChannel(ctx, tx, p, channel, true); err != nil {
		return nil, err
	}
	m := &model.Message{SenderID: p.ID, SenderKind: p.Kind, Username: p.Username, TextContent: text, ChannelID: channel}
	if err = tx.QueryRowContext(ctx, `INSERT INTO messages(sender_id,text_content,channel_id) VALUES($1,$2,$3) RETURNING id,created_at`,
		p.ID, text, channel).Scan(&m.ID, &m.CreatedAt); err != nil {
		return nil, err
	}
	if err = tx.Commit(); err != nil {
		return nil, err
	}
	m.CreatedAt = m.CreatedAt.UTC()
	return m, nil
}
