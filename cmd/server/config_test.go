package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"strings"
	"testing"
)

// TestParseConfig_Precedence is the one most likely to regress silently: a
// wrong answer here still starts a working server, just not the one asked for.
func TestParseConfig_Precedence(t *testing.T) {
	t.Setenv("PORT", "9000")    // t.Setenv restores it, and forbids t.Parallel
	t.Setenv("HOST", "0.0.0.0") // overridden by the flag below

	got, err := parseConfig([]string{"-host", "10.0.0.1"}, io.Discard)
	if err != nil {
		t.Fatalf("parseConfig: %v", err)
	}
	if got.Host != "10.0.0.1" {
		t.Errorf("Host = %q, want 10.0.0.1 (the flag beats HOST)", got.Host)
	}
	if got.Port != "9000" {
		t.Errorf("Port = %q, want 9000 (from the environment)", got.Port)
	}
	if got.DBPath != "app.db" {
		t.Errorf("DBPath = %q, want the built-in default app.db", got.DBPath)
	}
}

// TestParseConfig_EmptyEnvironment pins the rule that the binary is runnable
// with nothing configured at all.
func TestParseConfig_EmptyEnvironment(t *testing.T) {
	for _, key := range []string{"HOST", "PORT", "OPS_PORT", "DATABASE_URL", "LOG_LEVEL", "ENV"} {
		t.Setenv(key, "")
	}

	got, err := parseConfig(nil, io.Discard)
	if err != nil {
		t.Fatalf("parseConfig: %v", err)
	}
	if got.Host != "127.0.0.1" || got.Port != "8080" || got.Env != "dev" || got.LogLevel != slog.LevelInfo {
		t.Errorf("defaults = %+v", got)
	}
}

func TestParseConfig_Invalid(t *testing.T) {
	tests := []struct {
		name, env, value string
		args             []string
		want             string
	}{
		{name: "port not a number", args: []string{"-port", "http"}, want: "want a number"},
		{name: "port out of range", args: []string{"-port", "99999"}, want: "want a number"},
		{name: "ops-port out of range", args: []string{"-ops-port", "70000"}, want: "ops-port"},
		{name: "log level", args: []string{"-log-level", "chatty"}, want: "want debug, info, warn, or error"},
		{name: "env", env: "ENV", value: "staging", want: "want dev or prod"},
		// The listener's own address is no public origin behind a proxy.
		{name: "prod without a base URL", env: "ENV", value: "prod", want: "BASE_URL"},
		// A link mailed from production travels over the proxy's TLS, or not
		// at all (patterns/go-config.md rule 8).
		{name: "prod with an http base URL", env: "ENV", value: "prod", args: []string{"-base-url", "http://chat.example.com"}, want: "want https"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Setenv("BASE_URL", "") // a configured shell must not answer the prod case
			if tt.env != "" {
				t.Setenv(tt.env, tt.value)
			}
			_, err := parseConfig(tt.args, io.Discard)
			if err == nil {
				t.Fatal("parseConfig succeeded, want an error")
			}
			if !strings.Contains(err.Error(), tt.want) {
				t.Errorf("error = %q, want it to mention %q", err, tt.want)
			}
		})
	}
}

// TestParseConfig_UsageErrorsAreNotPrintedTwice: a bad flag is reported by the
// FlagSet, so parseConfig returns the errUsage sentinel rather than the flag
// package's error — main prints the default branch, and would double up.
func TestParseConfig_UsageErrorsAreNotPrintedTwice(t *testing.T) {
	var stderr bytes.Buffer

	_, err := parseConfig([]string{"-nope"}, &stderr)
	if !errors.Is(err, errUsage) {
		t.Fatalf("err = %v, want errUsage", err)
	}
	if !strings.Contains(stderr.String(), "-nope") {
		t.Error("the FlagSet did not report the bad flag")
	}

	stderr.Reset()
	if _, err := parseConfig([]string{"-h"}, &stderr); !errors.Is(err, flag.ErrHelp) {
		t.Errorf("-h: err = %v, want flag.ErrHelp", err)
	}
	// ENV is not a flag, so only the custom Usage can document it.
	if !strings.Contains(stderr.String(), "ENV") {
		t.Error("-h does not document the environment-only variables")
	}
}

