package repository

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"errors"
	"strings"
	"time"

	"meowgram/server/internal/model"
)

// ErrShareKey means that a key is unknown, replaced, turned off or too old.
var ErrShareKey = errors.New("no such share key")

const (
	// ShareKeyPrefix tells a share key apart from an Authelia token.
	ShareKeyPrefix = "mgs_"
	// ShareKeyDays is as long as a web sign-in lasts.
	ShareKeyDays = 365
)

// ShareKey is what may be shown about a key after it was made.
type ShareKey struct {
	CreatedAt  time.Time  `json:"created_at"`
	ExpiresAt  time.Time  `json:"expires_at"`
	LastUsedAt *time.Time `json:"last_used_at"`
}

// ShareKeyRepository keeps one key per person, for the iPhone Shortcut.
type ShareKeyRepository struct{ db *sql.DB }

func NewShareKeyRepository(db *sql.DB) *ShareKeyRepository { return &ShareKeyRepository{db: db} }

// Create makes a key and ends the person's earlier one. The key can't be read again.
func (r *ShareKeyRepository) Create(ctx context.Context, sub string) (string, error) {
	secret := make([]byte, 32)
	if _, err := rand.Read(secret); err != nil {
		return "", err
	}
	key := ShareKeyPrefix + base64.RawURLEncoding.EncodeToString(secret)
	hash := sha256.Sum256([]byte(key))
	_, err := r.db.ExecContext(ctx, `INSERT INTO share_keys(user_sub,key_hash) VALUES($1,$2)
 ON CONFLICT (user_sub) DO UPDATE SET key_hash=EXCLUDED.key_hash,created_at=CURRENT_TIMESTAMP,last_used_at=NULL`, sub, hash[:])
	return key, err
}

// Get gives ErrShareKey when the person has no working key.
func (r *ShareKeyRepository) Get(ctx context.Context, sub string) (ShareKey, error) {
	var k ShareKey
	err := r.db.QueryRowContext(ctx, `SELECT created_at,created_at+$2*interval '1 day',last_used_at FROM share_keys
 WHERE user_sub=$1 AND created_at>now()-$2*interval '1 day'`, sub, ShareKeyDays).Scan(&k.CreatedAt, &k.ExpiresAt, &k.LastUsedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return k, ErrShareKey
	}
	return k, err
}

func (r *ShareKeyRepository) Delete(ctx context.Context, sub string) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM share_keys WHERE user_sub=$1`, sub)
	return err
}

// Person finds whose key this is, and notes that it was used.
func (r *ShareKeyRepository) Person(ctx context.Context, key string) (*model.User, error) {
	if !strings.HasPrefix(key, ShareKeyPrefix) {
		return nil, ErrShareKey
	}
	hash := sha256.Sum256([]byte(key))
	var u model.User
	err := r.db.QueryRowContext(ctx, `UPDATE share_keys k SET last_used_at=now() FROM users u
 WHERE k.key_hash=$1 AND k.created_at>now()-$2*interval '1 day' AND u.authelia_sub=k.user_sub
 RETURNING u.id,u.authelia_sub,u.username,u.created_at`, hash[:], ShareKeyDays).Scan(&u.ID, &u.AutheliaSub, &u.Username, &u.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrShareKey
	}
	if err != nil {
		return nil, err
	}
	return &u, nil
}
