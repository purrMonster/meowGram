// Package webpush alerts browsers and Home Screen apps (iPhone, iPad, Android,
// desktop) through the standard Web Push protocol with a VAPID key of the
// server's own, so no Google account or app store is involved. It is off unless
// configured.
//
// Unlike every other provider, an alert says who wrote and the start of what they
// wrote, and carries the conversation's id, so tapping it opens that chat. Web
// Push payloads are encrypted for the device (RFC 8291), so the push service
// (Apple, Google, Mozilla) sees only that an alert was sent, its size and time.
package webpush

import (
	"context"
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	webpushgo "github.com/SherClockHolmes/webpush-go"

	"meowgram/server/internal/chat"
	"meowgram/server/internal/repository"
)

const (
	maxAttempts   = 3
	maxRetryAfter = 5 * time.Second
	maxKeyFile    = 64 << 10
	// ttl keeps an alert at the push service while the phone is off for a while,
	// not for days: an alert from yesterday helps nobody.
	ttl = 6 * 60 * 60
	// maxPreview is how many characters of a message an alert shows: about what
	// fits on a lock screen, and far below the 4 KB a payload may have.
	maxPreview = 160
)

// Every error is a fixed string: a wrapped one could contain an endpoint, which
// is as good as a password for that device.
var (
	errConfig   = errors.New("invalid web push configuration")
	errKey      = errors.New("web push key file is missing or not a P-256 private key")
	errLookup   = errors.New("unable to check web push recipient")
	errDelivery = errors.New("a push service did not accept one or more alerts")
)

type Config struct {
	// KeyFile holds the VAPID private key: a P-256 key in PEM ("EC PRIVATE KEY"
	// or PKCS #8), as `openssl ecparam -name prime256v1 -genkey -noout` makes it.
	// Replacing it means every device turns notifications on again.
	KeyFile string
	// Subject is how a push service can reach the operator: an e-mail address
	// or an https:// URL. Apple refuses alerts without one.
	Subject string
	Timeout time.Duration
}

// Recipients answers who may be alerted at this moment, exactly as for ntfy, and
// with which message.
type Recipients interface {
	AlertPeople(ctx context.Context, channel *string, excludeSub string) ([]string, error)
	AlertPreview(ctx context.Context, channel *string, excludeSub, sub string) (repository.AlertPreview, bool, error)
}

// Subscription is one browser's or Home Screen app's address for alerts.
type Subscription = repository.WebPushSubscription

// Subscriptions stores each person's devices.
type Subscriptions interface {
	ForPerson(ctx context.Context, sub string) ([]Subscription, error)
	// Forget removes an endpoint the push service says is gone.
	Forget(ctx context.Context, endpoint string) error
}

type Service struct {
	cfg        Config
	private    string // base64url scalar, as webpush-go wants it
	public     string // base64url uncompressed point: the applicationServerKey
	recipients Recipients
	devices    Subscriptions
	client     *http.Client
	retryDelay time.Duration
	// settle gives an open app time to mark the message read, as for ntfy.
	settle time.Duration
	// allowed decides which hosts the server will post to; tests replace it.
	allowed func(*url.URL) bool
}

// NewService validates the whole configuration, the key included, so a mistake
// stops startup instead of silently losing alerts.
func NewService(cfg Config, recipients Recipients, devices Subscriptions) (*Service, error) {
	subject, err := normalizeSubject(cfg.Subject)
	if err != nil || recipients == nil || devices == nil || cfg.Timeout <= 0 || cfg.Timeout > 30*time.Second {
		return nil, errConfig
	}
	cfg.Subject = subject
	private, public, err := readKey(cfg.KeyFile)
	if err != nil {
		return nil, err
	}
	return &Service{
		cfg: cfg, private: private, public: public, recipients: recipients, devices: devices,
		retryDelay: 500 * time.Millisecond, settle: 4 * time.Second, allowed: AllowedEndpoint,
		client: &http.Client{
			Timeout: cfg.Timeout,
			// A redirect could carry the signed request to another host.
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}, nil
}

// PublicKey is the applicationServerKey a browser subscribes with. It is public.
func (s *Service) PublicKey() string { return s.public }

// AllowedEndpoint accepts only the push services of the browsers people use.
// Anything else is refused at registration and again before sending, so a
// signed-in person can't make the server post to an address of their choice
// (another machine on the LAN, for one).
func AllowedEndpoint(u *url.URL) bool {
	if u == nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") {
		return false
	}
	host := strings.ToLower(u.Hostname())
	for _, exact := range []string{"fcm.googleapis.com", "updates.push.services.mozilla.com"} {
		if host == exact {
			return true
		}
	}
	for _, suffix := range []string{".push.apple.com", ".notify.windows.com", ".push.services.mozilla.com"} {
		if strings.HasSuffix(host, suffix) && len(host) > len(suffix) {
			return true
		}
	}
	return false
}

