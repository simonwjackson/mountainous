package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// A tailnet with the plain server's node, two keepers, and machines that are
// none of the vault's business.
func tailnet(t *testing.T) (*Front, map[string]*Device, *[]string) {
	devices := map[string]*Device{
		"1": {NodeID: "1", Name: "vault.example.ts.net", Hostname: "vault"},
		"2": {NodeID: "2", Name: "vault-aka-stopped.example.ts.net", Hostname: "vault-aka"},
		"3": {NodeID: "3", Name: "vault-yari.example.ts.net", Hostname: "vault-yari"},
		"4": {NodeID: "4", Name: "vault-test.example.ts.net", Hostname: "vault-test-aka", Online: true},
		"5": {NodeID: "5", Name: "aka.example.ts.net", Hostname: "aka", Online: true},
	}
	var deleted []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/oauth/token":
			w.Write([]byte(`{"access_token":"made-up"}`))
		case r.Method == http.MethodDelete:
			id := strings.TrimPrefix(r.URL.Path, "/device/")
			deleted = append(deleted, id)
			delete(devices, id)
		default:
			var all struct {
				Devices []*Device `json:"devices"`
			}
			for _, d := range devices {
				all.Devices = append(all.Devices, d)
			}
			json.NewEncoder(w).Encode(all)
		}
	}))
	t.Cleanup(server.Close)
	file := filepath.Join(t.TempDir(), "made-up")
	os.WriteFile(file, []byte("made-up"), 0o600)
	return NewFront(FrontConfig{Name: "vault", API: server.URL, ID: file, Secret: file}, "aka", []string{"aka", "yari"}), devices, &deleted
}

func TestOnlyTheNodesThatAreMeantGo(t *testing.T) {
	for own, want := range map[bool][]string{false: {"1"}, true: {"2"}} {
		front, _, deleted := tailnet(t)
		if err := front.Remove(context.Background(), own); err != nil {
			t.Fatal(err)
		}
		slices.Sort(*deleted)
		if !slices.Equal(*deleted, want) {
			t.Errorf("own %v: %v", own, *deleted)
		}
	}
}

func TestAConnectedNodeStays(t *testing.T) {
	front, devices, deleted := tailnet(t)
	devices["2"].Online = true
	ctx, stop := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer stop()
	if err := front.Remove(ctx, true); err == nil || len(*deleted) != 0 {
		t.Error(err, *deleted)
	}
}
