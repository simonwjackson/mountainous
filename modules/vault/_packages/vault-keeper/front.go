package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/tsnet"
)

// FrontConfig says how the world reaches the vault.
//
// Every machine has a Tailscale node of its own, with a key of its own, for
// good. The one that holds the vault has the name; Tailscale has cut the others
// off. Tailscale's control server is so a third judge, outside of the home and
// of Oracle: it can stop a machine that nobody else can talk to.
type FrontConfig struct {
	// The name that people use, such as "vault".
	Name string
	API  string
	// Files with the OAuth client that joins and moves nodes.
	ID, Secret string
	Tags       []string
	// Where the node's own state lies.
	State string
	// Only for the VM test, which has no Tailscale: a plain address.
	Plain string
}

const stopped = "-stopped"

type Device struct {
	NodeID     string `json:"nodeId"`
	Name       string `json:"name"`
	Hostname   string `json:"hostname"`
	Authorized bool   `json:"authorized"`
	Online     bool   `json:"connectedToControl"`
	// When Tailscale last heard of a node that is away.
	LastSeen time.Time `json:"lastSeen"`
}

func (d Device) short() string { name, _, _ := strings.Cut(d.Name, "."); return name }

type Front struct {
	config FrontConfig
	host   string
	order  []string
	client *http.Client
	node   *tsnet.Server
	local  *local.Client
}

func NewFront(c FrontConfig, host string, order []string) *Front {
	return &Front{config: c, host: host, order: order, client: &http.Client{Timeout: 10 * time.Second}}
}

func (f *Front) hostname(host string) string { return f.config.Name + "-" + host }

func (f *Front) call(ctx context.Context, token, method, path string, body, into any) error {
	var reader io.Reader
	if form, ok := body.(url.Values); ok {
		reader = strings.NewReader(form.Encode())
	} else if body != nil {
		reader = bytes.NewReader([]byte(text(body)))
	}
	request, err := http.NewRequestWithContext(ctx, method, f.config.API+path, reader)
	if err != nil {
		return errors.New("cannot ask Tailscale")
	}
	if _, ok := body.(url.Values); ok {
		request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	} else {
		request.Header.Set("Content-Type", "application/json")
		request.Header.Set("Authorization", "Bearer "+token)
	}
	response, err := f.client.Do(request)
	if err != nil {
		return errors.New("Tailscale's API does not answer")
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, 1<<24))
	if err != nil || response.StatusCode/100 != 2 {
		return fmt.Errorf("Tailscale's API: HTTP %d for %s", response.StatusCode, strings.SplitN(path, "/", 3)[1])
	}
	if into != nil {
		return json.Unmarshal(data, into)
	}
	return nil
}

func (f *Front) token(ctx context.Context) (string, error) {
	id, errA := os.ReadFile(f.config.ID)
	secret, errB := os.ReadFile(f.config.Secret)
	if errA != nil || errB != nil {
		return "", errors.New("no Tailscale credential")
	}
	var token struct {
		Value string `json:"access_token"`
	}
	err := f.call(ctx, "", http.MethodPost, "/oauth/token", url.Values{
		"client_id": {strings.TrimSpace(string(id))}, "client_secret": {strings.TrimSpace(string(secret))},
		"grant_type": {"client_credentials"},
	}, &token)
	return token.Value, err
}

// devices are the nodes of this vault: by the host name that the node itself
// reports, which nobody changes, not by the name it goes by.
func (f *Front) devices(ctx context.Context, token string) (map[string]Device, error) {
	var all struct{ Devices []Device }
	if err := f.call(ctx, token, http.MethodGet, "/tailnet/-/devices?fields=all", nil, &all); err != nil {
		return nil, err
	}
	ours := map[string]Device{}
	for _, d := range all.Devices {
		found := false
		for _, host := range f.order {
			if d.Hostname == f.hostname(host) {
				if _, twice := ours[host]; twice {
					return nil, fmt.Errorf("Tailscale has two nodes for %s", d.Hostname)
				}
				ours[host], found = d, true
			}
		}
		if !found && d.short() == f.config.Name {
			return nil, fmt.Errorf("another machine in Tailscale has the name %s", f.config.Name)
		}
	}
	return ours, nil
}

