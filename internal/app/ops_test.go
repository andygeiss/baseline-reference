package app

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

// TestHealthzWithNoDatabaseIsUp: a nil read pool is a program with no
// database, not one whose database is down. Pinging it would panic in the
// handler, and the listener would answer every health check with a reset
// connection (patterns/go-http-server.md).
func TestHealthzWithNoDatabaseIsUp(t *testing.T) {
	t.Parallel()
	rec := httptest.NewRecorder()

	OpsHandler(nil, "v1.2.3").ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/healthz", nil))

	if rec.Code != http.StatusOK {
		t.Errorf("status = %d, want 200", rec.Code)
	}
	if got, want := rec.Body.String(), `{"status":"ok","version":"v1.2.3"}`; got != want {
		t.Errorf("body = %s, want %s", got, want)
	}
}
