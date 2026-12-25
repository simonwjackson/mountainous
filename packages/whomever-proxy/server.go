package main

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"mime"
	"net/http"
	"slices"
	"strconv"
	"time"
)

// Failure is an answer that is not a result. Code is for the app, Message for
// a person who reads a log.
type Failure struct {
	Status  int    `json:"-"`
	Code    string `json:"error"`
	Message string `json:"message"`
}

var (
	badRequest     = &Failure{http.StatusBadRequest, "bad_request", `The body must be JSON: {"url": "https://..."}, or {"query": "...", "after": null} for GIFs.`}
	badAddress     = &Failure{http.StatusBadRequest, "bad_address", "This is not a web address."}
	notSignedIn    = &Failure{http.StatusUnauthorized, "not_signed_in", "A valid Matrix access token is needed."}
	notAllowed     = &Failure{http.StatusForbidden, "not_allowed", "This account may not use the proxy."}
	addressRefused = &Failure{http.StatusForbidden, "address_refused", "The address is not on the public internet."}
	notFound       = &Failure{http.StatusNotFound, "not_found", "There is nothing here."}
	tooLarge       = &Failure{http.StatusRequestEntityTooLarge, "too_large", "The picture is too large."}
	notAPicture    = &Failure{http.StatusUnsupportedMediaType, "not_a_picture", "This is not a JPEG, PNG, GIF or WebP picture."}
	nothingToShow  = &Failure{http.StatusUnprocessableEntity, "nothing_to_show", "The address has no title, description or picture."}
	siteError      = &Failure{http.StatusBadGateway, "site_error", "The site answered with an error."}
	unreachable    = &Failure{http.StatusBadGateway, "unreachable", "The site cannot be reached."}
	busy           = &Failure{http.StatusServiceUnavailable, "busy", "Too many requests at once."}
	signInUnknown  = &Failure{http.StatusServiceUnavailable, "sign_in_unknown", "The homeserver does not answer."}
	noGIFs         = &Failure{http.StatusServiceUnavailable, "gifs_unavailable", "No GIF provider is set up."}
	tooSlow        = &Failure{http.StatusGatewayTimeout, "too_slow", "The site took too long."}
)

var pictureTypes = []string{"image/jpeg", "image/png", "image/gif", "image/webp"}

// Limits bound what one request may cost.
type Limits struct {
	PageTime, PictureTime   time.Duration
	PageBytes, PictureBytes int64
	AtOnce                  int
}

var defaultLimits = Limits{
	PageTime:     10 * time.Second,
	PictureTime:  20 * time.Second,
	PageBytes:    2 << 20,
	PictureBytes: 8 << 20,
	AtOnce:       8,
}

type server struct {
	fetcher *Fetcher
	limits  Limits
	slots   chan struct{}
	gifs    *GIFs
}

// NewServer is the proxy's whole HTTP interface. Every path needs the sign-in.
// Without gifs nobody can search for them. Only rest does without it: there
// Synapse looks at the token.
func NewServer(fetcher *Fetcher, signIn *SignIn, gifs *GIFs, rest http.Handler, limits Limits) http.Handler {
	s := &server{fetcher: fetcher, limits: limits, slots: make(chan struct{}, limits.AtOnce), gifs: gifs}
	routes := http.NewServeMux()
	routes.Handle("POST /_whomever/v1/preview", s.limited(limits.PageTime, s.preview))
	routes.Handle("POST /_whomever/v1/picture", s.limited(limits.PictureTime, s.picture))
	routes.Handle("POST /_whomever/v1/gifs", s.limited(limits.PageTime, s.searchGIFs))
	routes.Handle("/", answer(func(http.ResponseWriter, *http.Request) *Failure { return notFound }))
	all := http.NewServeMux()
	all.Handle("GET "+restPath, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if from, ok := askedFrom(r.Header.Get("Range")); ok {
			r = r.WithContext(context.WithValue(r.Context(), restKey{}, from))
		}
		_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(restTime))
		rest.ServeHTTP(w, r)
	}))
	all.Handle("/", answer(func(w http.ResponseWriter, r *http.Request) *Failure {
		if failure := signIn.Check(r); failure != nil {
			return failure
		}
		routes.ServeHTTP(w, r)
		return nil
	}))
	return all
}

// answer turns a Failure into the response. The log says what happened, never
// which address was asked for.
func answer(handle func(http.ResponseWriter, *http.Request) *Failure) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if failure := handle(w, r); failure != nil {
			slog.Info("refused", "code", failure.Code)
			writeJSON(w, failure.Status, failure)
		}
	})
}

// limited gives a request a time limit and one of the slots.
func (s *server) limited(limit time.Duration, handle func(http.ResponseWriter, *http.Request) *Failure) http.Handler {
	return answer(func(w http.ResponseWriter, r *http.Request) *Failure {
		ctx, cancel := context.WithTimeout(r.Context(), limit)
		defer cancel()
		select {
		case s.slots <- struct{}{}:
			defer func() { <-s.slots }()
		case <-ctx.Done():
			return busy
		}
		started := time.Now()
		failure := handle(w, r.WithContext(ctx))
		if failure == nil {
			slog.Info("answered", "path", r.Pattern, "ms", time.Since(started).Milliseconds())
		}
		return failure
	})
}

func (s *server) preview(w http.ResponseWriter, r *http.Request) *Failure {
	response, failure := s.fetch(r, "text/html,application/xhtml+xml;q=0.9,image/*;q=0.5")
	if failure != nil {
		return failure
	}
	defer response.Body.Close()
	from := response.Request.URL
	contentType := response.Header.Get("Content-Type")
	kind, _, _ := mime.ParseMediaType(contentType)
	var preview Preview
	switch {
	case kind == "" || kind == "text/html" || kind == "application/xhtml+xml":
		preview = readPage(io.LimitReader(response.Body, s.limits.PageBytes), contentType, from)
	case slices.Contains(pictureTypes, kind):
		preview = Preview{URL: from.String(), SiteName: siteOf(from), Picture: &Picture{URL: from.String()}}
	}
	if preview.Title == "" && preview.Description == "" && preview.Picture == nil {
		if r.Context().Err() != nil {
			return tooSlow
		}
		return nothingToShow
	}
	writeJSON(w, http.StatusOK, preview)
	return nil
}

func (s *server) picture(w http.ResponseWriter, r *http.Request) *Failure {
	response, failure := s.fetch(r, "image/webp,image/png,image/jpeg,image/gif")
	if failure != nil {
		return failure
	}
	defer response.Body.Close()
	if response.ContentLength > s.limits.PictureBytes {
		return tooLarge
	}
	picture, err := io.ReadAll(io.LimitReader(response.Body, s.limits.PictureBytes+1))
	if err != nil {
		return whyUnreachable(err)
	}
	if int64(len(picture)) > s.limits.PictureBytes {
		return tooLarge
	}
	// The bytes decide the type, not the site's word for it.
	kind := http.DetectContentType(picture)
	if !slices.Contains(pictureTypes, kind) {
		return notAPicture
	}
	w.Header().Set("Content-Type", kind)
	w.Header().Set("Content-Length", strconv.Itoa(len(picture)))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_, _ = w.Write(picture)
	return nil
}

func (s *server) fetch(r *http.Request, accept string) (*http.Response, *Failure) {
	var body struct {
		URL string `json:"url"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 16<<10)).Decode(&body); err != nil {
		return nil, badRequest
	}
	address, err := webAddress(body.URL, nil)
	if err != nil {
		return nil, badAddress
	}
	return s.fetcher.Get(r.Context(), address, accept)
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