// Remove deletes nodes in Tailscale, so that the name is free. Before the keepers
// take over that is the node of the plain server, which has the name; with
// `own` it is this keeper's. It deletes nothing that is
// still connected: Tailscale notices a machine that went away after up to two
// minutes, so it waits for that.
func (f *Front) Remove(ctx context.Context, own bool) error {
	for told := false; ; told = true {
		token, err := f.token(ctx)
		if err != nil {
			return err
		}
		var all struct{ Devices []Device }
		if err := f.call(ctx, token, http.MethodGet, "/tailnet/-/devices?fields=all", nil, &all); err != nil {
			return err
		}
		var found []Device
		online := ""
		for _, d := range all.Devices {
			keeper := false
			for _, host := range f.order {
				keeper = keeper || d.Hostname == f.hostname(host)
			}
			if own && d.Hostname != f.hostname(f.host) || !own && (keeper || d.short() != f.config.Name) {
				continue
			}
			found = append(found, d)
			if d.Online {
				online = d.Hostname
			}
		}
		if online == "" {
			for _, d := range found {
				if err := f.call(ctx, token, http.MethodDelete, "/device/"+d.NodeID, nil, nil); err != nil {
					return err
				}
				fmt.Printf("Deleted in Tailscale: %s (from %s, last seen %s)\n", d.short(), d.Hostname, d.LastSeen.UTC().Format("2006-01-02 15:04 UTC"))
			}
			if len(found) == 0 {
				fmt.Println("Nothing to delete in Tailscale.")
			}
			return nil
		}
		if !told {
			fmt.Printf("%s is still connected to Tailscale: waiting until it is gone, 5 minutes at most.\n", online)
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("%s is still connected to Tailscale: stop it first. Nothing was deleted", online)
		case <-time.After(5 * time.Second):
		}
	}
}

// Join brings this machine's node up, once and for all with a key of its own.
func (f *Front) Join(ctx context.Context) error {
	if f.config.Plain != "" {
		return nil
	}
	key := ""
	if _, err := os.Stat(filepath.Join(f.config.State, "tailscaled.state")); errors.Is(err, os.ErrNotExist) {
		token, err := f.token(ctx)
		if err != nil {
			return err
		}
		var made struct{ Key string }
		if err := f.call(ctx, token, http.MethodPost, "/tailnet/-/keys", map[string]any{
			"capabilities": map[string]any{"devices": map[string]any{"create": map[string]any{
				"reusable": false, "ephemeral": false, "preauthorized": true, "tags": f.config.Tags,
			}}}, "expirySeconds": 600,
		}, &made); err != nil {
			return err
		}
		key = made.Key
	}
	if err := os.MkdirAll(f.config.State, 0o700); err != nil {
		return err
	}
	f.node = &tsnet.Server{
		Hostname: f.hostname(f.host), Dir: f.config.State, AuthKey: key,
		Logf: func(string, ...any) {}, UserLogf: func(string, ...any) {},
	}
	if err := f.node.Start(); err != nil {
		return err
	}
	var err error
	f.local, err = f.node.LocalClient()
	return err
}

// Stopped says whether somebody started the vault by hand elsewhere and told
// this machine to stay away. Without an answer nobody may take the vault.
func (f *Front) Stopped(ctx context.Context) (bool, error) {
	token, err := f.token(ctx)
	if err != nil {
		return false, err
	}
	ours, err := f.devices(ctx, token)
	if err != nil {
		return false, err
	}
	me, ok := ours[f.host]
	if !ok {
		return false, errors.New("Tailscale does not know this machine's node yet")
	}
	return strings.HasSuffix(me.short(), stopped), nil
}

func (f *Front) set(ctx context.Context, token string, d Device, allowed bool, name string) error {
	if d.Authorized != allowed {
		if err := f.call(ctx, token, http.MethodPost, "/device/"+d.NodeID+"/authorized", map[string]bool{"authorized": allowed}, nil); err != nil {
			return err
		}
	}
	if d.short() == name {
		return nil
	}
	return f.call(ctx, token, http.MethodPost, "/device/"+d.NodeID+"/name", map[string]string{"name": name}, nil)
}

