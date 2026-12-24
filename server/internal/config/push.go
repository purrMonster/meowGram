package config

import (
	"errors"
	"os"
	"strconv"
	"time"
)

// Ntfy holds the optional iPhone alert provider. Disabled needs no other value.
type Ntfy struct {
	Enabled        bool
	BaseURL        string
	TokenFile      string
	RecipientsFile string
	Timeout        time.Duration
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
	n.BaseURL, n.TokenFile, n.RecipientsFile = os.Getenv("NTFY_BASE_URL"), os.Getenv("NTFY_TOKEN_FILE"), os.Getenv("NTFY_RECIPIENTS_FILE")
	if n.BaseURL == "" || n.TokenFile == "" || n.RecipientsFile == "" {
		return Ntfy{}, 0, errors.New("NTFY_BASE_URL, NTFY_TOKEN_FILE and NTFY_RECIPIENTS_FILE are required when NTFY_ENABLED=true")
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
