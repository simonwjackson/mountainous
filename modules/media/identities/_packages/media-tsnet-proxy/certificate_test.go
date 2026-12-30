package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io"
	"log"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/simonwjackson/mountainous/letsencrypt"
	"tailscale.com/tempfork/acme"
)

type handlerTransport struct{ http.Handler }

func (h handlerTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w.Result(), nil
}

// The library's own client, as it asks Let's Encrypt, against a made-up one that
// says "not found" for the certificate it has just made.
func TestCertificateThatIsNotFoundYet(t *testing.T) {
	const ca = "https://acme-v02.api.letsencrypt.org"
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "test.example"}, NotAfter: time.Now().Add(time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, template, template, key.Public(), key)
	if err != nil {
		t.Fatal(err)
	}
	unknown := 2
	mux := http.NewServeMux()
	mux.HandleFunc("/directory", func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprintf(w, `{"newNonce":"%[1]s/nonce","newAccount":"%[1]s/acme/new-acct","newOrder":"%[1]s/acme/new-order"}`, ca)
	})
	mux.HandleFunc("/nonce", func(http.ResponseWriter, *http.Request) {})
	mux.HandleFunc("/acme/new-acct", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Location", ca+"/acme/acct/1")
		io.WriteString(w, `{"status":"valid"}`)
	})
	mux.HandleFunc("/acme/new-order", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusCreated)
		fmt.Fprintf(w, `{"status":"ready","finalize":"%s/acme/finalize/1"}`, ca)
	})
	mux.HandleFunc("/acme/finalize/1", func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprintf(w, `{"status":"valid","certificate":"%s/acme/cert/1"}`, ca)
	})
	mux.HandleFunc("/acme/cert/1", func(w http.ResponseWriter, r *http.Request) {
		if unknown > 0 {
			unknown--
			http.NotFound(w, r)
			return
		}
		pem.Encode(w, &pem.Block{Type: "CERTIFICATE", Bytes: der})
	})
	nonces := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Replay-Nonce", "nonce")
		mux.ServeHTTP(w, r)
	})

	before := http.DefaultClient.Transport
	defer func() { http.DefaultClient.Transport = before }()
	fetch := func() error {
		client := &acme.Client{Key: key, DirectoryURL: ca + "/directory",
			RetryBackoff: func(int, *http.Request, *http.Response) time.Duration { return time.Millisecond }}
		order, err := client.AuthorizeOrder(context.Background(), acme.DomainIDs("test.example"))
		if err != nil {
			t.Fatal(err)
		}
		_, _, err = client.CreateOrderCert(context.Background(), order.FinalizeURL, []byte("csr"), true)
		return err
	}

	http.DefaultClient.Transport = handlerTransport{nonces}
	if err := fetch(); err == nil {
		t.Fatal("the library waits by itself now: letsencrypt is no longer needed")
	}

	unknown = 2
	var lines bytes.Buffer
	letsencrypt.Install(log.New(&lines, "", 0).Printf)
	if err := fetch(); err != nil {
		t.Fatal(err)
	}
	if strings.Count(lines.String(), "asking again") != 2 || !strings.Contains(lines.String(), "a new one is here") {
		t.Error(lines.String())
	}
}
