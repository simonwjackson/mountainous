package main

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const simon = "@simon:matrix.example"

// site serves a handler on this machine and says where.
func site(t *testing.T, handle http.HandlerFunc) *httptest.Server {
	t.Helper()
	s := httptest.NewServer(handle)
	t.Cleanup(s.Close)
	return s
}

func page(head string) http.HandlerFunc {
	return func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprintf(w, "<!doctype html><html><head>%s</head><body><p>words</p></body></html>", head)
	}
}

// homeserver knows two tokens and counts the questions.
func homeserver(t *testing.T, asked *atomic.Int32) *httptest.Server {
	return site(t, func(w http.ResponseWriter, r *http.Request) {
		asked.Add(1)
		user := map[string]string{"Bearer simons-token": simon, "Bearer adas-token": "@ada:matrix.example"}[r.Header.Get("Authorization")]
		if r.URL.Path != "/_matrix/client/v3/account/whoami" || user == "" {
			w.WriteHeader(http.StatusUnauthorized)
			fmt.Fprint(w, `{"errcode":"M_UNKNOWN_TOKEN"}`)
			return
		}
		fmt.Fprintf(w, `{"user_id":%q}`, user)
	})
}

var testLimits = Limits{PageTime: 700 * time.Millisecond, PictureTime: 700 * time.Millisecond, PageBytes: 256 << 10, PictureBytes: 64 << 10, AtOnce: 2}

// proxyFor runs the proxy; it may contact only the given sites.
func proxyFor(t *testing.T, sites ...*httptest.Server) *httptest.Server {
	t.Helper()
	return proxyWith(t, func(to netip.AddrPort) bool {
		for _, s := range sites {
			if s.Listener.Addr().String() == to.String() {
				return true
			}
		}
		return false
	})
}

func proxyWith(t *testing.T, allow func(netip.AddrPort) bool) *httptest.Server {
	t.Helper()
	signIn := NewSignIn(homeserver(t, new(atomic.Int32)).URL, simon)
	s := httptest.NewServer(NewServer(NewFetcher(allow), signIn, nil, http.NotFoundHandler(), testLimits))
	t.Cleanup(s.Close)
	return s
}

// ask sends one signed-in request and reads the whole answer.
func ask(t *testing.T, proxy *httptest.Server, path, address string) (*http.Response, []byte) {
	t.Helper()
	body, _ := json.Marshal(map[string]string{"url": address})
	return send(t, proxy, http.MethodPost, path, "Bearer simons-token", string(body))
}

func send(t *testing.T, proxy *httptest.Server, method, path, authorization, body string) (*http.Response, []byte) {
	t.Helper()
	request, _ := http.NewRequest(method, proxy.URL+path, strings.NewReader(body))
	if authorization != "" {
		request.Header.Set("Authorization", authorization)
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	answer, err := io.ReadAll(response.Body)
	if err != nil {
		t.Fatal(err)
	}
	return response, answer
}

func previewOf(t *testing.T, proxy *httptest.Server, address string) Preview {
	t.Helper()
	response, body := ask(t, proxy, "/_whomever/v1/preview", address)
	if response.StatusCode != http.StatusOK {
		t.Fatalf("%s: %d %s", address, response.StatusCode, body)
	}
	var preview Preview
	if err := json.Unmarshal(body, &preview); err != nil {
		t.Fatal(err)
	}
	return preview
}

func wantFailure(t *testing.T, response *http.Response, body []byte, want *Failure) {
	t.Helper()
	var got Failure
	_ = json.Unmarshal(body, &got)
	if response.StatusCode != want.Status || got.Code != want.Code {
		t.Fatalf("got %d %s, want %d %s", response.StatusCode, body, want.Status, want.Code)
	}
}

func TestPreviewReadsWhatThePageSaysAboutItself(t *testing.T) {
	news := site(t, page(`<title>Tab title</title>
		<meta property="og:title" content="Rain &amp; wind">
		<meta property="og:description" content="Two
		lines.">
		<meta property="og:site_name" content="The News">
		<meta property="og:image" content="/pictures/rain.png">
		<meta property="og:image:width" content="1200"><meta property="og:image:height" content="630">`))
	got := previewOf(t, proxyFor(t, news), news.URL+"/story#comments")
	want := Preview{
		URL: news.URL + "/story", Title: "Rain & wind", Description: "Two lines.", SiteName: "The News",
		Picture: &Picture{URL: news.URL + "/pictures/rain.png", Width: 1200, Height: 630},
	}
	if got.Picture == nil || *got.Picture != *want.Picture {
		t.Fatalf("picture: got %+v, want %+v", got.Picture, want.Picture)
	}
	got.Picture, want.Picture = nil, nil
	if got != want {
		t.Fatalf("got %+v, want %+v", got, want)
	}
}

func TestPreviewFallsBackToPlainTags(t *testing.T) {
	plain := site(t, page(`<title> Plain
		page </title><meta name="description" content="About it."><meta property="og:image" content="javascript:alert(1)">`))
	got := previewOf(t, proxyFor(t, plain), plain.URL)
	if got.Title != "Plain page" || got.Description != "About it." || got.SiteName != "127.0.0.1" || got.Picture != nil {
		t.Fatalf("got %+v", got)
	}
}

func TestPreviewReadsOldCharactersAndTagsInTheBody(t *testing.T) {
	old := site(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=iso-8859-1")
		_, _ = w.Write([]byte("<body><meta property='og:title' content='Caf\xe9'>"))
	})
	if got := previewOf(t, proxyFor(t, old), old.URL); got.Title != "Café" {
		t.Fatalf("got %q", got.Title)
	}
}

