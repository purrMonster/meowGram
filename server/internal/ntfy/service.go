// Package ntfy alerts iPhones through the ntfy app, by default by way of ntfy.sh.
// It is off unless configured. Alerts carry no text, name or chat, and every
// person has their own unguessable topic.
package ntfy

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base32"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"meowgram/server/internal/chat"
)

const (
	maxAttempts   = 3
	maxRetryAfter = 5 * time.Second
	maxFileSize   = 1 << 20
	minKeySize    = 32

	// TestBody is what the "send a test" button delivers.
	TestBody = "Alerts are working"
)

// Every error is a fixed string: a wrapped one could contain a topic or token.
var (
	errConfig   = errors.New("invalid ntfy configuration")
	errToken    = errors.New("ntfy token file is unusable")
	errKey      = errors.New("ntfy topic key file is missing or shorter than 32 characters")
	errLookup   = errors.New("unable to check ntfy recipient")
	errDelivery = errors.New("ntfy did not accept one or more alerts")
)

type Config struct {
	BaseURL string
	// TokenFile is for a server that requires sign-in. ntfy.sh works without it.
	TokenFile string
	// TopicKeyFile holds the secret that every person's topic is derived from.
	TopicKeyFile string
	Timeout      time.Duration
}

// Recipients answers who may be alerted at this moment: current readers with
// something unread, who are not excluded and have not muted the conversation.
type Recipients interface {
	AlertPeople(ctx context.Context, channel *string, excludeSub string) ([]string, error)
	MayAlert(ctx context.Context, channel *string, excludeSub, sub string) (bool, error)
}

type Service struct {
	origin     string
	cfg        Config
	key        []byte
	recipients Recipients
	client     *http.Client
	retryDelay time.Duration
	// settle gives an open app time to mark the message read, so nobody's phone
	// rings for a chat they are looking at.
	settle time.Duration
}

// NewService validates the whole configuration, files included, so a mistake stops
// startup instead of silently losing alerts.
func NewService(cfg Config, recipients Recipients) (*Service, error) {
	origin, err := parseOrigin(cfg.BaseURL)
	if err != nil {
		return nil, err
	}
	if cfg.Timeout <= 0 || cfg.Timeout > 30*time.Second || recipients == nil {
		return nil, errConfig
	}
	key, err := readPrivate(cfg.TopicKeyFile)
	if key = bytes.TrimSpace(key); err != nil || len(key) < minKeySize {
		return nil, errKey
	}
	s := &Service{origin: origin, cfg: cfg, key: key, recipients: recipients, retryDelay: 500 * time.Millisecond, settle: 4 * time.Second, client: &http.Client{
		Timeout: cfg.Timeout,
		// A redirect could carry the topic and token to another host.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}
	if _, err = s.token(); err != nil {
		return nil, err
	}
	return s, nil
}

// Server is the address people enter in the ntfy app.
func (s *Service) Server() string { return s.origin }

// Topic is one person's private topic. On a server without sign-in, knowing it is
// enough to read the alerts, so show it to that person only. Changing the key
// changes every topic.
func (s *Service) Topic(sub string) string {
	mac := hmac.New(sha256.New, s.key)
	mac.Write([]byte("ntfy topic\n" + sub))
	return "meowgram-" + strings.ToLower(base32.StdEncoding.EncodeToString(mac.Sum(nil))[:26])
}

// SendTest alerts one person who asked for it.
func (s *Service) SendTest(ctx context.Context, sub string) error {
	token, err := s.token()
	if err != nil {
		return err
	}
	_, _, err = s.post(ctx, s.Topic(sub), token, TestBody)
	return err
}

func parseOrigin(raw string) (string, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || strings.ContainsAny(raw, "?#") || (u.Path != "" && u.Path != "/") {
		return "", errConfig
	}
	return "https://" + u.Host, nil
}

func readPrivate(path string) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxFileSize+1))
	if err == nil && len(data) > maxFileSize {
		err = errConfig
	}
	return data, err
}

// token is read every time, so it can be replaced without a restart.
func (s *Service) token() (string, error) {
	if s.cfg.TokenFile == "" {
		return "", nil
	}
	data, err := readPrivate(s.cfg.TokenFile)
	token := strings.TrimSpace(string(data))
	if err != nil || token == "" || strings.ContainsFunc(token, func(r rune) bool { return r <= ' ' || r > '~' }) {
		return "", errToken
	}
	return token, nil
}

// PublishActivity alerts everyone who still has something unread a moment later.
func (s *Service) PublishActivity(ctx context.Context, activity chat.PushActivity) error {
	select {
	case <-time.After(s.settle):
	case <-ctx.Done():
		return errDelivery
	}
	token, err := s.token()
	if err != nil {
		return err
	}
	people, err := s.recipients.AlertPeople(ctx, activity.ChannelID, activity.ExcludeHuman)
	if err != nil {
		return errLookup
	}
	var failure error
	for _, sub := range people {
		if err := s.alert(ctx, activity, sub, s.Topic(sub), token); err != nil {
			failure = err // the others still get theirs
		}
	}
	return failure
}

func (s *Service) alert(ctx context.Context, activity chat.PushActivity, sub, topic, token string) error {
	for attempt := 1; ; attempt++ {
		allowed, err := s.recipients.MayAlert(ctx, activity.ChannelID, activity.ExcludeHuman, sub)
		if err != nil {
			return errLookup
		}
		if !allowed {
			return nil
		}
		retry, wait, err := s.post(ctx, topic, token, chat.PushBody)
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

func (s *Service) post(ctx context.Context, topic, token, body string) (retry bool, wait time.Duration, err error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, s.origin+"/"+topic, strings.NewReader(body))
	if err != nil {
		return false, 0, errDelivery
	}
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	request.Header.Set("Title", chat.PushTitle)
	response, err := s.client.Do(request)
	if err != nil {
		return true, 0, errDelivery
	}
	defer response.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 4096))
	if response.StatusCode == http.StatusOK {
		return false, 0, nil
	}
	if seconds, e := strconv.Atoi(response.Header.Get("Retry-After")); e == nil && seconds > 0 {
		wait = min(time.Duration(min(seconds, 60))*time.Second, maxRetryAfter)
	}
	return response.StatusCode == http.StatusTooManyRequests || response.StatusCode >= 500, wait, errDelivery
}
