package config

import (
	"testing"
	"time"
)

func TestPushConfiguration(t *testing.T) {
	clear := func() {
		for _, name := range []string{"NTFY_ENABLED", "NTFY_BASE_URL", "NTFY_TOKEN_FILE", "NTFY_TOPIC_KEY_FILE", "NTFY_TIMEOUT", "PUSH_COALESCE_INTERVAL"} {
			t.Setenv(name, "")
		}
	}
	clear()
	n, interval, err := loadPush()
	if err != nil || n.Enabled || interval != 30*time.Second {
		t.Fatalf("defaults: %+v %v %v", n, interval, err)
	}
	t.Setenv("NTFY_ENABLED", "true")
	if _, _, err = loadPush(); err == nil {
		t.Fatal("enabled without its settings")
	}
	t.Setenv("NTFY_TOPIC_KEY_FILE", "/run/secrets/ntfy-topic-key")
	if n, _, err = loadPush(); err != nil || !n.Enabled || n.BaseURL != "https://ntfy.sh" || n.TokenFile != "" || n.Timeout != 5*time.Second {
		t.Fatalf("enabled: %+v %v", n, err)
	}
	for name, value := range map[string]string{"NTFY_TIMEOUT": "0s", "PUSH_COALESCE_INTERVAL": "2h", "NTFY_ENABLED": "maybe"} {
		t.Run(name, func(t *testing.T) {
			t.Setenv(name, value)
			if _, _, err := loadPush(); err == nil {
				t.Fatal("invalid value accepted")
			}
		})
	}
}

func TestWebPushConfiguration(t *testing.T) {
	for _, name := range []string{"WEB_PUSH_ENABLED", "WEB_PUSH_KEY_FILE", "WEB_PUSH_SUBJECT", "WEB_PUSH_TIMEOUT"} {
		t.Setenv(name, "")
	}
	if w, err := loadWebPush(); err != nil || w.Enabled {
		t.Fatalf("off by default: %+v %v", w, err)
	}
	t.Setenv("WEB_PUSH_ENABLED", "true")
	if _, err := loadWebPush(); err == nil {
		t.Fatal("enabled without its key and subject")
	}
	t.Setenv("WEB_PUSH_KEY_FILE", "/run/secrets/web-push-vapid.pem")
	t.Setenv("WEB_PUSH_SUBJECT", "barista@example.home.arpa")
	if w, err := loadWebPush(); err != nil || !w.Enabled || w.Timeout != 10*time.Second {
		t.Fatalf("enabled: %+v %v", w, err)
	}
	for name, value := range map[string]string{"WEB_PUSH_TIMEOUT": "1m", "WEB_PUSH_ENABLED": "maybe"} {
		t.Run(name, func(t *testing.T) {
			t.Setenv(name, value)
			if _, err := loadWebPush(); err == nil {
				t.Fatal("invalid value accepted")
			}
		})
	}
}
