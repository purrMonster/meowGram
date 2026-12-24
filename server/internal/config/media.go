package config

import (
	"errors"
	"os"
	"strconv"
	"time"
)

// Media holds the optional photo and video sharing. Disabled needs no other value.
type Media struct {
	Enabled       bool
	APIURL        string
	KeyFile       string
	CAFile        string
	ImageMaxBytes int64
	VideoMaxBytes int64
	UploadTimeout time.Duration
}

const mib = 1 << 20

func loadMedia(apiURL string) (Media, error) {
	var m Media
	var err error
	if raw := os.Getenv("MEDIA_ENABLED"); raw != "" {
		if m.Enabled, err = strconv.ParseBool(raw); err != nil {
			return Media{}, errors.New("MEDIA_ENABLED must be true or false")
		}
	}
	if !m.Enabled {
		return m, nil
	}
	m.APIURL, m.KeyFile, m.CAFile = apiURL, os.Getenv("IMMICH_API_KEY_FILE"), os.Getenv("IMMICH_CA_FILE")
	if m.APIURL == "" || m.KeyFile == "" {
		return Media{}, errors.New("IMMICH_API_URL and IMMICH_API_KEY_FILE are required when MEDIA_ENABLED=true")
	}
	if m.ImageMaxBytes, err = boundedMiB("MEDIA_IMAGE_MAX_MIB", 40, 500); err != nil {
		return Media{}, err
	}
	// 90, because Cloudflare's free plan refuses request bodies over 100 MB.
	if m.VideoMaxBytes, err = boundedMiB("MEDIA_VIDEO_MAX_MIB", 90, 4096); err != nil {
		return Media{}, err
	}
	m.UploadTimeout, err = boundedDuration("MEDIA_UPLOAD_TIMEOUT", 10*time.Minute, 10*time.Second, 2*time.Hour)
	return m, err
}

func boundedMiB(name string, fallback, most int64) (int64, error) {
	raw := os.Getenv(name)
	if raw == "" {
		return fallback * mib, nil
	}
	value, err := strconv.ParseInt(raw, 10, 64)
	if err != nil || value < 1 || value > most {
		return 0, errors.New(name + " must be a whole number of MiB between 1 and " + strconv.FormatInt(most, 10))
	}
	return value * mib, nil
}