// ValidEndpoint is AllowedEndpoint for a raw string, as a registration sends it.
func ValidEndpoint(raw string) bool {
	if len(raw) > 2048 || strings.ContainsAny(raw, " \t\r\n") {
		return false
	}
	u, err := url.Parse(raw)
	return err == nil && AllowedEndpoint(u)
}

// ValidKeys checks a subscription's keys: an uncompressed P-256 point and a
// 16-byte secret, both base64url, as PushSubscription.toJSON() gives them.
func ValidKeys(p256dh, auth string) bool {
	point, err := decode(p256dh)
	if err != nil || len(point) != 65 || point[0] != 4 {
		return false
	}
	if _, err := ecdh.P256().NewPublicKey(point); err != nil {
		return false
	}
	secret, err := decode(auth)
	return err == nil && len(secret) == 16
}

func decode(value string) ([]byte, error) {
	value = strings.TrimRight(value, "=")
	return base64.RawURLEncoding.DecodeString(value)
}

func normalizeSubject(raw string) (string, error) {
	raw = strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(raw), "mailto:"))
	if strings.HasPrefix(raw, "https://") {
		if u, err := url.Parse(raw); err == nil && u.Hostname() != "" {
			return raw, nil
		}
		return "", errConfig
	}
	at := strings.LastIndex(raw, "@")
	if at < 1 || at == len(raw)-1 || strings.ContainsAny(raw, " \t\r\n<>") {
		return "", errConfig
	}
	return raw, nil
}

func readKey(path string) (private, public string, err error) {
	f, err := os.Open(path)
	if err != nil {
		return "", "", errKey
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxKeyFile+1))
	if err != nil || len(data) > maxKeyFile {
		return "", "", errKey
	}
	var key *ecdsa.PrivateKey
	for rest := data; ; {
		var block *pem.Block
		block, rest = pem.Decode(rest)
		if block == nil {
			break
		}
		switch block.Type {
		case "EC PRIVATE KEY":
			key, _ = x509.ParseECPrivateKey(block.Bytes)
		case "PRIVATE KEY":
			if parsed, e := x509.ParsePKCS8PrivateKey(block.Bytes); e == nil {
				key, _ = parsed.(*ecdsa.PrivateKey)
			}
		}
		if key != nil {
			break
		}
	}
	if key == nil {
		return "", "", errKey
	}
	ecdhKey, err := key.ECDH()
	if err != nil || ecdhKey.Curve() != ecdh.P256() {
		return "", "", errKey
	}
	return base64.RawURLEncoding.EncodeToString(ecdhKey.Bytes()),
		base64.RawURLEncoding.EncodeToString(ecdhKey.PublicKey().Bytes()), nil
}

// Payload is what the service worker reads and shows as it is. Chat is the
// conversation's id, empty for the lounge.
type Payload struct {
	Title string `json:"title"`
	Body  string `json:"body"`
	Chat  string `json:"chat"`
}

// payloadFor names the sender, and the chat unless it is a group without a name
// (a private chat, usually), then quotes the message on one line.
func payloadFor(channel *string, preview repository.AlertPreview) Payload {
	p := Payload{Title: preview.Sender, Body: shorten(preview.Text)}
	place := preview.Chat
	if channel == nil {
		place = "Lounge"
	} else {
		p.Chat = *channel
	}
	if p.Title == "" {
		p.Title = chat.PushTitle
	}
	if place != "" {
		p.Title += " · " + place
	}
	if p.Body == "" {
		p.Body = chat.PushBody
	}
	return p
}

