package repository

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/google/uuid"

	"meowgram/server/internal/model"
)

var (
	ErrMediaNotFound = errors.New("no such photo or video")
	// ErrUploadRunning means that an earlier request with this key is still at it.
	ErrUploadRunning = errors.New("this upload is already running")
)

type MediaRepository struct{ db *sql.DB }

func NewMediaRepository(db *sql.DB) *MediaRepository { return &MediaRepository{db: db} }

// Upload is one attempt to share a file. Stored means that Immich already has it.
type Upload struct {
	ID     string
	Stored bool
}

// Begin claims key for one attempt. The app repeats the key when it retries, so a
// lost answer never causes a second upload or a second message. An attempt older
// than stale is taken to have died with the server.
func (r *MediaRepository) Begin(ctx context.Context, sub, key, kind, mime, caption string, stale time.Duration) (Upload, error) {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return Upload{}, err
	}
	defer tx.Rollback()
	var u Upload
	err = tx.QueryRowContext(ctx, `INSERT INTO media_assets(uploader_sub,upload_key,kind,mime,caption) VALUES($1,$2,$3,$4,$5)
 ON CONFLICT (uploader_sub,upload_key) DO NOTHING RETURNING id`, sub, key, kind, mime, caption).Scan(&u.ID)
	if err == nil {
		return u, tx.Commit()
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return Upload{}, err
	}
	var state string
	var alive, posted bool
	if err = tx.QueryRowContext(ctx, `SELECT id,state,attempted_at > now() - $3 * interval '1 second',message_id IS NOT NULL
 FROM media_assets WHERE uploader_sub=$1 AND upload_key=$2 FOR UPDATE`, sub, key, stale.Seconds()).Scan(&u.ID, &state, &alive, &posted); err != nil {
		return Upload{}, err
	}
	switch {
	case state == "stored":
		u.Stored = true
		if !posted {
			_, err = tx.ExecContext(ctx, `UPDATE media_assets SET caption=$2 WHERE id=$1`, u.ID, caption)
		}
	case state == "uploading" && alive:
		return Upload{}, ErrUploadRunning
	default:
		_, err = tx.ExecContext(ctx, `UPDATE media_assets SET state='uploading',attempted_at=clock_timestamp(),kind=$2,mime=$3,caption=$4 WHERE id=$1`, u.ID, kind, mime, caption)
	}
	if err != nil {
		return Upload{}, err
	}
	return u, tx.Commit()
}

// Finish records what became of an attempt; an empty asset means that it failed.
func (r *MediaRepository) Finish(ctx context.Context, id, asset string, size int64) error {
	if asset == "" {
		_, err := r.db.ExecContext(ctx, `UPDATE media_assets SET state='failed' WHERE id=$1 AND state='uploading'`, id)
		return err
	}
	_, err := r.db.ExecContext(ctx, `UPDATE media_assets SET state='stored',provider_asset_id=$2,size_bytes=$3 WHERE id=$1 AND state='uploading'`, id, asset, size)
	return err
}

// StoredMedia is what the server needs to read a file back from Immich.
type StoredMedia struct {
	Asset string
	Kind  string
	Mime  string
}

// Readable finds the file of a message that sub may read right now. A file that
// exists but isn't theirs to see looks exactly like one that doesn't.
func (r *MediaRepository) Readable(ctx context.Context, sub, id string) (StoredMedia, error) {
	parsed, err := uuid.Parse(id)
	if err != nil {
		return StoredMedia{}, ErrMediaNotFound
	}
	tx, err := r.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return StoredMedia{}, err
	}
	defer tx.Rollback()
	var media StoredMedia
	var channel *string
	err = tx.QueryRowContext(ctx, `SELECT a.provider_asset_id,a.kind,a.mime,m.channel_id
 FROM media_assets a JOIN messages m ON m.id=a.message_id WHERE a.id=$1`, parsed).Scan(&media.Asset, &media.Kind, &media.Mime, &channel)
	if errors.Is(err, sql.ErrNoRows) {
		return StoredMedia{}, ErrMediaNotFound
	}
	if err != nil {
		return StoredMedia{}, err
	}
	err = readableChannel(ctx, tx, SendPrincipal{Kind: "human", ID: sub}, channel, false)
	if errors.Is(err, ErrConversationForbidden) {
		return StoredMedia{}, ErrMediaNotFound
	}
	return media, err
}

// CreateMedia posts a stored upload as a message. Membership is checked under the
// conversation lock, like any send. posted is false when an earlier request had
// already posted it; that message is returned.
func (r *MessageRepository) CreateMedia(ctx context.Context, p SendPrincipal, uploadID string, channel *string, text func(*model.Media) string) (message *model.Message, posted bool, err error) {
	if p.Kind != "human" || p.ID == "" {
		return nil, false, ErrConversationInput
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, false, err
	}
	defer tx.Rollback()
	media := &model.Media{ID: uploadID}
	var earlier *string
	err = tx.QueryRowContext(ctx, `SELECT kind,mime,size_bytes,caption,message_id FROM media_assets
 WHERE id=$1 AND uploader_sub=$2 AND state='stored' FOR UPDATE`, uploadID, p.ID).Scan(&media.Kind, &media.Mime, &media.Size, &media.Caption, &earlier)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, ErrMediaNotFound
	}
	if err != nil {
		return nil, false, err
	}
	if earlier != nil {
		rows, err := tx.QueryContext(ctx, "SELECT "+scopedMessageColumns+" FROM messages m"+scopedMessageJoins+" WHERE m.id=$1", *earlier)
		if err != nil {
			return nil, false, err
		}
		found, err := scanScopedMessages(rows)
		if err != nil {
			return nil, false, err
		}
		if len(found) != 1 {
			return nil, false, ErrMediaNotFound
		}
		return found[0], false, readableChannel(ctx, tx, p, found[0].ChannelID, false)
	}
	if err = readableChannel(ctx, tx, p, channel, true); err != nil {
		return nil, false, err
	}
	m := &model.Message{SenderID: p.ID, SenderKind: p.Kind, Username: p.Username, TextContent: text(media), ChannelID: channel, Media: media}
	if err = tx.QueryRowContext(ctx, `INSERT INTO messages(sender_id,text_content,channel_id) VALUES($1,$2,$3) RETURNING id,created_at`,
		p.ID, m.TextContent, channel).Scan(&m.ID, &m.CreatedAt); err != nil {
		return nil, false, err
	}
	if _, err = tx.ExecContext(ctx, `UPDATE media_assets SET message_id=$2 WHERE id=$1`, uploadID, m.ID); err != nil {
		return nil, false, err
	}
	if err = tx.Commit(); err != nil {
		return nil, false, err
	}
	m.CreatedAt = m.CreatedAt.UTC()
	return m, true, nil
}
