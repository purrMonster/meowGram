// Package immich stores and reads photos and videos in the household's Immich
// server. meowGram uses one dedicated account; its API key never leaves this
// process, and neither do Immich's own IDs, URLs or error texts.
package immich

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/google/uuid"
)

// Every error is a fixed string: a wrapped one could contain the key or address.
var (
	ErrConfig      = errors.New("invalid Immich configuration")
	ErrUnavailable = errors.New("Immich is unavailable")
	ErrKey         = errors.New("Immich refused the API key")
	ErrRejected    = errors.New("Immich does not accept this file")
	ErrNotReady    = errors.New("Immich has not prepared this version yet")
	ErrGone        = errors.New("Immich no longer has this file")
	ErrRange       = errors.New("range not satisfiable")
)

// Variant is one form in which a stored file can be read.
type Variant string

const (
	Thumbnail Variant = "thumbnail"
	Preview   Variant = "preview"
	Original  Variant = "original"
	Video     Variant = "video"
)

const headerTimeout = 60 * time.Second

type Config struct {
	APIURL  string
	KeyFile string
	CAFile  string
}

type Client struct {
	base    string
	keyFile string
	http    *http.Client
}

// New validates the settings and files. It does not contact Immich: chat must
// start without it.
func New(cfg Config) (*Client, error) {
	u, err := url.Parse(cfg.APIURL)
	if err != nil || u.Hostname() == "" || u.User != nil || strings.ContainsAny(cfg.APIURL, "?#") || !safeScheme(u) {
		return nil, ErrConfig
	}
	transport := &http.Transport{
		DialContext:           (&net.Dialer{Timeout: 10 * time.Second}).DialContext,
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: headerTimeout,
		IdleConnTimeout:       90 * time.Second,
		MaxIdleConnsPerHost:   16,
		ForceAttemptHTTP2:     true,
	}
	if cfg.CAFile != "" {
		pem, err := os.ReadFile(cfg.CAFile)
		pool, poolErr := x509.SystemCertPool()
		if err != nil || poolErr != nil || !pool.AppendCertsFromPEM(pem) {
			return nil, ErrConfig
		}
		transport.TLSClientConfig = &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}
	}
	c := &Client{base: strings.TrimRight(cfg.APIURL, "/"), keyFile: cfg.KeyFile, http: &http.Client{
		Transport: transport,
		// A redirect could carry the key to another host.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}
	if _, err = c.key(); err != nil {
		return nil, err
	}
	return c, nil
}

// Plain HTTP is only for the same machine or a container on the same network.
func safeScheme(u *url.URL) bool {
	if u.Scheme == "https" {
		return true
	}
	host := u.Hostname()
	ip := net.ParseIP(host)
	return u.Scheme == "http" && ((ip != nil && ip.IsLoopback()) || (ip == nil && !strings.Contains(host, ".")))
}

// key is read for each request, so a replaced key needs no restart.
func (c *Client) key() (string, error) {
	raw, err := os.ReadFile(c.keyFile)
	key := strings.TrimSpace(string(raw))
	if err != nil || key == "" || len(key) > 512 || strings.ContainsAny(key, " \t\r\n") {
		return "", ErrConfig
	}
	return key, nil
}

func (c *Client) do(ctx context.Context, method, path string, header http.Header, body io.Reader) (*http.Response, error) {
	key, err := c.key()
	if err != nil {
		return nil, ErrKey
	}
	req, err := http.NewRequestWithContext(ctx, method, c.base+path, body)
	if err != nil {
		return nil, ErrUnavailable
	}
	for name, values := range header {
		req.Header[name] = values
	}
	req.Header.Set("x-api-key", key)
	res, err := c.http.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, ErrUnavailable
	}
	if res.StatusCode == http.StatusUnauthorized || res.StatusCode == http.StatusForbidden {
		res.Body.Close()
		return nil, ErrKey
	}
	return res, nil
}

func (c *Client) getJSON(ctx context.Context, path string, target any) error {
	res, err := c.do(ctx, http.MethodGet, path, nil, nil)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(target) != nil {
		return ErrUnavailable
	}
	return nil
}

// Check returns the server's major version after proving that the key works.
func (c *Client) Check(ctx context.Context) (int, error) {
	var version struct {
		Major int `json:"major"`
	}
	if err := c.getJSON(ctx, "/server/version", &version); err != nil {
		return 0, err
	}
	var user struct {
		ID string `json:"id"`
	}
	if err := c.getJSON(ctx, "/users/me", &user); err != nil {
		return version.Major, err
	}
	if user.ID == "" {
		return version.Major, ErrUnavailable
	}
	return version.Major, nil
}

