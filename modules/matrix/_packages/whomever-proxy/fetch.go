package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"syscall"
	"time"
)

const (
	maxRedirects = 5
	userAgent    = "Mozilla/5.0 (compatible; Whomever/1.0; link preview)"
)

var errRedirects = errors.New("too many redirects")

// Fetcher asks web servers for pages and pictures. It says nothing about who
// asks: no cookies, no referrer, no token.
type Fetcher struct {
	client *http.Client
}

// NewFetcher makes a Fetcher that connects only where allow says yes. The
// check runs on the resolved address of every connection, right before it
// opens, so a redirect or a name that changes its address cannot pass it.
func NewFetcher(allow func(netip.AddrPort) bool) *Fetcher {
	dialer := &net.Dialer{
		Timeout: 5 * time.Second,
		Control: func(_, address string, _ syscall.RawConn) error {
			to, err := netip.ParseAddrPort(address)
			if err != nil || !allow(to) {
				return errRefused
			}
			return nil
		},
	}
	return &Fetcher{client: &http.Client{
		Transport: &http.Transport{
			Proxy:                  nil,
			DialContext:            dialer.DialContext,
			ForceAttemptHTTP2:      true,
			DisableKeepAlives:      true,
			TLSHandshakeTimeout:    5 * time.Second,
			MaxResponseHeaderBytes: 256 << 10,
		},
		CheckRedirect: func(next *http.Request, via []*http.Request) error {
			if len(via) > maxRedirects {
				return errRedirects
			}
			next.Header.Del("Referer")
			_, err := webAddress(next.URL.String(), nil)
			return err
		},
	}}
}

// Get answers with a successful response, or with the failure to report. The
// caller closes the body; ctx limits the whole exchange, the body too.
func (f *Fetcher) Get(ctx context.Context, address *url.URL, accept string) (*http.Response, *Failure) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address.String(), nil)
	if err != nil {
		return nil, badAddress
	}
	request.Header.Set("User-Agent", userAgent)
	request.Header.Set("Accept", accept)
	request.Header.Set("Accept-Language", "en")
	response, err := f.client.Do(request)
	if err != nil {
		return nil, whyUnreachable(err)
	}
	if response.StatusCode < 200 || response.StatusCode > 299 {
		response.Body.Close()
		return nil, siteError
	}
	return response, nil
}

func whyUnreachable(err error) *Failure {
	switch {
	case errors.Is(err, errRefused):
		return addressRefused
	case errors.Is(err, errAddress):
		return badAddress
	case errors.Is(err, context.DeadlineExceeded), errors.Is(err, os.ErrDeadlineExceeded):
		return tooSlow
	}
	var timeout net.Error
	if errors.As(err, &timeout) && timeout.Timeout() {
		return tooSlow
	}
	return unreachable
}
