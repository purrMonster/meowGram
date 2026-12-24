package immich

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const (
	testKey   = "synthetic-key"
	testAsset = "11111111-2222-4333-8444-555555555555"
)

func newClient(t *testing.T, handler http.HandlerFunc) *Client {
	t.Helper()
	server := httptest.NewServer(handler)
	t.Cleanup(server.Close)
	c, err := New(Config{APIURL: server.URL + "/api/", KeyFile: keyFile(t, testKey+"\n")})
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func keyFile(t *testing.T, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "key")
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestConfiguration(t *testing.T) {
	good := keyFile(t, testKey)
	for name, test := range map[string]struct {
		cfg Config
		ok  bool
	}{
		"https":           {Config{APIURL: "https://immich.example.home.arpa/api", KeyFile: good}, true},
		"loopback":        {Config{APIURL: "http://127.0.0.1:2283/api", KeyFile: good}, true},
		"container":       {Config{APIURL: "http://immich-server:2283/api", KeyFile: good}, true},
		"plain http":      {Config{APIURL: "http://immich.example.home.arpa/api", KeyFile: good}, false},
		"plain http addr": {Config{APIURL: "http://192.0.2.1/api", KeyFile: good}, false},
		"credentials":     {Config{APIURL: "https://user:pass@immich.example.home.arpa/api", KeyFile: good}, false},
		"query":           {Config{APIURL: "https://immich.example.home.arpa/api?key=x", KeyFile: good}, false},
		"no key file":     {Config{APIURL: "https://immich.example.home.arpa/api", KeyFile: good + "x"}, false},
		"empty key":       {Config{APIURL: "https://immich.example.home.arpa/api", KeyFile: keyFile(t, "\n")}, false},
		"two lines":       {Config{APIURL: "https://immich.example.home.arpa/api", KeyFile: keyFile(t, "a\nb")}, false},
		"bad CA":          {Config{APIURL: "https://immich.example.home.arpa/api", KeyFile: good, CAFile: good}, false},
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := New(test.cfg); (err == nil) != test.ok {
				t.Fatalf("err=%v", err)
			}
		})
	}
}

func TestUploadMatchesTheImmichContract(t *testing.T) {
	file := bytes.Repeat([]byte("photo"), 100_000)
	created := time.Date(2026, 1, 2, 3, 4, 5, 0, time.FixedZone("IST", 19800))
	c := newClient(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || r.URL.Path != "/api/assets" || r.Header.Get("x-api-key") != testKey {
			t.Errorf("request %s %s", r.Method, r.URL.Path)
		}
		form, err := r.MultipartReader()
		if err != nil {
			t.Error(err)
			return
		}
		got := map[string]string{}
		for {
			part, err := form.NextPart()
			if err != nil {
				break
			}
			data, _ := io.ReadAll(part)
			got[part.FormName()] = string(data)
			if part.FormName() == "assetData" && part.FileName() != "a.jpg" {
				t.Errorf("file name %q", part.FileName())
			}
		}
		if got["assetData"] != string(file) || got["fileCreatedAt"] != "2026-01-01T21:34:05.000Z" || got["fileModifiedAt"] != got["fileCreatedAt"] || got["filename"] != "a.jpg" {
			t.Error("upload fields differ")
		}
		w.WriteHeader(201)
		io.WriteString(w, `{"id":"`+testAsset+`","status":"created"}`)
	})
	id, err := c.Upload(context.Background(), "a.jpg", created, bytes.NewReader(file))
	if err != nil || id != testAsset {
		t.Fatalf("%q %v", id, err)
	}
}

