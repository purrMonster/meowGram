package repository

import (
	"context"
	"database/sql"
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

// MayAlert reports whether one person may be alerted about channel now.
func (r *DeviceRepository) MayAlert(ctx context.Context, channel *string, excludeSub, sub string) (bool, error) {
	var allowed bool
	err := r.db.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM users u WHERE u.authelia_sub=$3
 AND `+fmt.Sprintf(humanMayBeAlerted, "u.authelia_sub")+`)`, channel, excludeSub, sub).Scan(&allowed)
	return allowed, err
}
func (r *DeviceRepository) DeleteInvalid(ctx context.Context, token string) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM push_devices WHERE token=$1`, token)
	return err
}