func TestPreviewMakesHostileWordsSafe(t *testing.T) {
	hostile := site(t, page("<title>pay\u202eexe.\u200b\x07now "+strings.Repeat("a", 5000)+"</title>"))
	got := previewOf(t, proxyFor(t, hostile), hostile.URL).Title
	if !strings.HasPrefix(got, "payexe. now aaa") || len([]rune(got)) != maxTitle || !strings.HasSuffix(got, "…") {
		t.Fatalf("got %q", got)
	}
}

func TestPreviewOfAPictureIsThePicture(t *testing.T) {
	pictures := site(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(drawing())
	})
	got := previewOf(t, proxyFor(t, pictures), pictures.URL+"/cat.png")
	if got.Title != "" || got.Picture == nil || got.Picture.URL != pictures.URL+"/cat.png" {
		t.Fatalf("got %+v", got)
	}
}

func TestPreviewWithNothingToShow(t *testing.T) {
	empty := site(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/file":
			w.Header().Set("Content-Type", "application/pdf")
			fmt.Fprint(w, "%PDF-1.7 <title>not a page</title>")
		case "/gone":
			w.WriteHeader(http.StatusNotFound)
			fmt.Fprint(w, "<title>Not found</title>")
		}
	})
	proxy := proxyFor(t, empty)
	for path, want := range map[string]*Failure{"/": nothingToShow, "/file": nothingToShow, "/gone": siteError} {
		response, body := ask(t, proxy, "/_whomever/v1/preview", empty.URL+path)
		wantFailure(t, response, body, want)
	}
}

func TestTheSiteLearnsNothingAboutHim(t *testing.T) {
	var seen []http.Header
	watcher := site(t, func(w http.ResponseWriter, r *http.Request) {
		seen = append(seen, r.Header.Clone())
		http.SetCookie(w, &http.Cookie{Name: "id", Value: "1"})
		if r.URL.Path == "/first" {
			http.Redirect(w, r, "/second?private=1", http.StatusFound)
			return
		}
		page("<title>Hello</title>")(w, r)
	})
	if got := previewOf(t, proxyFor(t, watcher), watcher.URL+"/first"); got.URL != watcher.URL+"/second?private=1" {
		t.Fatalf("the answer names %s", got.URL)
	}
	if len(seen) != 2 {
		t.Fatalf("%d requests", len(seen))
	}
	for _, header := range seen {
		for _, name := range []string{"Authorization", "Cookie", "Referer", "X-Forwarded-For", "Forwarded"} {
			if value := header.Get(name); value != "" {
				t.Errorf("the site saw %s: %s", name, value)
			}
		}
	}
}

func TestRefusesAddressesInsideTheNetwork(t *testing.T) {
	var reached atomic.Int32
	inside := site(t, func(w http.ResponseWriter, r *http.Request) {
		reached.Add(1)
		page("<title>Router password</title>")(w, r)
	})
	port := inside.URL[strings.LastIndex(inside.URL, ":"):]
	proxy := proxyWith(t, publicWeb)
	for _, address := range []string{
		inside.URL, "http://localhost" + port, "http://[::ffff:127.0.0.1]" + port, "http://127.0.0.1", "http://[::1]/",
		"http://169.254.169.254/opc/v2/instance/", "http://100.100.100.100/", "http://192.168.1.1/", "https://10.0.0.1/", "http://0.0.0.0/",
	} {
		for _, path := range []string{"/_whomever/v1/preview", "/_whomever/v1/picture"} {
			response, body := ask(t, proxy, path, address)
			wantFailure(t, response, body, addressRefused)
		}
	}
	if n := reached.Load(); n != 0 {
		t.Fatalf("the inside server got %d requests", n)
	}
}

