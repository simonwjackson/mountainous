// vault-keeper runs the password vault on one machine at a time.
//
// Every machine that may run the vault has one keeper. The keepers agree
// through the voters (etcd) who holds the vault. The holder starts Vaultwarden
// as its own child, stands in front of it, and copies each change to the
// others. README.md says why there can never be two writers.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/simonwjackson/mountainous/letsencrypt"
)

type Config struct {
	Instance string
	Host     string
	StateDir string
	Socket   string
	// Who may run the vault, the preferred one first.
	Order []string
	// They hand the vault on by themselves when a machine before them is ready.
	Visitors []string
	// Host to address of its keeper, for the copies.
	Peers      map[string]string
	PeerListen string
	Voters     []string
	// Their names, in the same order.
	VoterNames []string
	CA         string
	Cert       string
	Key        string
	Server     ServerConfig
	Front      FrontConfig
	// The words before every message, "TEST: " for a test.
	AlertPrefix string
	Notify      string
	// Seconds. The holder's lease; when it stops without news from the voters.
	Lease, Stop int
}

func main() {
	log.SetFlags(0)
	if len(os.Args) < 3 {
		log.Fatal("usage: vault-keeper run|status|move|here|restart|new-key|may-import|import|refuse|export|copy|free|leave CONFIG [HOST|FOLDER]")
	}
	var c Config
	data, err := os.ReadFile(os.Args[2])
	if err == nil {
		err = json.Unmarshal(data, &c)
	}
	if err != nil {
		log.Fatal(err)
	}
	argument := ""
	if len(os.Args) > 3 {
		argument = os.Args[3]
	}
	switch os.Args[1] {
	case "run":
		ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
		defer stop()
		letsencrypt.Install(say)
		if err := NewKeeper(c).Run(ctx); err != nil {
			log.Fatal(err)
		}
	case "import":
		// The first copy of all, from the folder of a server that has stopped.
		lock, err := lockFiles(c.StateDir)
		if err != nil {
			log.Fatal(err)
		}
		defer lock.Close()
		if err := NewStore(c.StateDir).Import(argument, c.Server.Version); err != nil {
			log.Fatal(err)
		}
	case "may-import":
		// Before an import, as root, who can read the key. 3: the vault runs.
		if len(os.Args) != 4 {
			log.Fatal("usage: vault-keeper may-import CONFIG KEY-FILE")
		}
		c.Key = argument
		if err := mayImport(context.Background(), c); err != nil {
			log.Print(err)
			if errors.Is(err, errHeld) {
				os.Exit(3)
			}
			os.Exit(1)
		}
	case "refuse":
		// An import did not happen: what is here may not start in its place.
		marked, err := ReadStore(c.StateDir).Refuse()
		if err != nil {
			log.Fatal(err)
		}
		if marked {
			fmt.Println("The copy that is here will not start. First `leave`, then `import` again.")
		}
	case "export":
		// The keeper says that the copy is whole and new; then it is read.
		if err := call(c.Socket, "fresh", ""); err != nil {
			log.Fatal(err)
		}
		// A change can come in between; then the next try has the new state.
		for try := 0; ; try++ {
			err := ReadStore(c.StateDir).Export(argument)
			if err == nil {
				return
			}
			if try == 5 {
				log.Fatal(err)
			}
			time.Sleep(time.Second)
		}
	case "copy":
		// This machine's copy as it is, also an old one and without a keeper: for
		// people, never for the backup.
		store := ReadStore(c.StateDir)
		if err := store.Export(argument); err != nil {
			log.Fatal(err)
		}
		state, _ := store.Get()
		fmt.Printf("State %d.%d, made %s.\n", state.Term, state.Seq, ago(state.At))
	case "free", "leave":
		// The keeper may not run, so root says where the credential is.
		if len(os.Args) != 6 {
			log.Fatal("usage: vault-keeper free|leave CONFIG ID-FILE SECRET-FILE KEY-FILE")
		}
		c.Front.ID, c.Front.Secret, c.Key = os.Args[3], os.Args[4], os.Args[5]
		ctx, stop := context.WithTimeout(context.Background(), 5*time.Minute)
		defer stop()
		do := leave
		if os.Args[1] == "free" {
			do = func(ctx context.Context, c Config) error { return NewFront(c.Front, c.Host, c.Order).Remove(ctx, false) }
		}
		if err := do(ctx, c); err != nil {
			log.Fatal(err)
		}
	case "status", "move", "here", "restart", "new-key":
		if err := call(c.Socket, os.Args[1], argument); err != nil {
			log.Fatal(err)
		}
	default:
		log.Fatal("unknown command")
	}
}

func call(socket, command, argument string) error {
	client := http.Client{Timeout: 3 * time.Minute, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socket)
		},
	}}
	response, err := client.Post("http://keeper/"+command+"?to="+url.QueryEscape(argument), "", nil)
	if err != nil {
		return fmt.Errorf("the keeper does not answer: %w", err)
	}
	defer response.Body.Close()
	_, _ = io.Copy(os.Stdout, response.Body)
	if response.StatusCode != http.StatusOK {
		os.Exit(1)
	}
	return nil
}
