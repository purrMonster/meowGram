package config

import (
	"testing"
	"time"
)

func TestPushConfiguration(t *testing.T) {
	clear := func() {
		for _, name := range []string{"NTFY_ENABLED", "NTFY_BASE_URL", "NTFY_TOKEN_FILE", "NTFY_RECIPIENTS_FILE", "NTFY_TIMEOUT", "PUSH_COALESCE_INTERVAL"} {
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
	t.Setenv("NTFY_BASE_URL", "https://ntfy.example.com")
	t.Setenv("NTFY_TOKEN_FILE", "/run/secrets/token")
	t.Setenv("NTFY_RECIPIENTS_FILE", "/run/secrets/recipients")
	if n, _, err = loadPush(); err != nil || !n.Enabled || n.Timeout != 5*time.Second {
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
