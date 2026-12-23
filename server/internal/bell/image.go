package bell

import (
	"bytes"
	"encoding/base64"
	"errors"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"regexp"
	"strings"
)

const maxImageBytes = 128 << 10

var embeddedImage = regexp.MustCompile(`!\[([^\]\r\n]*)\]\(data:image/(png|jpeg);base64,([a-zA-Z0-9+/=]+)\)`)

// Keep binary data out of the text sent to notification providers. Only accept
// one bounded raster per message. Neither input form resolves a URL or a path.
func (s *Send) normalizeImage() error {
	format := ""
	if strings.Contains(s.Body, "](data:") {
		parts := embeddedImage.FindStringSubmatch(s.Body)
		if parts == nil || s.Image != "" {
			return errors.New("expected one embedded PNG or JPEG")
		}
		format, s.Image = parts[2], parts[3]
		s.Body = strings.Replace(s.Body, parts[0], "!["+parts[1]+"](cid:image)", 1)
		if strings.Contains(s.Body, "](data:") {
			return errors.New("only one embedded image is supported")
		}
	}
	if s.Image == "" {
		return nil
	}
	_, err := decodeRaster(s.Image, format)
	return err
}

func decodeRaster(encoded, format string) (image.Image, error) {
	if len(encoded) > base64.StdEncoding.EncodedLen(maxImageBytes) || strings.ContainsAny(encoded, "\r\n") {
		return nil, errors.New("invalid image encoding or image exceeds 128 KiB")
	}
	raw, err := base64.StdEncoding.Strict().DecodeString(encoded)
	if err != nil || len(raw) > maxImageBytes {
		return nil, errors.New("invalid base64 image or image exceeds 128 KiB")
	}
	cfg, kind, err := image.DecodeConfig(bytes.NewReader(raw))
	if err != nil || (kind != "png" && kind != "jpeg") || (format != "" && kind != format) ||
		cfg.Width < 1 || cfg.Height < 1 || cfg.Width > 2048 || cfg.Height > 2048 || cfg.Width*cfg.Height > 2097152 {
		return nil, errors.New("expected a PNG or JPEG up to 2048 pixels per side and 2097152 pixels total")
	}
	if kind == "png" && bytes.Contains(raw, []byte("acTL")) {
		return nil, errors.New("animated PNG is unsupported")
	}
	img, _, err := image.Decode(bytes.NewReader(raw))
	if err != nil {
		return nil, errors.New("damaged image")
	}
	return img, nil
}
