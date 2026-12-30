package letsencrypt

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

type answers func(*http.Request) (int, string)

func (f answers) RoundTrip(r *http.Request) (*http.Response, error) {
	status, body := f(r)
	if status == 0 {
		return nil, errors.New("no route")
	}
	return &http.Response{StatusCode: status, Status: fmt.Sprint(status), Header: http.Header{}, Body: io.NopCloser(strings.NewReader(body))}, nil
}

type journal struct {
	mu    sync.Mutex
	lines []string
}

func (j *journal) say(format string, args ...any) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.lines = append(j.lines, fmt.Sprintf(format, args...))
}

func (j *journal) count(words string) (n int) {
	j.mu.Lock()
	defer j.mu.Unlock()
	for _, line := range j.lines {
		if strings.Contains(line, words) {
			n++
		}
	}
	return n
}

const ca = "https://acme-v02.api.letsencrypt.org"

func ask(t *testing.T, c *clerk, method, url string) (int, string) {
	t.Helper()
	r, err := http.NewRequest(method, url, nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := c.RoundTrip(r)
	if err != nil {
		return 0, ""
	}
	body, _ := io.ReadAll(response.Body)
	return response.StatusCode, string(body)
}

func TestNotFoundIsAskedAgainForAWhile(t *testing.T) {
	var j journal
	c := newClerk(answers(func(*http.Request) (int, string) { return 404, "" }), j.say)
	for range patience {
		if status, _ := ask(t, c, "POST", ca+"/acme/cert/1"); status != 503 {
			t.Error("it gives up early")
		}
	}
	if status, _ := ask(t, c, "POST", ca+"/acme/cert/1"); status != 404 || j.count("renewal failed") != 1 {
		t.Error("it never gives up, or does so in silence")
	}
	for _, other := range [][2]string{{"POST", ca + "/directory"}, {"GET", ca + "/acme/renewal-info/1"}, {"POST", "https://example.com/acme/cert/1"}} {
		if status, _ := ask(t, c, other[0], other[1]); status != 404 {
			t.Error("it changes the answer of", other)
		}
	}
}

func TestARefusalIsSaidOnceAndStaysReadable(t *testing.T) {
	var j journal
	const refusal = `{"type":"urn:ietf:params:acme:error:alreadyReplaced","detail":"already has a replacement order"}`
	c := newClerk(answers(func(*http.Request) (int, string) { return 409, refusal }), j.say)
	for range 3 {
		if status, body := ask(t, c, "POST", ca+"/acme/new-order"); status != 409 || body != refusal {
			t.Error("the library gets another answer:", status, body)
		}
	}
	if j.count("alreadyReplaced: already has a replacement order") != 1 {
		t.Error(j.lines)
	}
}

func TestOrdinaryAnswersAreNoFailure(t *testing.T) {
	var j journal
	c := newClerk(answers(func(*http.Request) (int, string) {
		return 400, `{"type":"urn:ietf:params:acme:error:badNonce"}`
	}), j.say)
	ask(t, c, "POST", ca+"/acme/new-order")
	if len(j.lines) != 0 {
		t.Error(j.lines)
	}
}

func TestAnOrderWithoutACertificateIsSaid(t *testing.T) {
	for _, arrives := range []bool{true, false} {
		var j journal
		c := newClerk(answers(func(*http.Request) (int, string) { return 200, "" }), j.say)
		c.limit = 50 * time.Millisecond
		ask(t, c, "POST", ca+"/acme/new-order")
		if arrives {
			ask(t, c, "POST", ca+"/acme/cert/1")
		}
		time.Sleep(300 * time.Millisecond)
		if failed := j.count("renewal failed") == 1; failed == arrives {
			t.Error("arrives:", arrives, j.lines)
		}
	}
}

func TestNoConnectionIsSaid(t *testing.T) {
	var j journal
	c := newClerk(answers(func(*http.Request) (int, string) { return 0, "" }), j.say)
	ask(t, c, "GET", ca+"/directory")
	ask(t, c, "GET", "https://example.com/")
	if j.count("cannot be reached") != 1 || len(j.lines) != 1 {
		t.Error(j.lines)
	}
}
