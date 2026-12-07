package main

import (
	"bytes"
	"encoding/json/v2"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeServer answers the handful of calls the tool makes. It keeps real state,
// so a test can post a message and then read it back.
func fakeServer(t *testing.T) *httptest.Server {
	t.Helper()
	var posted []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch {
		case r.URL.Path == "/api/me":
			w.Write([]byte(`{"name":"Ada"}`))
		case r.URL.Path == "/api/rooms" && r.Method == http.MethodGet:
			w.Write([]byte(`{"rooms":[{"slug":"general","name":"General"},{"slug":"random","name":"Random"}]}`))
		case r.URL.Path == "/api/rooms/general/messages" && r.Method == http.MethodPost:
			var in struct {
				Body string `json:"body"`
			}
			json.UnmarshalRead(r.Body, &in)
			posted = append(posted, in.Body)
			w.WriteHeader(http.StatusCreated)
			json.MarshalWrite(w, map[string]any{
				"message": map[string]any{
					"seq": len(posted), "author": "Ada", "body": in.Body,
					"created_at": "2026-08-15T10:00:00Z",
				},
				"since": len(posted),
			})
		case r.URL.Path == "/api/rooms/general/messages":
			w.Write([]byte(`{"messages":[{"seq":1,"author":"Ada","body":"hello","created_at":"2026-08-15T10:00:00Z"}],"since":1}`))
		case strings.HasPrefix(r.URL.Path, "/api/rooms/nowhere/"):
			w.WriteHeader(http.StatusNotFound)
			w.Write([]byte(`{"error":"No room answers to that name."}`))
		default:
			w.WriteHeader(http.StatusNotFound)
			w.Write([]byte(`{"error":"no such thing"}`))
		}
	}))
	t.Cleanup(srv.Close)
	return srv
}

// call runs the tool exactly as a shell would, and hands back both streams.
// run() takes its arguments and its writers, so no process is involved.
func call(t *testing.T, srv *httptest.Server, args ...string) (stdout, stderr string, err error) {
	t.Helper()
	var out, errs bytes.Buffer
	full := append([]string{args[0], "-addr", srv.URL, "-token-file", tokenFile(t)}, args[1:]...)
	err = run(t.Context(), full, strings.NewReader(""), &out, &errs)
	return out.String(), errs.String(), err
}

// tokenFile writes a token where the tool reads one — a file, never the
// environment, because a variable is inherited by every child process.
func tokenFile(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(path, []byte("gochat_token\n"), 0o600); err != nil {
		t.Fatalf("writing the token file: %v", err)
	}
	return path
}

func TestRunRooms(t *testing.T) {
	t.Parallel()
	srv := fakeServer(t)

	t.Run("plain output is one room per line", func(t *testing.T) {
		stdout, _, err := call(t, srv, "rooms")
		if err != nil {
			t.Fatalf("run: %v", err)
		}
		want := "general\tGeneral\nrandom\tRandom\n"
		if stdout != want {
			t.Errorf("stdout = %q, want %q", stdout, want)
		}
	})

	t.Run("-json parses back", func(t *testing.T) {
		stdout, _, err := call(t, srv, "rooms", "-json")
		if err != nil {
			t.Fatalf("run: %v", err)
		}
		// One object per line, so a reader can take it a line at a time.
		lines := strings.Split(strings.TrimSpace(stdout), "\n")
		if len(lines) != 2 {
			t.Fatalf("got %d lines, want 2:\n%s", len(lines), stdout)
		}
		for _, line := range lines {
			var room struct {
				Slug string `json:"slug"`
				Name string `json:"name"`
			}
			if err := json.Unmarshal([]byte(line), &room); err != nil {
				t.Fatalf("line %q does not parse: %v", line, err)
			}
			if room.Slug == "" || room.Name == "" {
				t.Errorf("line %q lost a field", line)
			}
		}
	})
}

