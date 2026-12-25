package main

import (
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// restPath is where Synapse has the files of messages.
const restPath = "/_matrix/client/v1/media/download/"

// A long file over a bad line may take this long.
const restTime = 2 * time.Hour

// NewRest sends the rest of a file to a client that has its beginning. Synapse
// knows only whole files: it ignores Range and starts over. It is on this
// machine, so this reads the file from it, skips what the client has, and
// answers 206. The file of an mxc:// address never changes, so nothing has to be
// compared.
//
// Synapse decides who may have the file: it gets the request as it came, with
// the client's token. What this cannot serve in part stays Synapse's answer.
func NewRest(homeserver string) (http.Handler, error) {
	at, err := url.Parse(homeserver)
	if err != nil || at.Host == "" {
		return nil, errors.New("not an address of a homeserver: " + homeserver)
	}
	return &httputil.ReverseProxy{
		Transport: &http.Transport{Proxy: nil, DisableCompression: true, MaxIdleConnsPerHost: 4},
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(at)
			r.Out.Host = r.In.Host
			r.Out.Header.Del("Range")
			r.Out.Header.Del("If-Range")
			// Synapse packs a file for who allows it, and a part of a packed file
			// is no part of the file. The app allows it with each request.
			if _, ok := restFrom(r.In); ok {
				r.Out.Header.Set("Accept-Encoding", "identity")
			}
			// The router's word for who asks.
			for _, name := range []string{"X-Forwarded-For", "X-Forwarded-Host", "X-Forwarded-Proto"} {
				if values := r.In.Header.Values(name); len(values) > 0 {
					r.Out.Header[name] = values
				}
			}
		},
		ModifyResponse: func(response *http.Response) error {
			from, ok := restFrom(response.Request)
			whole := response.ContentLength
			if !ok || response.Request.Method != http.MethodGet || response.StatusCode != http.StatusOK || whole < 0 || response.Header.Get("Content-Encoding") != "" {
				return nil
			}
			if from >= whole {
				response.Body.Close()
				response.StatusCode, response.Body, response.ContentLength = http.StatusRequestedRangeNotSatisfiable, http.NoBody, 0
				response.Header.Set("Content-Length", "0")
				response.Header.Set("Content-Range", fmt.Sprintf("bytes */%d", whole))
				return nil
			}
			if _, err := io.CopyN(io.Discard, response.Body, from); err != nil {
				return err
			}
			response.StatusCode, response.ContentLength = http.StatusPartialContent, whole-from
			response.Header.Set("Content-Length", strconv.FormatInt(whole-from, 10))
			response.Header.Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", from, whole-1, whole))
			return nil
		},
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, _ error) {
			slog.Info("refused", "code", "no_rest")
			w.WriteHeader(http.StatusBadGateway)
		},
	}, nil
}

type restKey struct{}

// restFrom is the byte that the client's request asks to go on from.
func restFrom(r *http.Request) (int64, bool) {
	from, ok := r.Context().Value(restKey{}).(int64)
	return from, ok
}

// askedFrom reads "bytes=100-", the only form that a download goes on with.
func askedFrom(value string) (int64, bool) {
	number, found := strings.CutPrefix(value, "bytes=")
	number, open := strings.CutSuffix(number, "-")
	if !found || !open {
		return 0, false
	}
	from, err := strconv.ParseInt(number, 10, 64)
	return from, err == nil && from > 0
}
