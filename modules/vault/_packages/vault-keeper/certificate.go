package main

import (
	"net/http"
	"strings"
	"sync"
)

// patient helps Tailscale's library to its certificate. Some servers of Let's
// Encrypt do not know an order or a certificate in the first seconds after it
// was made, and answer 404. The library takes that as the end, and each new try makes one
// more certificate, of which a name gets five a week. It does ask again after a
// 503, so it hears that: https://github.com/cert-manager/cert-manager/issues/8939
type patient struct {
	next  http.RoundTripper
	tries sync.Map
}

const patience = 8

func (p *patient) RoundTrip(r *http.Request) (*http.Response, error) {
	response, err := p.next.RoundTrip(r)
	if err != nil || response.StatusCode != http.StatusNotFound ||
		!strings.HasSuffix(r.URL.Host, ".letsencrypt.org") || !strings.HasPrefix(r.URL.Path, "/acme/") {
		return response, err
	}
	count, _ := p.tries.LoadOrStore(r.URL.Path, new(int))
	tried := count.(*int)
	if *tried++; *tried > patience {
		return response, nil
	}
	say("Let's Encrypt does not know yet what it just made: asking again")
	response.StatusCode, response.Status = http.StatusServiceUnavailable, "503 Service Unavailable"
	return response, nil
}