func TestRunRead(t *testing.T) {
	t.Parallel()
	srv := fakeServer(t)

	stdout, stderr, err := call(t, srv, "read", "general")
	if err != nil {
		t.Fatalf("run: %v", err)
	}

	if !strings.Contains(stdout, "Ada: hello") {
		t.Errorf("stdout = %q, want the message", stdout)
	}
	// The cursor is not data. It goes to stderr so it never lands in the middle
	// of what a pipe is reading.
	if strings.Contains(stdout, "next cursor") {
		t.Error("the cursor was written to stdout, where the data goes")
	}
	if !strings.Contains(stderr, "next cursor: 1") {
		t.Errorf("stderr = %q, want the next cursor", stderr)
	}
}

func TestRunPost(t *testing.T) {
	t.Parallel()
	srv := fakeServer(t)

	t.Run("plain output is the new cursor", func(t *testing.T) {
		stdout, _, err := call(t, srv, "post", "general", "hello there")
		if err != nil {
			t.Fatalf("run: %v", err)
		}
		if strings.TrimSpace(stdout) == "" {
			t.Error("post said nothing, so a script cannot carry on from it")
		}
	})

	t.Run("-json parses back", func(t *testing.T) {
		stdout, _, err := call(t, srv, "post", "-json", "general", "hello again")
		if err != nil {
			t.Fatalf("run: %v", err)
		}
		var msg struct {
			Seq  int64  `json:"seq"`
			Body string `json:"body"`
		}
		if err := json.Unmarshal([]byte(strings.TrimSpace(stdout)), &msg); err != nil {
			t.Fatalf("stdout %q does not parse: %v", stdout, err)
		}
		if msg.Body != "hello again" || msg.Seq == 0 {
			t.Errorf("message = %+v, want the body back with a sequence", msg)
		}
	})

	// run takes stdin as a parameter, so `git log | gochat post general -`
	// is tested without a process to feed it (patterns/go-cli.md).
	t.Run("- reads the message from stdin", func(t *testing.T) {
		var out, errs bytes.Buffer
		args := []string{"post", "-addr", srv.URL, "-token-file", tokenFile(t), "-json", "general", "-"}
		if err := run(t.Context(), args, strings.NewReader("from a pipe"), &out, &errs); err != nil {
			t.Fatalf("run: %v (stderr: %s)", err, errs.String())
		}
		var msg struct {
			Body string `json:"body"`
		}
		if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &msg); err != nil {
			t.Fatalf("stdout %q does not parse: %v", out.String(), err)
		}
		if msg.Body != "from a pipe" {
			t.Errorf("body = %q, want what stdin held", msg.Body)
		}
	})
}

func TestRunWhoami(t *testing.T) {
	t.Parallel()
	srv := fakeServer(t)

	stdout, _, err := call(t, srv, "whoami")

	if err != nil {
		t.Fatalf("run: %v", err)
	}
	if strings.TrimSpace(stdout) != "Ada" {
		t.Errorf("stdout = %q, want Ada", stdout)
	}
}

func TestRunUsageErrors(t *testing.T) {
	t.Parallel()
	srv := fakeServer(t)

	tests := []struct {
		name string
		args []string
	}{
		{"no command at all", []string{}},
		{"a command nobody has", []string{"dance"}},
		{"read without a room", []string{"read"}},
		{"read with two rooms", []string{"read", "general", "random"}},
		{"post without a room", []string{"post"}},
		{"a flag that does not exist", []string{"rooms", "-loud"}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			var out, errs bytes.Buffer
			args := tt.args
			if len(args) > 0 {
				args = append([]string{args[0], "-addr", srv.URL}, args[1:]...)
			}

			err := run(t.Context(), args, strings.NewReader(""), &out, &errs)

			// Exit 2 is the flag package's own convention for this, and scripts
			// branch on it.
			if !errors.Is(err, errUsage) {
				t.Errorf("err = %v, want errUsage", err)
			}
			// stdout is data. A usage complaint is not data.
			if out.Len() != 0 {
				t.Errorf("stdout = %q, want nothing", out.String())
			}
			if errs.Len() == 0 {
				t.Error("nothing on stderr to explain the problem")
			}
		})
	}
}

