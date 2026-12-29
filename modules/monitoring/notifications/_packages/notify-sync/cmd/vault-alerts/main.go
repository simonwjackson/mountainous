package main

import (
	"context"
	"flag"
	"html"
	"log"
	"os"
	"path/filepath"
	"time"

	"github.com/godbus/dbus/v5"
	ns "github.com/simonwjackson/mountainous/notify-sync"
)

func main() {
	flags := ns.RegisterClientFlags(flag.CommandLine)
	flag.Parse()
	client, err := flags.Client()
	if err != nil {
		log.Fatal(err)
	}
	bus, err := dbus.ConnectSessionBus()
	if err != nil {
		log.Fatal("session bus unavailable")
	}
	dir := ns.StateDirectory()
	if err := os.MkdirAll(dir, 0700); err != nil {
		log.Fatal(err)
	}
	err = client.ForwardVault(context.Background(), filepath.Join(dir, "vault.json"), func(i ns.Item) error {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		var id uint32
		return bus.Object(ns.BusName, ns.BusPath).CallWithContext(ctx, ns.BusName+".Notify", 0,
			"Vault", uint32(0), "", i.Summary, html.EscapeString(i.Body), []string{}, map[string]dbus.Variant{}, int32(-1)).Store(&id)
	})
	if err != nil {
		log.Fatal("vault alert stream interrupted; retry through systemd")
	}
}
