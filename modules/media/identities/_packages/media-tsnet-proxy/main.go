package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/simonwjackson/mountainous/letsencrypt"
	"tailscale.com/envknob"
	"tailscale.com/tsnet"
	"tailscale.com/types/key"
)

// Enrollment never deletes a device. Saved node state owns the identity.
// Errors deliberately omit server bodies, credentials and authentication URLs.
func enrollmentKey(ctx context.Context, client *http.Client, api, id, secret string, tags []string) (string, error) {
	if id == "" || secret == "" || len(tags) == 0 {
		return "", errors.New("incomplete OAuth enrollment configuration")
	}
	for _, tag := range tags {
		if !strings.HasPrefix(tag, "tag:") || strings.TrimPrefix(tag, "tag:") == "" {
			return "", errors.New("invalid enrollment tag")
		}
	}
	form := url.Values{"client_id": {id}, "client_secret": {secret}, "grant_type": {"client_credentials"}}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, api+"/oauth/token", strings.NewReader(form.Encode()))
	if err != nil {
		return "", errors.New("cannot construct OAuth request")
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	response, err := client.Do(req)
	if err != nil {
		return "", errors.New("OAuth transport failed")
	}
	var token struct {
		AccessToken string `json:"access_token"`
	}
	decodeErr := json.NewDecoder(io.LimitReader(response.Body, 65536)).Decode(&token)
	response.Body.Close()
	if response.StatusCode != http.StatusOK || decodeErr != nil || token.AccessToken == "" {
		return "", errors.New("OAuth authorization failed")
	}
	body, err := json.Marshal(map[string]any{
		"capabilities": map[string]any{"devices": map[string]any{"create": map[string]any{
			"reusable": false, "ephemeral": false, "preauthorized": true, "tags": tags,
		}}},
		"expirySeconds": 3600,
	})
	if err != nil {
		return "", errors.New("cannot construct enrollment request")
	}
	req, err = http.NewRequestWithContext(ctx, http.MethodPost, api+"/tailnet/-/keys", strings.NewReader(string(body)))
	if err != nil {
		return "", errors.New("cannot construct enrollment request")
	}
	req.Header.Set("Authorization", "Bearer "+token.AccessToken)
	req.Header.Set("Content-Type", "application/json")
	response, err = client.Do(req)
	if err != nil {
		return "", errors.New("enrollment transport failed")
	}
	defer response.Body.Close()
	var key struct {
		Key string `json:"key"`
	}
	decodeErr = json.NewDecoder(io.LimitReader(response.Body, 65536)).Decode(&key)
	if response.StatusCode < 200 || response.StatusCode >= 300 || decodeErr != nil || key.Key == "" {
		return "", errors.New("enrollment authorization failed")
	}
	return key.Key, nil
}

func credential(path string) (string, error) {
	value, err := os.ReadFile(path)
	if err != nil {
		return "", errors.New("credential file unavailable")
	}
	return strings.TrimSpace(string(value)), nil
}

type identityAuthConfig struct {
	StateDir, LegacyKey, OAuthIDFile, OAuthSecretFile string
	Tags                                              []string
	ForceLogin                                        bool
}

