package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

// Gate is the only way to Vaultwarden. It lets no answer to a change out
// before `safe` says that the change is on another machine and that the voters
// still know this one as the holder. `until` is the end of the time in which
// this machine may believe that by itself; reading needs only that.
type Gate struct {
	proxy  *httputil.ReverseProxy
	until  atomic.Int64
	closed atomic.Bool
	busy   atomic.Int64
	safe   func(context.Context) error
	host   string
}

func NewGate(port int, host string, safe func(context.Context) error) *Gate {
	backend := &url.URL{Scheme: "http", Host: fmt.Sprintf("127.0.0.1:%d", port)}
	g := &Gate{safe: safe, host: host}
	g.proxy = &httputil.ReverseProxy{
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(backend)
			client, _, err := net.SplitHostPort(r.In.RemoteAddr)
			if err != nil {
				client = r.In.RemoteAddr
			}
			// Nobody but the gate says who asks.
			r.Out.Header.Set("X-Real-IP", client)
			r.Out.Header.Set("X-Forwarded-Proto", "https")
			r.Out.Header.Set("X-Forwarded-Host", r.In.Host)
		},
		// Request paths can hold secrets: nothing of them goes to the journal.
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, _ error) {
			http.Error(w, "the vault does not answer", http.StatusBadGateway)
		},
	}
	return g
}

func (g *Gate) open() bool { return !g.closed.Load() && int64(boot()) < g.until.Load() }

func (g *Gate) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	g.busy.Add(1)
	defer g.busy.Add(-1)
	if !g.open() {
		w.Header().Set("Connection", "close")
		w.Header().Set("Retry-After", "10")
		http.Error(w, "the vault is on its way to another machine", http.StatusServiceUnavailable)
		return
	}
	live := r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/notifications/") && r.Header.Get("Upgrade") != ""
	if !live {
		// Nothing else may leave the way that the gate watches.
		r.Header.Del("Upgrade")
	}
	switch {
	case live:
		// Live messages. They tell a client to come and look, no more.
		g.busy.Add(-1)
		defer g.busy.Add(1)
		g.proxy.ServeHTTP(w, r)
	case r.Method == http.MethodGet || r.Method == http.MethodHead || r.Method == http.MethodOptions:
		g.proxy.ServeHTTP(&reading{w, g, false}, r)
	default:
		held := &held{header: http.Header{}, status: http.StatusOK}
		g.proxy.ServeHTTP(held, r)
		if err := g.safe(r.Context()); err != nil {
			say("an answer was held back: %v", err)
			panic(http.ErrAbortHandler)
		}
		header := w.Header()
		for name, values := range held.header {
			header[name] = values
		}
		header.Set("X-Vault-Host", g.host)
		header.Set("Content-Length", strconv.Itoa(held.body.Len()))
		w.WriteHeader(held.status)
		_, _ = w.Write(held.body.Bytes())
	}
}

// Close lets nobody in any more and waits for those inside.
func (g *Gate) Close(wait time.Duration) {
	g.closed.Store(true)
	for end := boot() + wait; g.busy.Load() > 0 && boot() < end; {
		time.Sleep(20 * time.Millisecond)
	}
}

// reading stops in the middle of an answer when the time is over.
type reading struct {
	http.ResponseWriter
	gate  *Gate
	wrote bool
}

func (r *reading) WriteHeader(status int) {
	if !r.wrote {
		if !r.gate.open() {
			panic(http.ErrAbortHandler)
		}
		r.wrote = true
		r.Header().Set("X-Vault-Host", r.gate.host)
	}
	r.ResponseWriter.WriteHeader(status)
}

func (r *reading) Write(data []byte) (int, error) {
	if !r.gate.open() {
		return 0, errors.New("the time is over")
	}
	return r.ResponseWriter.Write(data)
}

func (r *reading) Unwrap() http.ResponseWriter { return r.ResponseWriter }

type held struct {
	header http.Header
	status int
	body   bytes.Buffer
}

func (h *held) Header() http.Header         { return h.header }
func (h *held) WriteHeader(status int)      { h.status = status }
func (h *held) Write(d []byte) (int, error) { return h.body.Write(d) }
