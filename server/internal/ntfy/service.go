// Package ntfy alerts iPhones through the owner's ntfy server. It is off unless
// configured. Each person has one opaque, access-controlled topic; the mapping
// from person to topic is private to the server host.
package ntfy

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"meowgram/server/internal/chat"
)

const (
	maxAttempts   = 3
	maxRetryAfter = 5 * time.Second
	maxFileSize   = 1 << 20
)

// Every error is a fixed string: a wrapped one could contain a topic or token.
var (
	errConfig     = errors.New("invalid ntfy configuration")
	errToken      = errors.New("ntfy token file is unusable")
	errRecipients = errors.New("ntfy recipients file is unusable")
	errLookup     = errors.New("unable to check ntfy recipient")
	errDelivery   = errors.New("ntfy did not accept one or more alerts")
)

var topicPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)

type Config struct {
	BaseURL        string
	TokenFile      string
	RecipientsFile string
	Timeout        time.Duration
}

// Recipients answers whether one person may be alerted at this moment.
type Recipients interface {
	MayAlert(ctx context.Context, channel *string, excludeSub, sub string) (bool, error)
}

type Service struct {
	origin     string
	cfg        Config
	recipients Recipients
	client     *http.Client
	retryDelay time.Duration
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
	s := &Service{origin: origin, cfg: cfg, recipients: recipients, retryDelay: 500 * time.Millisecond, client: &http.Client{
		Timeout: cfg.Timeout,
		// A redirect could carry the topic and token to another host.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}
	if _, err = s.token(); err != nil {
		return nil, err
	}
	if _, err = s.topics(); err != nil {
		return nil, err
	}
	return s, nil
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

func (s *Service) token() (string, error) {
	data, err := readPrivate(s.cfg.TokenFile)
	token := strings.TrimSpace(string(data))
	if err != nil || token == "" || strings.ContainsFunc(token, func(r rune) bool { return r <= ' ' || r > '~' }) {
		return "", errToken
	}
	return token, nil
}

// topics reads the person-to-topic mapping. Two people sharing a topic would see
// each other's alerts, so that is an error too.
func (s *Service) topics() (map[string]string, error) {
	data, err := readPrivate(s.cfg.RecipientsFile)
	if err != nil {
		return nil, errRecipients
	}
	var topics map[string]string
	if json.Unmarshal(data, &topics) != nil || topics == nil {
		return nil, errRecipients
	}
	used := map[string]bool{}
	for sub, topic := range topics {
		if sub == "" || used[topic] || !topicPattern.MatchString(topic) {
			return nil, errRecipients
		}
		used[topic] = true
	}
	return topics, nil
}

// PublishActivity alerts each mapped person who may be alerted now. The files are
// read every time, so removing someone's mapping stops their alerts at once.
func (s *Service) PublishActivity(ctx context.Context, activity chat.PushActivity) error {
	token, err := s.token()
	if err != nil {
		return err
	}
	topics, err := s.topics()
	if err != nil {
		return err
	}
	subs := make([]string, 0, len(topics))
	for sub := range topics {
		subs = append(subs, sub)
	}
	slices.Sort(subs)
	var failure error
	for _, sub := range subs {
		if err := s.alert(ctx, activity, sub, topics[sub], token); err != nil {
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
		retry, wait, err := s.post(ctx, topic, token)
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

func (s *Service) post(ctx context.Context, topic, token string) (retry bool, wait time.Duration, err error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, s.origin+"/"+topic, strings.NewReader(chat.PushBody))
	if err != nil {
		return false, 0, errDelivery
	}
	request.Header.Set("Authorization", "Bearer "+token)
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
