// whomever-proxy asks the outside world on behalf of Whomever, Simon's
// messenger, so that his phone never contacts a site itself: a link's title,
// description, site name and picture, and GIFs from KLIPY once it has a key.
// One Matrix user may use it. It also sends the rest of a file that Synapse
// has, where a download stopped.
//
// The interface is docs/server-api.md in the app's repository.
package main

import (
	"flag"
	"log/slog"
	"net/http"
	"os"
	"time"
)

func main() {
	listen := flag.String("listen", "127.0.0.1:8010", "address to listen on")
	homeserver := flag.String("homeserver", "http://127.0.0.1:8008", "homeserver that knows the access tokens")
	user := flag.String("user", "", "the Matrix user who may use this")
	keyFile := flag.String("klipy-key-file", "", "file with the key of KLIPY, to search for GIFs")
	flag.Parse()
	if *user == "" || flag.NArg() != 0 {
		flag.Usage()
		os.Exit(2)
	}
	var gifs *GIFs
	if *keyFile != "" {
		key, err := os.ReadFile(*keyFile)
		if err != nil {
			slog.Error("no key of KLIPY", "error", err)
			os.Exit(1)
		}
		gifs = NewGIFs(klipy, string(key))
	}
	rest, err := NewRest(*homeserver)
	if err != nil {
		slog.Error("no homeserver", "error", err)
		os.Exit(2)
	}
	server := &http.Server{
		Addr:              *listen,
		Handler:           NewServer(NewFetcher(publicWeb), NewSignIn(*homeserver, *user), gifs, rest, defaultLimits),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      time.Minute,
		IdleTimeout:       time.Minute,
		MaxHeaderBytes:    32 << 10,
	}
	slog.Info("listening", "address", *listen, "gifs", gifs != nil)
	slog.Error("stopped", "error", server.ListenAndServe())
	os.Exit(1)
}