// Take cuts every other machine off first and takes the name after that. With
// `stop` the others may not come back by themselves.
func (f *Front) Take(ctx context.Context, stop bool) error {
	token, err := f.token(ctx)
	if err != nil {
		return err
	}
	ours, err := f.devices(ctx, token)
	if err != nil {
		return err
	}
	me, ok := ours[f.host]
	if !ok {
		return errors.New("Tailscale does not know this machine's node")
	}
	if !stop && strings.HasSuffix(me.short(), stopped) {
		return errors.New("the vault was started by hand on another machine")
	}
	for host, d := range ours {
		if host == f.host {
			continue
		}
		name := f.hostname(host)
		if stop || strings.HasSuffix(d.short(), stopped) {
			name += stopped
		}
		if err := f.set(ctx, token, d, false, name); err != nil {
			return err
		}
	}
	if err := f.set(ctx, token, me, true, f.config.Name); err != nil {
		return err
	}
	// Two machines can do this at the same time. Then only one has it now.
	if mine, err := f.Mine(ctx); err != nil || !mine {
		return errors.Join(errors.New("the name did not come to this machine"), err)
	}
	return nil
}

// Allow lets the machines take part again that Take(stop) kept away.
func (f *Front) Allow(ctx context.Context) error {
	token, err := f.token(ctx)
	if err != nil {
		return err
	}
	ours, err := f.devices(ctx, token)
	if err != nil {
		return err
	}
	for host, d := range ours {
		if host != f.host {
			if err := f.set(ctx, token, d, false, f.hostname(host)); err != nil {
				return err
			}
		}
	}
	return nil
}

// Mine asks Tailscale itself whether this machine has the name and is let in,
// and all others are not.
func (f *Front) Mine(ctx context.Context) (bool, error) {
	token, err := f.token(ctx)
	if err != nil {
		return false, err
	}
	ours, err := f.devices(ctx, token)
	if err != nil {
		return false, err
	}
	for host, d := range ours {
		if (host == f.host) != d.Authorized {
			return false, nil
		}
	}
	return ours[f.host].short() == f.config.Name, nil
}

// After names a machine that was in Tailscale later than `last`.
func (f *Front) After(ctx context.Context, last time.Time) (string, error) {
	token, err := f.token(ctx)
	if err != nil {
		return "", err
	}
	ours, err := f.devices(ctx, token)
	if err != nil {
		return "", err
	}
	for host, d := range ours {
		if host != f.host && (d.Online || d.LastSeen.After(last)) {
			return host, nil
		}
	}
	return "", nil
}

// Elsewhere names the machine that has the name now and is connected.
func (f *Front) Elsewhere(ctx context.Context) (string, error) {
	token, err := f.token(ctx)
	if err != nil {
		return "", err
	}
	ours, err := f.devices(ctx, token)
	if err != nil {
		return "", err
	}
	for host, d := range ours {
		if host != f.host && d.short() == f.config.Name && d.Online && d.Authorized {
			return host, nil
		}
	}
	return "", nil
}

// Named says whether this machine has the name and is let in, as far as it was
// told. Tailscale tells a node at once.
func (f *Front) Named(ctx context.Context) bool {
	if f.config.Plain != "" {
		token, err := f.token(ctx)
		if err != nil {
			return true
		}
		ours, err := f.devices(ctx, token)
		me := ours[f.host]
		return err != nil || me.Authorized && me.short() == f.config.Name
	}
	status, err := f.local.Status(ctx)
	if err != nil || status.Self == nil || status.BackendState != "Running" {
		return false
	}
	name, _, _ := strings.Cut(status.Self.DNSName, ".")
	return name == f.config.Name
}

func (f *Front) Listen(ctx context.Context) (net.Listener, error) {
	if f.config.Plain != "" {
		return net.Listen("tcp", f.config.Plain)
	}
	for !f.Named(ctx) {
		select {
		case <-ctx.Done():
			return nil, errors.New("the name did not come to this machine")
		case <-time.After(100 * time.Millisecond):
		}
	}
	status, err := f.local.Status(ctx)
	if err != nil {
		return nil, err
	}
	// Now, and not when the first person comes.
	go func() {
		wait, done := context.WithTimeout(context.Background(), 2*time.Minute)
		defer done()
		if _, _, err := f.local.CertPair(wait, strings.TrimSuffix(status.Self.DNSName, ".")); err != nil {
			say("no certificate for the name yet: %v", err)
		}
	}()
	return f.node.ListenTLS("tcp", ":443")
}

// Certs is where the node keeps the certificate of the name. It goes along with
// the copies, so that a new holder needs no new one.
func (f *Front) Certs() string {
	if f.config.Plain != "" {
		return ""
	}
	return filepath.Join(f.config.State, "certs")
}

func (f *Front) Close() {
	if f.node != nil {
		_ = f.node.Close()
	}
}
