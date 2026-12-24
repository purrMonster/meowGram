package handler

import (
	"bytes"
	"slices"
)

type mediaType struct{ kind, mime, ext string }

var (
	heifBrands = []string{"heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"}
	mp4Brands  = []string{"isom", "iso2", "iso3", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "dash", "mmp4", "MSNV", "M4V ", "XAVC"}
	threeGP    = []string{"3gp4", "3gp5", "3gp6", "3gp7", "3g2a"}
)

// sniffMedia decides from the first bytes of a file. The name and type a client
// claims are never used, so an SVG or HTML page can't pass for a photo.
func sniffMedia(head []byte) (mediaType, bool) {
	switch {
	case bytes.HasPrefix(head, []byte("\xff\xd8\xff")):
		return mediaType{"image", "image/jpeg", "jpg"}, true
	case bytes.HasPrefix(head, []byte("\x89PNG\r\n\x1a\n")):
		return mediaType{"image", "image/png", "png"}, true
	case bytes.HasPrefix(head, []byte("GIF87a")), bytes.HasPrefix(head, []byte("GIF89a")):
		return mediaType{"image", "image/gif", "gif"}, true
	case len(head) >= 12 && string(head[:4]) == "RIFF" && string(head[8:12]) == "WEBP":
		return mediaType{"image", "image/webp", "webp"}, true
	case len(head) >= 12 && string(head[4:8]) == "ftyp":
		switch brand := string(head[8:12]); {
		case slices.Contains(heifBrands, brand):
			return mediaType{"image", "image/heic", "heic"}, true
		case brand == "qt  ":
			return mediaType{"video", "video/quicktime", "mov"}, true
		case slices.Contains(mp4Brands, brand):
			return mediaType{"video", "video/mp4", "mp4"}, true
		case slices.Contains(threeGP, brand):
			return mediaType{"video", "video/3gpp", "3gp"}, true
		}
	}
	return mediaType{}, false
}
