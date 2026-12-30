package main

import (
	"context"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"
)

type ServerConfig struct {
	Program string
	Version string
	Port    int
	Env     map[string]string
	// Read when it is there: `vault-invite` puts its settings in it.
	ExtraEnv string
}

// Server is Vaultwarden as a child of the keeper. It is in the keeper's own
// cgroup and dies with it: there is no moment in which it runs alone.
type Server struct {
	command *exec.Cmd
	done    chan struct{}
}

func StartServer(ctx context.Context, c ServerConfig, data string) (*Server, error) {
	command := exec.Command(c.Program)
	command.Env = []string{
		"PATH=" + os.Getenv("PATH"),
		"DATA_FOLDER=" + data,
		"ROCKET_ADDRESS=127.0.0.1",
		fmt.Sprintf("ROCKET_PORT=%d", c.Port),
	}
	for name, value := range c.Env {
		command.Env = append(command.Env, name+"="+value)
	}
	if c.ExtraEnv != "" {
		if extra, err := os.ReadFile(c.ExtraEnv); err == nil {
			command.Env = append(command.Env, settings(string(extra))...)
		}
	}
	command.Stdout, command.Stderr = os.Stderr, os.Stderr
	command.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
	if err := command.Start(); err != nil {
		return nil, err
	}
	s := &Server{command, make(chan struct{})}
	go func() { _ = command.Wait(); close(s.done) }()
	for until := boot() + 30*time.Second; boot() < until; {
		select {
		case <-s.done:
			return nil, fmt.Errorf("vaultwarden ended: %v", command.ProcessState)
		case <-ctx.Done():
			s.Kill()
			return nil, ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
		client := http.Client{Timeout: 2 * time.Second}
		if response, err := client.Get(fmt.Sprintf("http://127.0.0.1:%d/alive", c.Port)); err == nil {
			response.Body.Close()
			if response.StatusCode == http.StatusOK {
				return s, nil
			}
		}
	}
	s.Kill()
	return nil, fmt.Errorf("vaultwarden does not answer")
}

func (s *Server) Kill() {
	_ = s.command.Process.Kill()
	<-s.done
}

func (s *Server) Stop() {
	_ = s.command.Process.Signal(syscall.SIGTERM)
	select {
	case <-s.done:
	case <-time.After(10 * time.Second):
		s.Kill()
	}
}

// settings reads a file of NAME='value' lines as systemd does: the quotes around
// a value are not part of it.
func settings(text string) []string {
	all := lines(text)
	for i, line := range all {
		name, value, _ := strings.Cut(line, "=")
		if n := len(value); n > 1 && value[0] == '\'' && value[n-1] == '\'' {
			value = value[1 : n-1]
		}
		all[i] = name + "=" + value
	}
	return all
}
