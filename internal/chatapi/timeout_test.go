package chatapi

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// TestATimeoutWhileTheAnswerIsReadIsADeadline: the answer's headers have
// arrived and the client's Timeout runs out while the body is read. The
// caller's context never sees that deadline; the response's request carries
// it, and decode reads that one. It is a slow server, not an answer that is
// not JSON (patterns/go-http-client.md, One request, end to end). Inside the
// package, because the Timeout is the client's own.
func TestATimeoutWhileTheAnswerIsReadIsADeadline(t *testing.T) {
	t.Parallel()
	held := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"name":`) // the headers and the start of an answer
		w.(http.Flusher).Flush()
		<-held // and the rest never comes
	}))
	t.Cleanup(srv.Close)
	t.Cleanup(func() { close(held) }) // first: Close waits for the handler

	c := New(srv.URL, "gochat_token")
	c.http.Timeout = 200 * time.Millisecond

	_, err := c.Me(t.Context())

	if !errors.Is(err, context.DeadlineExceeded) {
		t.Errorf("err = %v, want context.DeadlineExceeded", err)
	}
	if err != nil && strings.Contains(err.Error(), "not the JSON") {
		t.Errorf("err = %v: a timeout reads as a bad answer", err)
	}
	if err != nil && !strings.Contains(err.Error(), "chatapi: decode answer") {
		t.Errorf("err = %v, want it to name the operation", err)
	}
}