func TestRefusesRedirectsIntoTheNetwork(t *testing.T) {
	var reached atomic.Int32
	inside := site(t, func(http.ResponseWriter, *http.Request) { reached.Add(1) })
	outside := site(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Location", map[string]string{
			"/inside": inside.URL + "/admin", "/file": "file:///etc/passwd", "/user": "http://a:b@" + r.Host + "/",
			"/loop": "/loop",
		}[r.URL.Path])
		w.WriteHeader(http.StatusFound)
	})
	proxy := proxyFor(t, outside) // everything but the inside server's address is refused
	for path, want := range map[string]*Failure{
		"/inside": addressRefused, "/file": badAddress, "/user": badAddress, "/loop": unreachable,
	} {
		response, body := ask(t, proxy, "/_whomever/v1/preview", outside.URL+path)
		wantFailure(t, response, body, want)
	}
	if n := reached.Load(); n != 0 {
		t.Fatalf("the inside server got %d requests", n)
	}
}

func TestStopsReadingAHugePage(t *testing.T) {
	var sent atomic.Int64
	huge := site(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		fmt.Fprint(w, "<head><title>Huge</title>")
		for block := bytes.Repeat([]byte("<!-- -->"), 1<<10); ; {
			n, err := w.Write(block)
			if sent.Add(int64(n)); err != nil {
				return
			}
		}
	})
	if got := previewOf(t, proxyFor(t, huge), huge.URL); got.Title != "Huge" {
		t.Fatalf("got %+v", got)
	}
	// What the sockets hold comes on top of the limit.
	time.Sleep(50 * time.Millisecond)
	if n := sent.Load(); n > 64<<20 {
		t.Fatalf("the site sent %d bytes", n)
	}
}

func TestStopsUnpackingABomb(t *testing.T) {
	var packed bytes.Buffer
	z := gzip.NewWriter(&packed)
	fmt.Fprint(z, "<head><title>Bomb</title>")
	for range 256 {
		_, _ = z.Write(make([]byte, 1<<20))
	}
	fmt.Fprint(z, `<meta property="og:title" content="read to the end">`)
	_ = z.Close()
	bomb := site(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		w.Header().Set("Content-Encoding", "gzip")
		_, _ = w.Write(packed.Bytes())
	})
	if got := previewOf(t, proxyFor(t, bomb), bomb.URL); got.Title != "Bomb" {
		t.Fatalf("got %+v", got)
	}
}

func TestDoesNotWaitForASlowServer(t *testing.T) {
	slow := site(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		if r.URL.Path == "/titled" {
			fmt.Fprint(w, "<head><title>Slow</title>", strings.Repeat(" ", 2<<10))
		}
		for r.URL.Path != "/silent" && r.Context().Err() == nil {
			fmt.Fprint(w, " ")
			w.(http.Flusher).Flush()
			time.Sleep(20 * time.Millisecond)
		}
		<-r.Context().Done()
	})
	proxy := proxyFor(t, slow)
	started := time.Now()
	for path, address := range map[string]string{"/_whomever/v1/preview": "/silent", "/_whomever/v1/picture": "/drip"} {
		response, body := ask(t, proxy, path, slow.URL+address)
		wantFailure(t, response, body, tooSlow)
	}
	response, body := ask(t, proxy, "/_whomever/v1/preview", slow.URL+"/drip")
	wantFailure(t, response, body, tooSlow)
	// What came in time still counts.
	if got := previewOf(t, proxy, slow.URL+"/titled"); got.Title != "Slow" {
		t.Fatalf("got %+v", got)
	}
	if took := time.Since(started); took > 10*testLimits.PageTime {
		t.Fatalf("four slow answers took %s", took)
	}
}

func TestAnswersBusyWhenEverySlotIsTaken(t *testing.T) {
	stuck := site(t, func(_ http.ResponseWriter, r *http.Request) { <-r.Context().Done() })
	proxy := proxyFor(t, stuck)
	codes := make(chan string, 6)
	for range cap(codes) {
		go func() {
			_, body := ask(t, proxy, "/_whomever/v1/preview", stuck.URL)
			var got Failure
			_ = json.Unmarshal(body, &got)
			codes <- got.Code
		}()
	}
	count := map[string]int{}
	for range cap(codes) {
		count[<-codes]++
	}
	if count["too_slow"] < testLimits.AtOnce || count["too_slow"]+count["busy"] != cap(codes) {
		t.Fatalf("got %v", count)
	}
}