func TestUploadFailures(t *testing.T) {
	broken := errors.New("client went away")
	for name, test := range map[string]struct {
		status int
		body   string
		file   io.Reader
		want   error
	}{
		"duplicate is fine": {200, `{"id":"` + testAsset + `","status":"duplicate"}`, strings.NewReader("x"), nil},
		"key refused":       {401, `{"message":"` + testKey + `"}`, strings.NewReader("x"), ErrKey},
		"no permission":     {403, `{}`, strings.NewReader("x"), ErrKey},
		"unsupported":       {400, `{}`, strings.NewReader("x"), ErrRejected},
		"server error":      {500, `{}`, strings.NewReader("x"), ErrUnavailable},
		"redirect":          {307, ``, strings.NewReader("x"), ErrUnavailable},
		"not an ID":         {201, `{"id":"../users","status":"created"}`, strings.NewReader("x"), ErrUnavailable},
		"unknown status":    {201, `{"id":"` + testAsset + `","status":"later"}`, strings.NewReader("x"), ErrUnavailable},
		"broken file":       {201, `{"id":"` + testAsset + `","status":"created"}`, io.MultiReader(strings.NewReader("x"), failing{broken}), broken},
	} {
		t.Run(name, func(t *testing.T) {
			c := newClient(t, func(w http.ResponseWriter, r *http.Request) {
				_, err := io.Copy(io.Discard, r.Body)
				if test.want == broken && err == nil {
					t.Error("Immich was given an incomplete file as a complete one")
				}
				w.Header().Set("Location", "/elsewhere")
				w.WriteHeader(test.status)
				io.WriteString(w, test.body)
			})
			_, err := c.Upload(context.Background(), "a.jpg", time.Now(), test.file)
			if !errors.Is(err, test.want) {
				t.Fatalf("got %v, want %v", err, test.want)
			}
			if err != nil && strings.Contains(err.Error(), testKey) {
				t.Fatal("key in error")
			}
		})
	}
}

// Immich can refuse before it has read a file that then never ends.
func TestUploadDoesNotWaitForTheFileAfterARefusal(t *testing.T) {
	c := newClient(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Connection", "close") // or Go's own server would first read the body
		w.WriteHeader(401)
	})
	source, writer := io.Pipe()
	defer writer.Close()
	done := make(chan error, 1)
	go func() {
		_, err := c.Upload(context.Background(), "a.jpg", time.Now(), source)
		done <- err
	}()
	select {
	case err := <-done:
		if !errors.Is(err, ErrKey) {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("still waiting")
	}
}

type failing struct{ err error }

func (f failing) Read([]byte) (int, error) { return 0, f.err }

func TestOpen(t *testing.T) {
	info := 200
	reply := 200
	var path, byteRange string
	c := newClient(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/assets/"+testAsset {
			w.WriteHeader(info)
			return
		}
		path, byteRange = strings.TrimPrefix(r.URL.String(), "/api/assets/"+testAsset), r.Header.Get("Range")
		w.WriteHeader(reply)
	})
	open := func(v Variant, r string) error {
		res, err := c.Open(context.Background(), testAsset, v, r)
		if err == nil {
			res.Body.Close()
		}
		return err
	}
	for v, want := range map[Variant]string{Thumbnail: "/thumbnail?size=thumbnail", Preview: "/thumbnail?size=preview", Original: "/original", Video: "/video/playback"} {
		if err := open(v, ""); err != nil || path != want {
			t.Fatalf("%s: %q %v", v, path, err)
		}
	}
	reply = 206
	for _, r := range []string{"bytes=0-", "bytes=5-9", "bytes=-100"} {
		if err := open(Video, r); err != nil || byteRange != r {
			t.Fatalf("%s: %q %v", r, byteRange, err)
		}
	}
	for _, r := range []string{"bytes=0-1,5-6", "items=0-1", "bytes=-", "bytes=a-b"} {
		if err := open(Video, r); !errors.Is(err, ErrRange) {
			t.Fatalf("%s: %v", r, err)
		}
	}
	for _, test := range []struct {
		reply, info int
		want        error
	}{{404, 200, ErrNotReady}, {302, 200, ErrNotReady}, {404, 400, ErrGone}, {404, 404, ErrGone}, {416, 200, ErrRange}, {500, 200, ErrUnavailable}, {429, 200, ErrUnavailable}, {401, 200, ErrKey}, {404, 500, ErrUnavailable}} {
		reply, info = test.reply, test.info
		if err := open(Preview, ""); !errors.Is(err, test.want) {
			t.Fatalf("%+v: %v", test, err)
		}
	}
	if err := open("faces", ""); !errors.Is(err, ErrGone) {
		t.Fatal(err)
	}
}

func TestCheck(t *testing.T) {
	user := 200
	c := newClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/server/version":
			io.WriteString(w, `{"major":3,"minor":4,"patch":1}`)
		case "/api/users/me":
			w.WriteHeader(user)
			io.WriteString(w, `{"id":"u"}`)
		}
	})
	if major, err := c.Check(context.Background()); err != nil || major != 3 {
		t.Fatal(major, err)
	}
	user = 401
	if _, err := c.Check(context.Background()); !errors.Is(err, ErrKey) {
		t.Fatal(err)
	}
}
