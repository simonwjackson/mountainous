package main

import (
	"crypto/sha256"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
)

// How long a token that the homeserver accepted stays accepted here.
const signInMemory = 5 * time.Minute

// SignIn lets one Matrix user in. The homeserver says whose token it is.
type SignIn struct {
	homeserver string
	user       string
	client     *http.Client

	mu    sync.Mutex
	known map[[sha256.Size]byte]time.Time
}

func NewSignIn(homeserver, user string) *SignIn {
	return &SignIn{
		homeserver: strings.TrimSuffix(homeserver, "/"),
		user:       user,
		client:     &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{Proxy: nil}},
		known:      map[[sha256.Size]byte]time.Time{},
	}
}

func (s *SignIn) Check(r *http.Request) *Failure {
	token, found := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !found || token == "" {
		return notSignedIn
	}
	key := sha256.Sum256([]byte(token))
	s.mu.Lock()
	until := s.known[key]
	s.mu.Unlock()
	if time.Now().Before(until) {
		return nil
	}
	if failure := s.ask(r, token); failure != nil {
		return failure
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.known) >= 100 {
		clear(s.known)
	}
	s.known[key] = time.Now().Add(signInMemory)
	return nil
}

func (s *SignIn) ask(r *http.Request, token string) *Failure {
	request, err := http.NewRequestWithContext(r.Context(), http.MethodGet, s.homeserver+"/_matrix/client/v3/account/whoami", nil)
	if err != nil {
		return signInUnknown
	}
	request.Header.Set("Authorization", "Bearer "+token)
	response, err := s.client.Do(request)
	if err != nil {
		return signInUnknown
	}
	defer response.Body.Close()
	if response.StatusCode == http.StatusUnauthorized || response.StatusCode == http.StatusForbidden {
		return notSignedIn
	}
	var who struct {
		UserID string `json:"user_id"`
	}
	if response.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(response.Body, 64<<10)).Decode(&who) != nil {
		return signInUnknown
	}
	if who.UserID != s.user {
		return notAllowed
	}
	return nil
}