// Upload streams one file and returns Immich's asset ID. An error returned by
// file is passed on unchanged. The caller must make file stop blocking once
// Upload has returned an error, because it may still be read at that moment.
func (c *Client) Upload(ctx context.Context, name string, created time.Time, file io.Reader) (string, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	pipe, sink := io.Pipe()
	defer pipe.Close()
	form := multipart.NewWriter(sink)
	copied := make(chan error, 1)
	go func() {
		err := writeUpload(form, name, created, file)
		copied <- err // first, so that it is there once Immich has answered
		sink.CloseWithError(err)
	}()
	res, err := c.do(ctx, http.MethodPost, "/assets", http.Header{
		"Content-Type": {form.FormDataContentType()},
		"Accept":       {"application/json"},
	}, pipe)
	if err != nil {
		select {
		case fileErr := <-copied:
			if fileErr != nil && !errors.Is(fileErr, io.ErrClosedPipe) {
				return "", fileErr
			}
		default:
		}
		return "", err
	}
	defer res.Body.Close()
	switch {
	case res.StatusCode == http.StatusCreated, res.StatusCode == http.StatusOK:
	case res.StatusCode >= 400 && res.StatusCode < 500 && res.StatusCode != http.StatusTooManyRequests && res.StatusCode != http.StatusRequestTimeout:
		return "", ErrRejected
	default:
		return "", ErrUnavailable
	}
	// Success is only believable for the complete file.
	select {
	case err = <-copied:
		if err != nil {
			return "", err
		}
	default:
		return "", ErrUnavailable
	}
	var asset struct {
		ID     string `json:"id"`
		Status string `json:"status"`
	}
	if json.NewDecoder(io.LimitReader(res.Body, 1<<16)).Decode(&asset) != nil || (asset.Status != "created" && asset.Status != "duplicate") {
		return "", ErrUnavailable
	}
	id, err := uuid.Parse(asset.ID)
	if err != nil {
		return "", ErrUnavailable
	}
	return id.String(), nil
}

func writeUpload(form *multipart.Writer, name string, created time.Time, file io.Reader) error {
	stamp := created.UTC().Format("2006-01-02T15:04:05.000Z")
	for _, field := range [][2]string{{"fileCreatedAt", stamp}, {"fileModifiedAt", stamp}, {"filename", name}} {
		if err := form.WriteField(field[0], field[1]); err != nil {
			return err
		}
	}
	part, err := form.CreateFormFile("assetData", name)
	if err != nil {
		return err
	}
	if _, err = io.Copy(part, file); err != nil {
		return err
	}
	return form.Close()
}

var singleRange = regexp.MustCompile(`^bytes=(\d{1,18}-\d{0,18}|-\d{1,18})$`)

// Open reads one form of an asset. byteRange may be empty or one HTTP byte range.
// The caller closes the body and must check what it copied against the length.
func (c *Client) Open(ctx context.Context, asset string, variant Variant, byteRange string) (*http.Response, error) {
	path := "/assets/" + url.PathEscape(asset)
	switch variant {
	case Thumbnail, Preview:
		path += "/thumbnail?size=" + string(variant)
		byteRange = ""
	case Original:
		path += "/original"
	case Video:
		path += "/video/playback"
	default:
		return nil, ErrGone
	}
	header := http.Header{}
	if byteRange != "" {
		if !singleRange.MatchString(byteRange) {
			return nil, ErrRange
		}
		header.Set("Range", byteRange)
	}
	res, err := c.do(ctx, http.MethodGet, path, header, nil)
	if err != nil {
		return nil, err
	}
	if res.StatusCode == http.StatusOK || (res.StatusCode == http.StatusPartialContent && byteRange != "") {
		return res, nil
	}
	res.Body.Close()
	switch {
	case res.StatusCode == http.StatusRequestedRangeNotSatisfiable:
		return nil, ErrRange
	case res.StatusCode >= 300 && res.StatusCode < 500 && res.StatusCode != http.StatusTooManyRequests:
		return nil, c.whyMissing(ctx, asset)
	default:
		return nil, ErrUnavailable
	}
}

// whyMissing tells a preview that is still being made from a deleted file.
func (c *Client) whyMissing(ctx context.Context, asset string) error {
	res, err := c.do(ctx, http.MethodGet, "/assets/"+url.PathEscape(asset), nil, nil)
	if err != nil {
		return err
	}
	res.Body.Close()
	switch {
	case res.StatusCode == http.StatusOK:
		return ErrNotReady
	case res.StatusCode == http.StatusNotFound || res.StatusCode == http.StatusBadRequest:
		return ErrGone
	default:
		return ErrUnavailable
	}
}
