package repository

import (
	"context"
	"database/sql"
)

// WebPushSubscription is one browser's or Home Screen app's address for alerts.
// Whoever holds the endpoint and keys can alert that device: never log them.
type WebPushSubscription struct {
	Endpoint string
	P256dh   string
	Auth     string
}

// MaxWebPushDevices bounds each person's subscriptions; the oldest go first.
const MaxWebPushDevices = 10

type WebPushRepository struct{ db *sql.DB }

func NewWebPushRepository(db *sql.DB) *WebPushRepository { return &WebPushRepository{db: db} }

// Save records or renews one device. An endpoint moves to whoever registers it
// last, as a device belongs to whoever is signed in on it.
func (r *WebPushRepository) Save(ctx context.Context, sub string, device WebPushSubscription) error {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `INSERT INTO web_push_subscriptions (endpoint,user_sub,p256dh,auth) VALUES ($1,$2,$3,$4)
 ON CONFLICT (endpoint) DO UPDATE SET user_sub=EXCLUDED.user_sub, p256dh=EXCLUDED.p256dh, auth=EXCLUDED.auth, updated_at=CURRENT_TIMESTAMP`,
		device.Endpoint, sub, device.P256dh, device.Auth); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `DELETE FROM web_push_subscriptions WHERE user_sub=$1 AND endpoint NOT IN (
 SELECT endpoint FROM web_push_subscriptions WHERE user_sub=$1 ORDER BY updated_at DESC, endpoint LIMIT $2)`, sub, MaxWebPushDevices); err != nil {
		return err
	}
	return tx.Commit()
}

// Delete removes one of the caller's own devices.
func (r *WebPushRepository) Delete(ctx context.Context, sub, endpoint string) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM web_push_subscriptions WHERE user_sub=$1 AND endpoint=$2`, sub, endpoint)
	return err
}

// Forget removes an endpoint the push service reported gone.
func (r *WebPushRepository) Forget(ctx context.Context, endpoint string) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM web_push_subscriptions WHERE endpoint=$1`, endpoint)
	return err
}

func (r *WebPushRepository) ForPerson(ctx context.Context, sub string) ([]WebPushSubscription, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT endpoint,p256dh,auth FROM web_push_subscriptions WHERE user_sub=$1 ORDER BY updated_at DESC, endpoint`, sub)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var result []WebPushSubscription
	for rows.Next() {
		var d WebPushSubscription
		if err := rows.Scan(&d.Endpoint, &d.P256dh, &d.Auth); err != nil {
			return nil, err
		}
		result = append(result, d)
	}
	return result, rows.Err()
}
