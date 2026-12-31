package repository

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"
)

type PushDevice struct {
	ID    int64
	Token string
}
type DeviceRepository struct{ db *sql.DB }

func NewDeviceRepository(db *sql.DB) *DeviceRepository { return &DeviceRepository{db: db} }

// Register renews a device lease. The capability is always overwritten, so going
// back to an older app returns the device to lounge-only alerts.
func (r *DeviceRepository) Register(ctx context.Context, sub, token string, conversations bool, expiry time.Time) error {
	_, err := r.db.ExecContext(ctx, `INSERT INTO push_devices (user_sub, token, expires_at, supports_conversations) VALUES ($1,$2,$3,$4)
 ON CONFLICT (token) DO UPDATE SET user_sub=EXCLUDED.user_sub, expires_at=EXCLUDED.expires_at, supports_conversations=EXCLUDED.supports_conversations`, sub, token, expiry, conversations)
	return err
}
func (r *DeviceRepository) Unregister(ctx context.Context, sub, token string) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM push_devices WHERE user_sub=$1 AND token=$2`, sub, token)
	return err
}

// humanMayBeAlerted filters rows with a user in %[1]s: a current reader of $1
// (NULL is the lounge), who is not $2 and has not muted the conversation.
const humanMayBeAlerted = `%[1]s<>$2
 AND ($1::uuid IS NULL OR EXISTS(SELECT 1 FROM conversation_members m
  WHERE m.conversation_id=$1 AND m.member_kind='human' AND m.human_sub=%[1]s))
 AND NOT EXISTS(SELECT 1 FROM conversation_user_state s
  WHERE s.user_sub=%[1]s AND s.channel_id IS NOT DISTINCT FROM $1::uuid AND s.muted)`

// AlertTargets pages unexpired devices whose owners may be alerted about channel
// now. Devices that never declared group support are returned for the lounge only.
func (r *DeviceRepository) AlertTargets(ctx context.Context, channel *string, excludeSub string, after int64) ([]PushDevice, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT d.id,d.token FROM push_devices d
 WHERE d.expires_at>CURRENT_TIMESTAMP AND d.id>$3 AND ($1::uuid IS NULL OR d.supports_conversations)
 AND `+fmt.Sprintf(humanMayBeAlerted, "d.user_sub")+` ORDER BY d.id LIMIT 500`, channel, excludeSub, after)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []PushDevice{}
	for rows.Next() {
		var d PushDevice
		if err := rows.Scan(&d.ID, &d.Token); err != nil {
			return nil, err
		}
		result = append(result, d)
	}
	return result, rows.Err()
}

// hasUnread filters the same rows: somebody else's message in $1 is newer than
// what that person has read.
const hasUnread = ` AND EXISTS(SELECT 1 FROM messages m
  LEFT JOIN conversation_user_state r ON r.user_sub=%[1]s AND r.channel_id IS NOT DISTINCT FROM $1::uuid
  WHERE (m.channel_id=$1::uuid OR ($1::uuid IS NULL AND m.channel_id IS NULL))
   AND m.sender_id IS DISTINCT FROM %[1]s
   AND (r.read_at IS NULL OR (m.created_at,m.id)>(r.read_at,r.read_message_id)))`

// AlertPeople lists everyone who may be alerted about channel now and has
// something unread there.
func (r *DeviceRepository) AlertPeople(ctx context.Context, channel *string, excludeSub string) ([]string, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT u.authelia_sub FROM users u WHERE `+
		fmt.Sprintf(humanMayBeAlerted+hasUnread, "u.authelia_sub")+` ORDER BY u.authelia_sub`, channel, excludeSub)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var people []string
	for rows.Next() {
		var sub string
		if err := rows.Scan(&sub); err != nil {
			return nil, err
		}
		people = append(people, sub)
	}
	return people, rows.Err()
}

// MayAlert asks the same about one person, right before each attempt.
func (r *DeviceRepository) MayAlert(ctx context.Context, channel *string, excludeSub, sub string) (bool, error) {
	var allowed bool
	err := r.db.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM users u WHERE u.authelia_sub=$3
 AND `+fmt.Sprintf(humanMayBeAlerted+hasUnread, "u.authelia_sub")+`)`, channel, excludeSub, sub).Scan(&allowed)
	return allowed, err
}

// AlertPreview is the message an alert may quote.
type AlertPreview struct {
	Sender string
	Chat   string // the group's name; empty when it has none, and for the lounge
	Text   string // at most the first previewSource characters
}

// previewSource bounds what is read of a long message; alerts show far less.
const previewSource = 600

// AlertPreview is MayAlert that also returns the newest message sub has not read
// in channel, never their own. One query decides and reads, so an alert cannot
// quote a chat its reader has just left. ok is false when sub must not be alerted.
func (r *DeviceRepository) AlertPreview(ctx context.Context, channel *string, excludeSub, sub string) (preview AlertPreview, ok bool, err error) {
	err = r.db.QueryRowContext(ctx, `SELECT coalesce(w.username,b.username,''),coalesce(c.name,''),left(m.text_content,$4)
 FROM users u
 JOIN messages m ON (m.channel_id=$1::uuid OR ($1::uuid IS NULL AND m.channel_id IS NULL)) AND m.sender_id IS DISTINCT FROM u.authelia_sub
 LEFT JOIN conversation_user_state r ON r.user_sub=u.authelia_sub AND r.channel_id IS NOT DISTINCT FROM $1::uuid
 LEFT JOIN users w ON w.authelia_sub=m.sender_id
 LEFT JOIN bot_principals b ON b.id=m.bot_principal_id
 LEFT JOIN conversations c ON c.id=m.channel_id
 WHERE u.authelia_sub=$3 AND (r.read_at IS NULL OR (m.created_at,m.id)>(r.read_at,r.read_message_id))
 AND `+fmt.Sprintf(humanMayBeAlerted, "u.authelia_sub")+`
 ORDER BY m.created_at DESC,m.id DESC LIMIT 1`, channel, excludeSub, sub, previewSource).Scan(&preview.Sender, &preview.Chat, &preview.Text)
	if errors.Is(err, sql.ErrNoRows) {
		return AlertPreview{}, false, nil
	}
	return preview, err == nil, err
}
func (r *DeviceRepository) DeleteInvalid(ctx context.Context, token string) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM push_devices WHERE token=$1`, token)
	return err
}