func savedIdentity(directory string) (bool, error) {
	if directory == "" {
		return false, nil
	}
	path := filepath.Join(directory, "tailscaled.state")
	info, err := os.Lstat(path)
	if os.IsNotExist(err) {
		return false, nil
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > 1<<20 {
		return false, errors.New("saved identity state unavailable")
	}
	data, err := os.ReadFile(path)
	if err != nil || len(data) > 1<<20 {
		return false, errors.New("saved identity state unavailable")
	}
	var state map[string][]byte
	if json.Unmarshal(data, &state) != nil || len(state["_current-profile"]) == 0 {
		return false, errors.New("saved identity profile unavailable")
	}
	profileKey := string(state["_current-profile"])
	if !strings.HasPrefix(profileKey, "profile-") {
		profileKey = "profile-" + profileKey
	}
	// ipn.Prefs names Persist "Config" in its on-disk JSON format.
	var profile struct {
		Config *struct {
			NodeID         string
			PrivateNodeKey key.NodePrivate
		}
	}
	if json.Unmarshal(state[profileKey], &profile) != nil || profile.Config == nil ||
		profile.Config.NodeID == "" || profile.Config.PrivateNodeKey.IsZero() {
		return false, errors.New("saved identity node state unavailable")
	}
	return true, nil
}

func authenticationKey(ctx context.Context, client *http.Client, api string, config identityAuthConfig) (string, error) {
	saved, err := savedIdentity(config.StateDir)
	if err != nil {
		return "", err
	}
	if saved {
		// tsnet falls back to TS_AUTHKEY when Server.AuthKey is empty.
		if os.Getenv("TS_AUTHKEY") != "" {
			return "", errors.New("inherited authentication key forbidden for a saved identity")
		}
		if config.ForceLogin {
			return "", errors.New("forced login forbidden for a saved identity")
		}
		// An auth key can change the owner of an expired node and create a duplicate.
		// Recover expiry on the original registration instead of enrolling again.
		return "", nil
	}
	if config.OAuthIDFile == "" {
		return config.LegacyKey, nil
	}
	id, err := credential(config.OAuthIDFile)
	if err != nil {
		return "", errors.New("OAuth ID unavailable")
	}
	secret, err := credential(config.OAuthSecretFile)
	if err != nil {
		return "", errors.New("OAuth secret unavailable")
	}
	return enrollmentKey(ctx, client, api, id, secret, config.Tags)
}

func proxyHandler(backend *url.URL) http.Handler {
	proxy := httputil.NewSingleHostReverseProxy(backend)
	director := proxy.Director
	proxy.Director = func(req *http.Request) {
		incomingHost := req.Host
		director(req)
		req.Host = backend.Host
		clientIP, _, err := net.SplitHostPort(req.RemoteAddr)
		if err != nil {
			clientIP = req.RemoteAddr
		}
		// Replace caller-supplied forwarding headers instead of trusting them.
		req.Header.Del("X-Forwarded-For")
		req.Header.Set("X-Forwarded-Proto", "https")
		req.Header.Set("X-Forwarded-Host", incomingHost)
		req.Header.Set("X-Real-IP", clientIP)
	}
	proxy.ErrorHandler = func(w http.ResponseWriter, _ *http.Request, _ error) {
		http.Error(w, "backend unavailable", http.StatusBadGateway)
	}
	// Request paths can contain secrets. Do not log requests or backend URLs.
	return proxy
}

func main() {
	hostname := flag.String("hostname", "tsnet-proxy", "Service name")
	backend := flag.String("backend", "http://localhost:8080", "Backend URL")
	authKey := flag.String("authkey", "", "Legacy auth key; prefer credential files")
	port := flag.String("port", "443", "Listening port")
	state := flag.String("state", "", "Explicit protected tsnet state directory")
	oauthID := flag.String("oauth-id-file", "", "OAuth client ID file")
	oauthSecret := flag.String("oauth-secret-file", "", "OAuth secret file")
	tags := flag.String("tags", "tag:mountainous", "Comma-separated enrollment tags")
	mcpTools := flag.String("mcp-tools", "", "Enable restricted stateless MCP endpoint with these comma-separated tool names")
	mcpAllowedNodeIDs := flag.String("mcp-allowed-node-ids", "", "Restrict filtered MCP to these stable Tailscale node IDs")
	mcpResources := flag.String("mcp-resources", "", "Exact comma-separated resource URIs for a filtered MCP endpoint")
	scryerUsername := flag.String("scryer-username", "admin", "Scryer account username")
	scryerPassword := flag.String("scryer-password-file", "", "Serve account-scoped Scryer MCP using this credential file and the backend GraphQL URL")
	webSearchKey := flag.String("websearch-key-file", "", "Serve web search MCP using this gateway credential and the backend front-door search URL")
	flag.Parse()
	if (*mcpResources != "" || *mcpAllowedNodeIDs != "") && *mcpTools == "" {
		log.Fatal("MCP resources require filtered tools")
	}
	backendURL, err := url.Parse(*backend)
	if err != nil || backendURL.Host == "" || backendURL.User != nil ||
		(backendURL.Scheme != "http" && backendURL.Scheme != "https") {
		log.Fatal("invalid backend configuration")
	}
	if (*oauthID == "") != (*oauthSecret == "") || (*oauthID != "" && *state == "") {
		log.Fatal("OAuth requires both credential files and explicit state")
	}
	if *authKey == "" {
		*authKey = os.Getenv("TS_AUTHKEY")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	*authKey, err = authenticationKey(ctx, &http.Client{Timeout: 30 * time.Second},
		"https://api.tailscale.com/api/v2", identityAuthConfig{
			StateDir: *state, LegacyKey: *authKey, OAuthIDFile: *oauthID,
			OAuthSecretFile: *oauthSecret, Tags: strings.Split(*tags, ","),
			ForceLogin: envknob.Bool("TSNET_FORCE_LOGIN"),
		})
	if err != nil {
		log.Fatal(err)
	}
	letsencrypt.Install(log.Printf)
	srv := &tsnet.Server{
		Hostname: *hostname, Dir: *state, AuthKey: *authKey,
		// Of all that the library says, only why a visitor got no certificate.
		Logf: func(format string, args ...any) {
			if strings.HasPrefix(format, "cert(") && strings.Contains(format, "getCertPEM:") {
				log.Printf(format, args...)
			}
		},
		UserLogf: func(string, ...any) {},
	}
	defer srv.Close()
	upContext, cancel := context.WithTimeout(ctx, 90*time.Second)
	status, err := srv.Up(upContext)
	cancel()
	if err != nil || status == nil || status.Self == nil {
		log.Fatal("tailnet connection failed; identity state retained")
	}
	if strings.Split(strings.TrimSuffix(status.Self.DNSName, "."), ".")[0] != *hostname {
		log.Fatal("service name mismatch; refusing to serve or delete another identity")
	}
	var listener net.Listener
	if *port == "443" {
		listener, err = srv.ListenTLS("tcp", ":443")
	} else {
		listener, err = srv.Listen("tcp", ":"+*port)
	}
	if err != nil {
		log.Fatal("service listener failed; identity state retained")
	}
	var handler http.Handler = proxyHandler(backendURL)
	if *mcpTools != "" || *scryerPassword != "" || *webSearchKey != "" {
		modes := 0
		for _, mode := range []string{*mcpTools, *scryerPassword, *webSearchKey} {
			if mode != "" {
				modes++
			}
		}
		if modes != 1 {
			log.Fatal("conflicting MCP modes")
		}
		if *mcpTools != "" && (backendURL.Scheme != "http" || backendURL.Hostname() != "127.0.0.1") {
			log.Fatal("MCP upstream must use IPv4 loopback HTTP")
		}
		local, err := srv.LocalClient()
		if err != nil {
			log.Fatal("tailnet identity client unavailable")
		}
		verifyPeer := func(r *http.Request) bool {
			peer, err := local.WhoIs(r.Context(), r.RemoteAddr)
			return err == nil && peer != nil && peer.Node != nil && mcpNodeAllowed(string(peer.Node.StableID), *mcpAllowedNodeIDs)
		}
		if *webSearchKey != "" {
			if backendURL.Scheme != "http" || backendURL.Host != "127.0.0.1:8430" || backendURL.Path != "/v1/search" || backendURL.RawQuery != "" || backendURL.Fragment != "" {
				log.Fatal("web search requires the fixed loopback front-door search URL")
			}
			key, err := credential(*webSearchKey)
			if err != nil || key == "" {
				log.Fatal("web search credential unavailable")
			}
			handler = webSearchHandler(newWebSearchClient(backendURL.String(), key), verifyPeer)
		} else if *scryerPassword != "" {
			if backendURL.Scheme != "https" || backendURL.RawQuery != "" || backendURL.Fragment != "" {
				log.Fatal("Scryer requires a fixed HTTPS URL")
			}
			password, err := os.ReadFile(*scryerPassword)
			if err != nil || len(password) == 0 {
				log.Fatal("Scryer credential unavailable")
			}
			handler = scryerHandler(newScryerClient(backendURL.String(), *scryerUsername, strings.TrimSuffix(string(password), "\n")), verifyPeer)
		} else {
			handler = mcpResourceHandler(backendURL, strings.Split(*mcpTools, ","), strings.FieldsFunc(*mcpResources, func(r rune) bool { return r == ',' }), verifyPeer)
		}
	}
	server := &http.Server{Handler: handler, ReadHeaderTimeout: 15 * time.Second}
	if *scryerPassword != "" || *webSearchKey != "" {
		server.ReadTimeout = 30 * time.Second
		server.WriteTimeout = 75 * time.Second
		server.IdleTimeout = 60 * time.Second
	}
	go func() {
		<-ctx.Done()
		shutdownContext, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		server.Shutdown(shutdownContext)
	}()
	log.Print("service identity verified; proxy ready")
	if err := server.Serve(listener); err != nil && err != http.ErrServerClosed {
		log.Fatal("proxy server failed")
	}
}
