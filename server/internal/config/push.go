package config

import (
	"errors"
	"os"
	"strconv"
	"time"
)

// Ntfy holds the optional iPhone alert provider. Disabled needs no other value.
type Ntfy struct {
	Enabled      bool
	BaseURL      string
	TokenFile    string // optional
	TopicKeyFile string
	Timeout      time.Duration
}

// WebPush holds the optional Web Push provider for browsers and Home Screen apps.
// Disabled needs no other value.
type WebPush struct {
	Enabled bool
	KeyFile string
	Subject string
	Timeout time.Duration
	// PublicKey is set at startup from KeyFile, for /api/client-config.
	PublicKey string
}

func loadWebPush() (WebPush, error) {
	w := WebPush{Timeout: 10 * time.Second}
	if raw := os.Getenv("WEB_PUSH_ENABLED"); raw != "" {
		var err error
		if w.Enabled, err = strconv.ParseBool(raw); err != nil {
			return WebPush{}, errors.New("WEB_PUSH_ENABLED must be true or false")
		}
	}
	if !w.Enabled {
		return w, nil
	}
	w.KeyFile, w.Subject = os.Getenv("WEB_PUSH_KEY_FILE"), os.Getenv("WEB_PUSH_SUBJECT")
	if w.KeyFile == "" || w.Subject == "" {
		return WebPush{}, errors.New("WEB_PUSH_KEY_FILE and WEB_PUSH_SUBJECT are required when WEB_PUSH_ENABLED=true")
	}
	var err error
	w.Timeout, err = boundedDuration("WEB_PUSH_TIMEOUT", 10*time.Second, 100*time.Millisecond, 30*time.Second)
	return w, err
}

func loadPush() (Ntfy, time.Duration, error) {
	interval, err := boundedDuration("PUSH_COALESCE_INTERVAL", 30*time.Second, time.Second, time.Hour)
	if err != nil {
		return Ntfy{}, 0, err
	}
	n := Ntfy{Timeout: 5 * time.Second}
	if raw := os.Getenv("NTFY_ENABLED"); raw != "" {
		if n.Enabled, err = strconv.ParseBool(raw); err != nil {
			return Ntfy{}, 0, errors.New("NTFY_ENABLED must be true or false")
		}
	}
	if !n.Enabled {
		return n, interval, nil
	}
	n.BaseURL, n.TokenFile, n.TopicKeyFile = os.Getenv("NTFY_BASE_URL"), os.Getenv("NTFY_TOKEN_FILE"), os.Getenv("NTFY_TOPIC_KEY_FILE")
	if n.BaseURL == "" {
		n.BaseURL = "https://ntfy.sh"
	}
	if n.TopicKeyFile == "" {
		return Ntfy{}, 0, errors.New("NTFY_TOPIC_KEY_FILE is required when NTFY_ENABLED=true")
	}
	n.Timeout, err = boundedDuration("NTFY_TIMEOUT", 5*time.Second, 100*time.Millisecond, 30*time.Second)
	return n, interval, err
}

func boundedDuration(name string, fallback, least, most time.Duration) (time.Duration, error) {
	raw := os.Getenv(name)
	if raw == "" {
		return fallback, nil
	}
	value, err := time.ParseDuration(raw)
	if err != nil || value < least || value > most {
		return 0, errors.New(name + " must be a duration between " + least.String() + " and " + most.String())
	}
	return value, nil
}