// TestRunHelpExitsZero keeps `gochat -h | less` from looking like a failure.
func TestRunHelpExitsZero(t *testing.T) {
	t.Parallel()

	for _, arg := range []string{"-h", "-help", "--help", "help"} {
		var out, errs bytes.Buffer
		if err := run(t.Context(), []string{arg}, strings.NewReader(""), &out, &errs); err != nil {
			t.Errorf("run(%s) = %v, want nil", arg, err)
		}
		if !strings.Contains(errs.String(), "Usage:") {
			t.Errorf("run(%s) printed no usage", arg)
		}
	}
}

// TestFlagsAfterTheRoomAreExplained covers the mistake this argument order
// invites. Go's flag parsing stops at the first plain argument, so a flag
// written after the room name silently becomes an extra argument.
func TestFlagsAfterTheRoomAreExplained(t *testing.T) {
	t.Parallel()
	srv := fakeServer(t)

	var out, errs bytes.Buffer
	err := run(t.Context(), []string{"read", "-addr", srv.URL, "general", "-json"}, strings.NewReader(""), &out, &errs)

	if !errors.Is(err, errUsage) {
		t.Fatalf("err = %v, want errUsage", err)
	}
	if !strings.Contains(errs.String(), "flags go before the room name") {
		t.Errorf("stderr does not explain the order:\n%s", errs.String())
	}
}

func TestRunVersion(t *testing.T) {
	t.Parallel()
	var out, errs bytes.Buffer

	if err := run(t.Context(), []string{"version"}, strings.NewReader(""), &out, &errs); err != nil {
		t.Fatalf("run: %v", err)
	}

	if strings.TrimSpace(out.String()) == "" {
		t.Error("version printed nothing")
	}
}

// TestServerFailuresBecomeAdvice checks the one thing a person needs when a
// token stops working: what to do about it.
func TestServerFailuresBecomeAdvice(t *testing.T) {
	t.Parallel()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusUnauthorized)
		w.Write([]byte(`{"error":"That token is not valid."}`))
	}))
	t.Cleanup(srv.Close)

	var out, errs bytes.Buffer
	err := run(t.Context(), []string{"rooms", "-addr", srv.URL, "-token-file", tokenFile(t)}, strings.NewReader(""), &out, &errs)

	if err == nil {
		t.Fatal("a 401 was treated as success")
	}
	// Exit 1, not 2: the command was well formed, the server refused it.
	if errors.Is(err, errUsage) {
		t.Error("a refused token was reported as a usage error")
	}
	if !strings.Contains(err.Error(), "token") {
		t.Errorf("err = %v, want it to mention the token", err)
	}
}

func TestTokenComesFromTheFileFirst(t *testing.T) {
	// No t.Parallel: t.Setenv below restores the variable, and forbids it.
	var got string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = r.Header.Get("Authorization")
		w.Write([]byte(`{"name":"Ada"}`))
	}))
	t.Cleanup(srv.Close)

	// Both are set. The file wins, because the variable is the leaky one.
	t.Setenv("GOCHAT_TOKEN", "gochat_from_env")
	path := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(path, []byte("gochat_from_file\n"), 0o600); err != nil {
		t.Fatalf("writing the token file: %v", err)
	}

	var out, errs bytes.Buffer
	if err := run(t.Context(), []string{"whoami", "-addr", srv.URL, "-token-file", path}, strings.NewReader(""), &out, &errs); err != nil {
		t.Fatalf("run: %v", err)
	}

	if got != "Bearer gochat_from_file" {
		t.Errorf("Authorization = %q, want the token from the file", got)
	}
}

func TestTokenFallsBackToTheEnvironment(t *testing.T) {
	// No t.Parallel, for the same reason as the test above.
	var got string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = r.Header.Get("Authorization")
		w.Write([]byte(`{"name":"Ada"}`))
	}))
	t.Cleanup(srv.Close)

	t.Setenv("GOCHAT_TOKEN", "gochat_from_env")
	t.Setenv("GOCHAT_TOKEN_FILE", "")

	var out, errs bytes.Buffer
	if err := run(t.Context(), []string{"whoami", "-addr", srv.URL}, strings.NewReader(""), &out, &errs); err != nil {
		t.Fatalf("run: %v", err)
	}

	if got != "Bearer gochat_from_env" {
		t.Errorf("Authorization = %q, want the token from the environment", got)
	}
}

