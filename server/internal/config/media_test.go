package config

import (
	"testing"
	"time"
)

func TestMediaConfiguration(t *testing.T) {
	for _, name := range []string{"MEDIA_ENABLED", "IMMICH_API_KEY_FILE", "IMMICH_CA_FILE", "MEDIA_IMAGE_MAX_MIB", "MEDIA_VIDEO_MAX_MIB", "MEDIA_UPLOAD_TIMEOUT"} {
		t.Setenv(name, "")
	}
	const url = "https://immich.example.home.arpa/api"
	if m, err := loadMedia(url); err != nil || m.Enabled {
		t.Fatalf("defaults: %+v %v", m, err)
	}
	t.Setenv("MEDIA_ENABLED", "true")
	if _, err := loadMedia(url); err == nil {
		t.Fatal("enabled without a key")
	}
	t.Setenv("IMMICH_API_KEY_FILE", "/run/secrets/immich")
	if _, err := loadMedia(""); err == nil {
		t.Fatal("enabled without an address")
	}
	m, err := loadMedia(url)
	if err != nil || !m.Enabled || m.ImageMaxBytes != 40*mib || m.VideoMaxBytes != 90*mib || m.UploadTimeout != 10*time.Minute {
		t.Fatalf("enabled: %+v %v", m, err)
	}
	for name, value := range map[string]string{"MEDIA_ENABLED": "maybe", "MEDIA_IMAGE_MAX_MIB": "0", "MEDIA_VIDEO_MAX_MIB": "9999", "MEDIA_UPLOAD_TIMEOUT": "1s"} {
		t.Run(name, func(t *testing.T) {
			t.Setenv(name, value)
			if _, err := loadMedia(url); err == nil {
				t.Fatal("invalid value accepted")
			}
		})
	}
}
