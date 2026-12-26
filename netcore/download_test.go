package onecore

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type recordProgress struct{ last, total int64 }

func (r *recordProgress) Progress(done, total int64) { r.last, r.total = done, total }

func TestDownloadThroughProfile(t *testing.T) {
	var gotCookie string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotCookie = r.Header.Get("Cookie")
		w.Write([]byte(strings.Repeat("a", 5000)))
	}))
	defer srv.Close()
	x, _ := startEngine(t, baseConfig(), nil)

	dest := filepath.Join(t.TempDir(), "file.bin")
	p := &recordProgress{}
	if err := x.Download("d1", "direct", srv.URL+"/f", `{"Cookie":"a=1"}`, dest, p); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(dest)
	if err != nil || len(b) != 5000 {
		t.Fatalf("file: %d bytes, %v", len(b), err)
	}
	if gotCookie != "a=1" {
		t.Fatalf("cookie not sent: %q", gotCookie)
	}
	if p.last != 5000 {
		t.Fatalf("progress: %d", p.last)
	}
}

func TestDownloadRefusesUnknownProfileAndBadStatus(t *testing.T) {
	srv := httptest.NewServer(http.NotFoundHandler())
	defer srv.Close()
	x, _ := startEngine(t, baseConfig(), nil)
	dest := filepath.Join(t.TempDir(), "f")
	if err := x.Download("d2", "nope", srv.URL, "", dest, nil); err == nil {
		t.Fatal("unknown profile was let through")
	}
	if err := x.Download("d3", "direct", srv.URL, "", dest, nil); err == nil {
		t.Fatal("404 counted as a download")
	}
	if _, err := os.Stat(dest); err == nil {
		t.Fatal("failed download left a file")
	}
	if err := x.Download("d4", "direct", "file:///etc/passwd", "", dest, nil); err == nil {
		t.Fatal("file: URL downloaded")
	}
}