func TestAMissingTokenFileIsReported(t *testing.T) {
	t.Parallel()
	srv := fakeServer(t)
	var out, errs bytes.Buffer

	err := run(t.Context(), []string{"rooms", "-addr", srv.URL, "-token-file", "/no/such/file"}, strings.NewReader(""), &out, &errs)

	// Silently falling back to no token would answer "not signed in", which
	// sends the reader looking in the wrong place.
	// A token that cannot be read is a configuration error: one line on
	// stderr, exit 2 (patterns/go-cli.md, Config precedence).
	if !errors.Is(err, errUsage) {
		t.Fatalf("err = %v, want a usage error", err)
	}
	// The line names the file and the two settings that pick it: the fix.
	if !strings.Contains(errs.String(), "/no/such/file") || !strings.Contains(errs.String(), "-token-file or GOCHAT_TOKEN_FILE") ||
		strings.Count(errs.String(), "\n") != 1 {
		t.Errorf("stderr = %q, want one line naming the token file and how to fix it", errs.String())
	}
}

// TestAnEmptyTokenIsRefused: an empty file, a blank variable, or no token at
// all would be sent as no token, and the server's "not signed in" sends the
// reader looking at the server. The tool says which source was empty and how
// to fill it, before it sends anything (patterns/go-cli.md, Config precedence).
func TestAnEmptyTokenIsRefused(t *testing.T) {
	// No t.Parallel: t.Setenv below forbids it.
	called := false
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		called = true
		w.Write([]byte(`{"name":"Ada"}`))
	}))
	t.Cleanup(srv.Close)

	empty := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(empty, []byte("\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("GOCHAT_TOKEN_FILE", "")

	for _, tt := range []struct {
		name, env, file, names string
	}{
		{"an empty file", "gochat_not_this_one", empty, empty},
		{"a blank variable", " \n", "", "$GOCHAT_TOKEN"},
		{"no token anywhere", "", "", "$GOCHAT_TOKEN"},
	} {
		t.Setenv("GOCHAT_TOKEN", tt.env)
		args := []string{"whoami", "-addr", srv.URL}
		if tt.file != "" {
			args = append(args, "-token-file", tt.file)
		}
		var out, errs bytes.Buffer
		err := run(t.Context(), args, strings.NewReader(""), &out, &errs)
		if !errors.Is(err, errUsage) {
			t.Errorf("%s: err = %v, want a usage error", tt.name, err)
		}
		if !strings.Contains(errs.String(), "no token in") || !strings.Contains(errs.String(), tt.names) ||
			!strings.Contains(errs.String(), "-token-file or GOCHAT_TOKEN_FILE") || strings.Count(errs.String(), "\n") != 1 {
			t.Errorf("%s: stderr = %q, want one line naming the source and the fix", tt.name, errs.String())
		}
	}
	if called {
		t.Error("a request was sent with no token")
	}
}

// TestARefusedMessageIsExplainedInTheToolsOwnWords: the adapter's error carries
// the status code and nothing the server wrote (patterns/go-http-client.md),
// because a server's refusal quotes the request back and this tool's stderr is
// somebody's log. So the reason a person needs comes from the tool, which knows
// the rule: the domain's own limit.
func TestARefusedMessageIsExplainedInTheToolsOwnWords(t *testing.T) {
	t.Parallel()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusUnprocessableEntity)
		w.Write([]byte(`{"error":"\"hello ada@example.com\" is not allowed here"}`))
	}))
	t.Cleanup(srv.Close)

	_, stderr, err := call(t, srv, "post", "general", "hello ada@example.com")

	if err == nil || errors.Is(err, errUsage) {
		t.Fatalf("err = %v, want a failure that is not a usage error", err)
	}
	said := err.Error() + stderr
	if !strings.Contains(said, "status 422") || !strings.Contains(said, "1 to 2000 characters") {
		t.Errorf("the refusal does not say what a message may be: %q", said)
	}
	for _, leak := range []string{"ada@example.com", "not allowed here"} {
		if strings.Contains(said, leak) {
			t.Errorf("the refusal carries %q, which the server wrote or the request held: %q", leak, said)
		}
	}
}

