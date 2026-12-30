// Package letsencrypt helps the programs with a tailnet name of their own
// (tsnet) to their certificate, and says when they do not get one.
//
// Tailscale's library asks Let's Encrypt through http.DefaultClient. It renews
// in the background when somebody connects, and drops the error of such a
// renewal. So this looks at the answers themselves.
package letsencrypt

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
)

const (
	// How often one address may answer "not found" before that is believed.
	patience = 8
	// A certificate takes about a minute; the library may wait between tries.
	limit = 10 * time.Minute
	// Every visit starts a renewal that is due, so a refusal comes at every
	// visit. The same words are said once in this time.
	quiet = time.Hour
)

// Install puts the help under http.DefaultClient. Call it before the first
// connection. Other hosts than Let's Encrypt's are left alone.
func Install(say func(format string, args ...any)) {
	next := http.DefaultClient.Transport
	if next == nil {
		next = http.DefaultTransport
	}
	http.DefaultClient.Transport = newClerk(next, say)
}

type clerk struct {
	next  http.RoundTripper
	say   func(string, ...any)
	limit time.Duration

	mu    sync.Mutex
	tries map[string]int
	said  map[string]time.Time
	order *time.Timer // runs from an order until its certificate
}

func newClerk(next http.RoundTripper, say func(string, ...any)) *clerk {
	return &clerk{next: next, say: say, limit: limit, tries: map[string]int{}, said: map[string]time.Time{}}
}

func (c *clerk) RoundTrip(r *http.Request) (*http.Response, error) {
	response, err := c.next.RoundTrip(r)
	if !strings.HasSuffix(r.URL.Host, ".letsencrypt.org") {
		return response, err
	}
	if err != nil {
		c.sayOnce("certificate: Let's Encrypt cannot be reached: " + err.Error())
		return response, err
	}
	// The question when to renew (a GET) has an answer of its own in the library.
	if r.Method != http.MethodPost {
		return response, nil
	}
	path := r.URL.Path
	switch {
	case response.StatusCode == http.StatusNotFound && strings.HasPrefix(path, "/acme/") && c.again(path):
		// Some servers of Let's Encrypt do not know an order or a certificate in
		// the first seconds after it was made. The library takes "not found" as
		// the end, and each new try makes one more certificate, of which a name
		// gets five a week. It does ask again after a 503, so it hears that:
		// https://github.com/cert-manager/cert-manager/issues/8939
		c.say("certificate: Let's Encrypt does not know yet what it just made: asking again")
		response.StatusCode, response.Status = http.StatusServiceUnavailable, "503 Service Unavailable"
	case response.StatusCode >= 400:
		c.refused(response)
	case path == "/acme/new-order":
		c.ordered()
	case strings.HasPrefix(path, "/acme/cert/"):
		c.arrived()
	}
	return response, nil
}

func (c *clerk) again(path string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.tries[path]++
	return c.tries[path] <= patience
}

// refused says what Let's Encrypt answered, and leaves the answer readable.
func (c *clerk) refused(response *http.Response) {
	body, _ := io.ReadAll(io.LimitReader(response.Body, 1<<16))
	response.Body.Close()
	response.Body = io.NopCloser(bytes.NewReader(body))
	var problem struct{ Type, Detail string }
	json.Unmarshal(body, &problem)
	switch kind := problem.Type[strings.LastIndex(problem.Type, ":")+1:]; kind {
	case "badNonce", "accountDoesNotExist":
		// Part of every first talk: the library goes on by itself.
	default:
		c.sayOnce(strings.TrimSpace("certificate: the renewal failed: Let's Encrypt answered " + response.Status + " " + kind + ": " + problem.Detail))
	}
}

func (c *clerk) ordered() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.order != nil {
		return
	}
	c.order = time.AfterFunc(c.limit, func() {
		c.mu.Lock()
		c.order = nil
		c.mu.Unlock()
		c.sayOnce("certificate: the renewal failed: ordered, but none came in " + c.limit.String())
	})
}

func (c *clerk) arrived() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.order != nil {
		c.order.Stop()
		c.order = nil
	}
	c.say("certificate: a new one is here")
}

func (c *clerk) sayOnce(words string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if last, told := c.said[words]; told && time.Since(last) < quiet {
		return
	}
	c.said[words] = time.Now()
	c.say("%s", words)
}