func shorten(text string) string {
	runes := []rune(strings.Join(strings.Fields(text), " "))
	if len(runes) <= maxPreview {
		return string(runes)
	}
	return strings.TrimSpace(string(runes[:maxPreview-1])) + "…"
}

// PublishActivity alerts everyone who still has something unread a moment later.
func (s *Service) PublishActivity(ctx context.Context, activity chat.PushActivity) error {
	select {
	case <-time.After(s.settle):
	case <-ctx.Done():
		return errDelivery
	}
	people, err := s.recipients.AlertPeople(ctx, activity.ChannelID, activity.ExcludeHuman)
	if err != nil {
		return errLookup
	}
	var failure error
	for _, sub := range people {
		devices, err := s.devices.ForPerson(ctx, sub)
		if err != nil {
			failure = errLookup
			continue
		}
		for _, device := range devices {
			if err := s.alert(ctx, activity, sub, device); err != nil {
				failure = err // the other devices still get theirs
			}
		}
	}
	return failure
}

func (s *Service) alert(ctx context.Context, activity chat.PushActivity, sub string, device Subscription) error {
	endpoint, err := url.Parse(device.Endpoint)
	if err != nil || !s.allowed(endpoint) {
		_ = s.devices.Forget(ctx, device.Endpoint)
		return nil
	}
	for attempt := 1; ; attempt++ {
		preview, allowed, err := s.recipients.AlertPreview(ctx, activity.ChannelID, activity.ExcludeHuman, sub)
		if err != nil {
			return errLookup
		}
		if !allowed {
			return nil
		}
		message, _ := json.Marshal(payloadFor(activity.ChannelID, preview))
		retry, wait, err := s.post(ctx, device, message, topic(activity.ChannelID))
		if err == nil {
			return nil
		}
		if !retry || attempt == maxAttempts {
			return err
		}
		select {
		case <-time.After(max(wait, s.retryDelay<<(attempt-1))):
		case <-ctx.Done():
			return errDelivery
		}
	}
}

// topic lets the push service replace an alert still waiting for the phone with
// a newer one for the same chat. It must be base64url and at most 32 characters.
func topic(channel *string) string {
	id := ""
	if channel != nil {
		id = *channel
	}
	sum := sha256.Sum256([]byte("meowgram web push topic\n" + id))
	return base64.RawURLEncoding.EncodeToString(sum[:24])
}

func (s *Service) post(ctx context.Context, device Subscription, message []byte, topic string) (retry bool, wait time.Duration, err error) {
	response, err := webpushgo.SendNotificationWithContext(ctx, message, &webpushgo.Subscription{
		Endpoint: device.Endpoint,
		Keys:     webpushgo.Keys{P256dh: device.P256dh, Auth: device.Auth},
	}, &webpushgo.Options{
		HTTPClient: s.client, Subscriber: s.cfg.Subject, Topic: topic, TTL: ttl,
		Urgency: webpushgo.UrgencyHigh, VAPIDPublicKey: s.public, VAPIDPrivateKey: s.private,
	})
	if err != nil {
		return true, 0, errDelivery
	}
	defer response.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 4096))
	switch {
	case response.StatusCode >= 200 && response.StatusCode < 300:
		return false, 0, nil
	case response.StatusCode == http.StatusNotFound || response.StatusCode == http.StatusGone:
		// The person turned notifications off or removed the app.
		_ = s.devices.Forget(ctx, device.Endpoint)
		return false, 0, nil
	}
	if seconds, e := strconv.Atoi(response.Header.Get("Retry-After")); e == nil && seconds > 0 {
		wait = min(time.Duration(min(seconds, 60))*time.Second, maxRetryAfter)
	}
	return response.StatusCode == http.StatusTooManyRequests || response.StatusCode >= 500, wait, errDelivery
}
