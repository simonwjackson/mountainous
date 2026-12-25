package main

import (
	"bytes"
	"compress/gzip"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
)

// The homeserver here is Synapse as it is: it knows the file and the token, and
// no Range, and it packs the file for who allows that.
func restProxy(t *testing.T, file []byte) *httptest.Server {
	t.Helper()
	matrix := site(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer adas-token" || r.Header.Get("Range") != "" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		if r.URL.EscapedPath() != restPath+"x/a%20b" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "video/mp4")
		if strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			w.Header().Set("Content-Encoding", "gzip")
			z := gzip.NewWriter(w)
			_, _ = z.Write(file)
			_ = z.Close()
			return
		}
		w.Header().Set("Content-Length", fmt.Sprint(len(file)))
		_, _ = w.Write(file)
	})
	rest, err := NewRest(matrix.URL)
	if err != nil {
		t.Fatal(err)
	}
	fetcher := NewFetcher(func(netip.AddrPort) bool { return false })
	s := httptest.NewServer(NewServer(fetcher, NewSignIn(matrix.URL, simon), nil, rest, testLimits))
	t.Cleanup(s.Close)
	return s
}

func download(t *testing.T, proxy *httptest.Server, token, path, from string) (*http.Response, []byte) {
	t.Helper()
	request, _ := http.NewRequest(http.MethodGet, proxy.URL+restPath+path, nil)
	request.Header.Set("Authorization", "Bearer "+token)
	if from != "" {
		request.Header.Set("Range", from)
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	if err != nil {
		t.Fatal(err)
	}
	return response, body
}

func TestADownloadGoesOnWhereItStopped(t *testing.T) {
	file := make([]byte, 3<<20)
	for i := range file {
		file[i] = byte(i * 7 / 5)
	}
	proxy := restProxy(t, file)
	half := len(file)/2 + 3
	response, body := download(t, proxy, "adas-token", "x/a%20b", fmt.Sprintf("bytes=%d-", half))
	want := fmt.Sprintf("bytes %d-%d/%d", half, len(file)-1, len(file))
	if response.StatusCode != http.StatusPartialContent || response.Header.Get("Content-Range") != want || !bytes.Equal(body, file[half:]) {
		t.Fatalf("got %d, %q, %d bytes", response.StatusCode, response.Header.Get("Content-Range"), len(body))
	}
	if response.ContentLength != int64(len(file)-half) || response.Header.Get("Content-Type") != "video/mp4" {
		t.Fatalf("got %d, %s", response.ContentLength, response.Header.Get("Content-Type"))
	}
	// Forms that no download uses bring all of it, as Synapse would.
	for _, from := range []string{"", "bytes=0-", "bytes=-5", "bytes=1-5", "bytes=1-,9-", "lines=4-"} {
		response, body = download(t, proxy, "adas-token", "x/a%20b", from)
		if response.StatusCode != http.StatusOK || !bytes.Equal(body, file) {
			t.Fatalf("%q: got %d, %d bytes", from, response.StatusCode, len(body))
		}
	}
	// It has all of it already, or another file.
	response, _ = download(t, proxy, "adas-token", "x/a%20b", fmt.Sprintf("bytes=%d-", len(file)))
	if response.StatusCode != http.StatusRequestedRangeNotSatisfiable {
		t.Fatalf("got %d", response.StatusCode)
	}
	// Synapse decides who may have it, and what there is.
	for path, want := range map[string]int{"x/a%20b": http.StatusUnauthorized, "x/other": http.StatusUnauthorized} {
		if response, _ = download(t, proxy, "made-up", path, "bytes=5-"); response.StatusCode != want {
			t.Fatalf("%s: got %d, want %d", path, response.StatusCode, want)
		}
	}
	if response, _ = download(t, proxy, "adas-token", "x/other", "bytes=5-"); response.StatusCode != http.StatusNotFound {
		t.Fatalf("got %d", response.StatusCode)
	}
}

// The app's HTTP library allows gzip with each request, also with a Range.
func TestADownloadGoesOnForWhoAllowsPackedAnswers(t *testing.T) {
	file := bytes.Repeat([]byte("a file that packs well. "), 1<<12)
	proxy := restProxy(t, file)
	ask := func(method, from string) (*http.Response, []byte) {
		request, _ := http.NewRequest(method, proxy.URL+restPath+"x/a%20b", nil)
		request.Header.Set("Authorization", "Bearer adas-token")
		request.Header.Set("Accept-Encoding", "gzip")
		request.Header.Set("Range", from)
		response, err := http.DefaultClient.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		body, err := io.ReadAll(response.Body)
		if err != nil {
			t.Fatal(err)
		}
		return response, body
	}
	response, body := ask(http.MethodGet, "bytes=1000-")
	if response.StatusCode != http.StatusPartialContent || response.Header.Get("Content-Encoding") != "" || !bytes.Equal(body, file[1000:]) {
		t.Fatalf("got %d, %q, %d bytes", response.StatusCode, response.Header.Get("Content-Encoding"), len(body))
	}
	// All of it may come packed, as Synapse sends it.
	response, _ = ask(http.MethodGet, "bytes=0-")
	if response.StatusCode != http.StatusOK || response.Header.Get("Content-Encoding") != "gzip" {
		t.Fatalf("got %d, %q", response.StatusCode, response.Header.Get("Content-Encoding"))
	}
	// Who asks only for the head gets that of the whole file.
	if response, _ = ask(http.MethodHead, "bytes=1000-"); response.StatusCode != http.StatusOK {
		t.Fatalf("got %d", response.StatusCode)
	}
}