// TestACommandThatTakesNoArgumentsRefusesOne: flag stops at the first argument
// that is not a flag, so in "gochat rooms extra -json" the -json is never
// parsed. Run anyway, the command prints the other format with exit 0, and the
// script reading it finds out later (patterns/go-cli.md).
func TestACommandThatTakesNoArgumentsRefusesOne(t *testing.T) {
	t.Parallel()
	srv := fakeServer(t)
	for _, args := range [][]string{
		{"rooms", "extra"},
		{"rooms", "extra", "-json"},
		{"whoami", "extra"},
		{"version", "extra"},
	} {
		t.Run(strings.Join(args, " "), func(t *testing.T) {
			t.Parallel()
			stdout, stderr, err := call(t, srv, args...)
			if !errors.Is(err, errUsage) {
				t.Errorf("err = %v, want a usage error", err)
			}
			if stdout != "" {
				t.Errorf("the command ran anyway: %q", stdout)
			}
			if !strings.Contains(stderr, "takes no arguments") || !strings.Contains(stderr, "Usage:") {
				t.Errorf("stderr does not say what was wrong: %q", stderr)
			}
		})
	}
}

// TestATokenWithAControlCharacterIsRefused: a token file with a second line —
// two tokens pasted, a stray carriage return inside one — is a header value
// net/http refuses, on every request, with an error that names a header and no
// file. The tool says which file, before it sends anything
// (patterns/go-cli.md, Config precedence).
func TestATokenWithAControlCharacterIsRefused(t *testing.T) {
	// No t.Parallel: t.Setenv below forbids it.
	called := false
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		called = true
		w.Write([]byte(`{"name":"Ada"}`))
	}))
	t.Cleanup(srv.Close)

	twoLines := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(twoLines, []byte("gochat_first\ngochat_second\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("GOCHAT_TOKEN", "gochat_with_a\x01bell")
	t.Setenv("GOCHAT_TOKEN_FILE", "")

	for name, args := range map[string][]string{
		"in the file":        {"whoami", "-addr", srv.URL, "-token-file", twoLines},
		"in the environment": {"whoami", "-addr", srv.URL},
	} {
		var out, errs bytes.Buffer
		err := run(t.Context(), args, strings.NewReader(""), &out, &errs)
		if !errors.Is(err, errUsage) {
			t.Fatalf("%s: err = %v, want a usage error", name, err)
		}
		if !strings.Contains(errs.String(), "control character") || strings.Count(errs.String(), "\n") != 1 {
			t.Errorf("%s: stderr = %q, want one line saying what is wrong with the token", name, errs.String())
		}
		for _, leak := range []string{"gochat_first", "gochat_second", "gochat_with_a"} {
			if strings.Contains(err.Error()+errs.String(), leak) {
				t.Errorf("%s: the refusal prints the token: %v", name, err)
			}
		}
	}
	if called {
		t.Error("a request was sent with a token the tool should have refused")
	}
}

// A token's one trailing line break is not a control character in the token:
// every editor leaves one in a file, and a variable set from that file can
// carry it along. Both sources reach the same trim and the same check
// (patterns/go-cli.md, Config precedence).
func TestATokenMayEndInALineBreak(t *testing.T) {
	// No t.Parallel: t.Setenv below forbids it.
	for _, ending := range []string{"\n", "\r\n", " ", ""} {
		path := filepath.Join(t.TempDir(), "token")
		if err := os.WriteFile(path, []byte("gochat_token"+ending), 0o600); err != nil {
			t.Fatal(err)
		}
		t.Setenv("GOCHAT_TOKEN", "gochat_not_this_one")
		if got, err := readToken(path, io.Discard); err != nil || string(got) != "gochat_token" {
			t.Errorf("readToken from a file ending %q = %q, %v; want gochat_token", ending, string(got), err)
		}
		t.Setenv("GOCHAT_TOKEN", "gochat_token"+ending)
		if got, err := readToken("", io.Discard); err != nil || string(got) != "gochat_token" {
			t.Errorf("readToken from a variable ending %q = %q, %v; want gochat_token", ending, string(got), err)
		}
	}
}
