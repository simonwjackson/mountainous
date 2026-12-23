// whomever-proxy asks the outside world on behalf of Whomever, Simon's
// messenger, so that his phone never contacts a site itself: a link's title,
// description, site name and picture. One Matrix user may use it.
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
	flag.Parse()
	if *user == "" || flag.NArg() != 0 {
		flag.Usage()
		os.Exit(2)
	}
	server := &http.Server{
		Addr:              *listen,
		Handler:           NewServer(NewFetcher(publicWeb), NewSignIn(*homeserver, *user), defaultLimits),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      time.Minute,
		IdleTimeout:       time.Minute,
		MaxHeaderBytes:    32 << 10,
	}
	slog.Info("listening", "address", *listen)
	slog.Error("stopped", "error", server.ListenAndServe())
	os.Exit(1)
}