func drawing() []byte {
	var out bytes.Buffer
	_ = png.Encode(&out, image.NewGray(image.Rect(0, 0, 8, 8)))
	return out.Bytes()
}

func TestPassesPicturesOn(t *testing.T) {
	big := append(drawing(), make([]byte, testLimits.PictureBytes)...)
	pictures := site(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/wrong-label":
			w.Header().Set("Content-Type", "text/html")
			_, _ = w.Write(drawing())
		case "/page":
			w.Header().Set("Content-Type", "image/png")
			fmt.Fprint(w, "<html><script>alert(1)</script>")
		case "/drawing.svg":
			w.Header().Set("Content-Type", "image/svg+xml")
			fmt.Fprint(w, `<svg xmlns="http://www.w3.org/2000/svg"/>`)
		case "/big":
			w.Header().Set("Content-Length", fmt.Sprint(len(big)))
			_, _ = w.Write(big)
		case "/big-unannounced":
			w.(http.Flusher).Flush()
			_, _ = w.Write(big)
		}
	})
	proxy := proxyFor(t, pictures)
	response, body := ask(t, proxy, "/_whomever/v1/picture", pictures.URL+"/wrong-label")
	if response.StatusCode != http.StatusOK || !bytes.Equal(body, drawing()) {
		t.Fatalf("%d, %d bytes", response.StatusCode, len(body))
	}
	if kind := response.Header.Get("Content-Type"); kind != "image/png" {
		t.Fatalf("the type is %s", kind)
	}
	for path, want := range map[string]*Failure{
		"/page": notAPicture, "/drawing.svg": notAPicture, "/empty": notAPicture, "/big": tooLarge, "/big-unannounced": tooLarge,
	} {
		response, body := ask(t, proxy, "/_whomever/v1/picture", pictures.URL+path)
		wantFailure(t, response, body, want)
	}
}

func TestLetsOnlySimonIn(t *testing.T) {
	var asked, reached atomic.Int32
	news := site(t, func(w http.ResponseWriter, r *http.Request) {
		reached.Add(1)
		page("<title>Hello</title>")(w, r)
	})
	matrix := homeserver(t, &asked)
	fetcher := NewFetcher(func(netip.AddrPort) bool { return true })
	proxy := httptest.NewServer(NewServer(fetcher, NewSignIn(matrix.URL, simon), nil, http.NotFoundHandler(), testLimits))
	t.Cleanup(proxy.Close)
	body := fmt.Sprintf(`{"url":%q}`, news.URL)
	for authorization, want := range map[string]*Failure{
		"": notSignedIn, "Bearer ": notSignedIn, "Basic c2ltb246eA==": notSignedIn, "Bearer made-up": notSignedIn, "Bearer adas-token": notAllowed,
	} {
		for _, path := range []string{"/_whomever/v1/preview", "/_whomever/v1/picture", "/_whomever/v1/gifs", "/elsewhere"} {
			response, answer := send(t, proxy, http.MethodPost, path, authorization, body)
			wantFailure(t, response, answer, want)
		}
	}
	if n := reached.Load(); n != 0 {
		t.Fatalf("a stranger made %d requests", n)
	}
	asked.Store(0)
	for range 3 {
		if got := previewOf(t, proxy, news.URL); got.Title != "Hello" {
			t.Fatalf("got %+v", got)
		}
	}
	if n := asked.Load(); n != 1 {
		t.Fatalf("the homeserver was asked %d times", n)
	}
	matrix.Close()
	response, answer := send(t, proxy, http.MethodPost, "/_whomever/v1/preview", "Bearer another", body)
	wantFailure(t, response, answer, signInUnknown)
}

func TestAnswersOddRequestsPlainly(t *testing.T) {
	proxy := proxyFor(t)
	for body, want := range map[string]*Failure{
		"": badRequest, "url=x": badRequest, `{"url":5}`: badRequest, `{}`: badAddress, `{"url":"file:///etc/passwd"}`: badAddress,
		`{"url":"` + strings.Repeat("a", 32<<10) + `"}`: badRequest,
	} {
		response, answer := send(t, proxy, http.MethodPost, "/_whomever/v1/preview", "Bearer simons-token", body)
		wantFailure(t, response, answer, want)
	}
	for path, want := range map[string]*Failure{"/_whomever/v1/gifs": noGIFs, "/_whomever/v1/other": notFound} {
		response, answer := send(t, proxy, http.MethodPost, path, "Bearer simons-token", `{"query":"hello"}`)
		wantFailure(t, response, answer, want)
	}
	response, answer := send(t, proxy, http.MethodGet, "/_whomever/v1/preview", "Bearer simons-token", "")
	wantFailure(t, response, answer, notFound)
}
