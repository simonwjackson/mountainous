package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"sync/atomic"
	"testing"
)

// klipyItem is one GIF as KLIPY describes it, with an hd of so many bytes.
func klipyItem(title string, hd int) string {
	file := func(name string, side, size int) string {
		return fmt.Sprintf(`{"url":"https://static.klipy.example/%s","width":%d,"height":%d,"size":%d}`, name, side, side/2, size)
	}
	return fmt.Sprintf(`{"title":%q,"slug":"x","file":{
		"hd":{"gif":%s},"md":{"gif":%s},
		"sm":{"gif":%s,"webp":%s},"xs":{"webp":%s}}}`,
		title, file("hd.gif", 498, hd), file("md.gif", 400, 30<<10),
		file("sm.gif", 220, 9000), file("sm.webp", 220, 8000), file("xs.webp", 90, 900))
}

// gifProxy runs the proxy with a key, against this KLIPY.
func gifProxy(t *testing.T, klipy *httptest.Server) *httptest.Server {
	t.Helper()
	signIn := NewSignIn(homeserver(t, new(atomic.Int32)).URL, simon)
	allow := func(to netip.AddrPort) bool { return klipy.Listener.Addr().String() == to.String() }
	gifs := NewGIFs(klipy.URL+"/api/v1/", "secret-key\n")
	s := httptest.NewServer(NewServer(NewFetcher(allow), signIn, gifs, http.NotFoundHandler(), testLimits))
	t.Cleanup(s.Close)
	return s
}

func searchGIFs(t *testing.T, proxy *httptest.Server, body string) (*http.Response, []byte) {
	t.Helper()
	return send(t, proxy, http.MethodPost, "/_whomever/v1/gifs", "Bearer simons-token", body)
}

func TestGIFsComeFromKLIPYWithoutAWordAboutHim(t *testing.T) {
	var log bytes.Buffer
	before := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&log, nil)))
	t.Cleanup(func() { slog.SetDefault(before) })
	var asked []*http.Request
	klipy := site(t, func(w http.ResponseWriter, r *http.Request) {
		asked = append(asked, r)
		more := r.URL.Query().Get("page") == "1"
		// The first is too large to send whole, the last has no picture at all.
		fmt.Fprintf(w, `{"result":true,"data":{"data":[%s,%s,{"title":"no"}],"current_page":1,"has_next":%t}}`,
			klipyItem("A kite\u202e over\nthe sea", 1<<20), klipyItem("Sea", 40<<10), more)
	})
	proxy := gifProxy(t, klipy)
	response, body := searchGIFs(t, proxy, `{"query":" kite & sea ","after":null}`)
	if response.StatusCode != http.StatusOK {
		t.Fatalf("%d %s", response.StatusCode, body)
	}
	var page GIFPage
	if err := json.Unmarshal(body, &page); err != nil {
		t.Fatal(err)
	}
	if len(page.GIFs) != 2 || page.By != "KLIPY" || page.Next == nil || *page.Next != "2" {
		t.Fatalf("got %s", body)
	}
	kite, sea := page.GIFs[0], page.GIFs[1]
	small := Picture{URL: "https://static.klipy.example/sm.webp", Width: 220, Height: 110}
	if kite.Words != "A kite over the sea" || kite.Small != small || !strings.HasSuffix(kite.Whole.URL, "md.gif") || !strings.HasSuffix(sea.Whole.URL, "hd.gif") {
		t.Fatalf("got %+v %+v", kite, sea)
	}
	// The next page, and what people like now.
	response, body = searchGIFs(t, proxy, `{"query":"kite","after":"2"}`)
	if response.StatusCode != http.StatusOK || !strings.Contains(string(body), `"next":null`) {
		t.Fatalf("%d %s", response.StatusCode, body)
	}
	searchGIFs(t, proxy, `{"query":""}`)
	for i, want := range []string{"/api/v1/secret-key/gifs/search", "/api/v1/secret-key/gifs/search", "/api/v1/secret-key/gifs/trending"} {
		if asked[i].URL.Path != want {
			t.Fatalf("asked %s, want %s", asked[i].URL.Path, want)
		}
	}
	first := asked[0]
	if first.URL.Query().Get("q") != "kite & sea" || first.URL.Query().Has("customer_id") {
		t.Fatalf("asked %s", first.URL)
	}
	for _, header := range []string{"Authorization", "Cookie", "Referer", "X-Forwarded-For"} {
		if first.Header.Get(header) != "" {
			t.Fatalf("KLIPY hears %s: %s", header, first.Header.Get(header))
		}
	}
	for _, word := range []string{"secret-key", "kite"} {
		if strings.Contains(log.String(), word) {
			t.Fatalf("the log has %q: %s", word, log.String())
		}
	}
}

func TestGIFsFailPlainly(t *testing.T) {
	status := http.StatusForbidden
	klipy := site(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(status)
		fmt.Fprint(w, `<html>`)
	})
	proxy := gifProxy(t, klipy)
	response, body := searchGIFs(t, proxy, `{"query":"kite"}`)
	wantFailure(t, response, body, siteError)
	status = http.StatusOK
	response, body = searchGIFs(t, proxy, `{"query":"kite"}`)
	wantFailure(t, response, body, siteError)
	for _, bad := range []string{`{"query":7}`, `{"query":"kite","after":"next"}`, `{"query":"kite","after":"0"}`, fmt.Sprintf(`{"query":%q}`, strings.Repeat("k", 201))} {
		response, body = searchGIFs(t, proxy, bad)
		wantFailure(t, response, body, badRequest)
	}
	if NewGIFs(klipy.URL, " \n") != nil {
		t.Fatal("an empty key is no key")
	}
}