// TestParseConfig_RefusesAStrayArgument: flag stops at the first argument that
// is not a flag, so every flag after it was never parsed. Started anyway,
// "server prod -port 9000" listens on the default port and says nothing
// (patterns/go-config.md).
func TestParseConfig_RefusesAStrayArgument(t *testing.T) {
	for _, tt := range []struct {
		args  []string
		stray string
	}{
		{[]string{"prod"}, "prod"},
		{[]string{"prod", "-port", "9000"}, "prod"},
		{[]string{"-port", "9000", "extra", "-host", "0.0.0.0"}, "extra"},
	} {
		var stderr bytes.Buffer

		got, err := parseConfig(tt.args, &stderr)

		if !errors.Is(err, errUsage) {
			t.Errorf("parseConfig(%q) = %+v, %v; want errUsage", tt.args, got, err)
		}
		// errUsage means the message is already on stderr: main prints nothing.
		if want := fmt.Sprintf("unexpected argument %q", tt.stray); !strings.Contains(stderr.String(), want) {
			t.Errorf("parseConfig(%q) wrote %q, want it to say %s", tt.args, stderr.String(), want)
		}
	}
}

// TestConfig_LogValue proves the allowlist is wired: slog renders the group,
// not the struct's fields by reflection.
func TestConfig_LogValue(t *testing.T) {
	t.Parallel()

	var buf bytes.Buffer
	logger := slog.New(slog.NewTextHandler(&buf, nil))
	logger.Info("started", "config", Config{Host: "127.0.0.1", Port: "8080", Env: "dev"})

	if !strings.Contains(buf.String(), "config.host=127.0.0.1") {
		t.Errorf("log = %q, want a config group", buf.String())
	}
}

// TestConfig_SecretsNeverLogged is the half LogValue alone does not cover.
// LogValue fires only when the Config *is* the value logged; nested in another
// struct, or under any fmt verb, slog and fmt print the fields themselves, and
// only the field's own type holds there (patterns/go-config.md).
func TestConfig_SecretsNeverLogged(t *testing.T) {
	t.Parallel()

	const key = "SUPER-SECRET-KEY"
	cfg := Config{Host: "127.0.0.1", Port: "8080", Env: "dev",
		AnthropicKey: key, SMTPPassword: key, InviteCode: key}

	cases := map[string]func(*slog.Logger){
		"the config itself":      func(l *slog.Logger) { l.Info("started", "config", cfg) },
		"nested in a struct":     func(l *slog.Logger) { l.Info("started", "boot", struct{ Cfg Config }{cfg}) },
		"in a slice":             func(l *slog.Logger) { l.Info("started", "all", []Config{cfg}) },
		"in a map":               func(l *slog.Logger) { l.Info("started", "all", map[string]Config{"a": cfg}) },
		"through a fmt verb":     func(l *slog.Logger) { l.Info(fmt.Sprintf("started %+v", cfg)) },
		"a field on its own":     func(l *slog.Logger) { l.Info("started", "key", cfg.AnthropicKey) },
		"a field through a verb": func(l *slog.Logger) { l.Info(fmt.Sprintf("key %v", cfg.SMTPPassword)) },
		"through %#v":            func(l *slog.Logger) { l.Info(fmt.Sprintf("started %#v", cfg)) },
	}
	for name, log := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			var buf bytes.Buffer
			log(slog.New(slog.NewJSONHandler(&buf, nil)))
			if strings.Contains(buf.String(), key) {
				t.Errorf("the secret reached the log line: %s", buf.String())
			}
		})
	}
}

// TestParseBaseURL_NeedsAHostName: url.Parse gives "http://:8080" a Host and no
// name, and a link built from it sends nobody anywhere (patterns/go-config.md).
func TestParseBaseURL_NeedsAHostName(t *testing.T) {
	t.Parallel()
	for _, raw := range []string{"http://:8080", "https://", "http:///reset"} {
		if u, err := parseBaseURL(raw); err == nil {
			t.Errorf("parseBaseURL(%q) = %v, want it refused", raw, u)
		}
	}
	if _, err := parseBaseURL("https://chat.example.com"); err != nil {
		t.Errorf("parseBaseURL refused a good address: %v", err)
	}
}
