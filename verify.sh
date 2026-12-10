#!/bin/sh
# Reproducible verification of the baseline reference implementation.
# Runs every mechanical gate of the baseline's check recipe (stack/makefile.md,
# explained in operations/ci.md), then boots the real binary and smoke-tests the
# running application. Exits non-zero on any failure.
#
# Usage: ./verify.sh [project-dir]   (defaults to the directory of this script)
set -eu

cd "${1:-$(dirname "$0")}"

# Pinned in the baseline's VERSIONS.md; update both together.
HTMX_SHA256="fd25ba3fe5e44768756f23862a6daa4f928192199a121e825e882e719bc8aabd"
# The TinyGo that builds the room map's module. Pinned in the baseline's
# VERSIONS.md; update both together, and rebuild the module with make wasm.
TINYGO_VERSION="0.45.0"

PORT="${PORT:-8091}"
OPS_PORT="${OPS_PORT:-6061}"
WORKDIR="$(mktemp -d)"
SERVER_PID=""
JAR="$WORKDIR/cookies"
INVITE="open-sesame-1234"
cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    rm -rf "$WORKDIR"
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

step "gofmt"
[ -z "$(gofmt -l .)" ] || { gofmt -l .; fail "gofmt"; }

step "go vet"
go vet ./...

step "go vet, go fix -diff and staticcheck, js/wasm: the browser packages"
# patterns/wasm-client.md rule 3: the host tools never see a js && wasm file,
# so this module's own packages are checked under the target they build for and
# the build tags TinyGo compiles them with — the Makefile's WASM_TAGS, which
# make wasm holds to what TinyGo prints. A failed or empty list is a red gate,
# not a vet of . that passes.
WASM_TAGS="$(sed -n 's/^WASM_TAGS = //p' Makefile)"
[ -n "$WASM_TAGS" ] || fail "the Makefile names no WASM_TAGS"
BROWSER="$(GOOS=js GOARCH=wasm go list -deps -tags "$WASM_TAGS" -f '{{with .Module}}{{if .Main}}{{$.ImportPath}}{{end}}{{end}}' ./cmd/roommap)" \
    || fail "listing the browser packages"
[ -n "$BROWSER" ] || fail "the browser package list is empty"
GOOS=js GOARCH=wasm go vet -tags "$WASM_TAGS" $BROWSER
GOOS=js GOARCH=wasm go fix -diff -tags "$WASM_TAGS" $BROWSER
# With GOOS in front go run would build staticcheck itself for the browser.
go run -exec 'env GOOS=js GOARCH=wasm' honnef.co/go/tools/cmd/staticcheck@latest -tags "$WASM_TAGS" $BROWSER

step "go fix -diff"
# stack/go.md: a rewrite to current idiom that is still pending is a red gate;
# make fmt applies it. The fixers are the pinned toolchain's, so this step is
# the one that goes red first when the machine runs a major the pin has not
# adopted.
go fix -diff ./...

step "staticcheck"
go run honnef.co/go/tools/cmd/staticcheck@latest ./...

step "govulncheck"
go run golang.org/x/vuln/cmd/govulncheck@latest ./...

step "go mod tidy -diff"
go mod tidy -diff

step "go.mod: the go line is the pin's major, and no toolchain line"
# VERSIONS.md pins Go 1.27.5 and says: set go 1.27 in go.mod, never a toolchain
# line — that line would pick the Go for every machine on GOTOOLCHAIN=auto
# (operations/ci.md). Pinned in the baseline's VERSIONS.md; update both together.
grep -qx 'go 1.27' go.mod || fail "go.mod does not say 'go 1.27' — VERSIONS.md pins Go 1.27.5"
! grep -q '^toolchain ' go.mod || fail "go.mod has a toolchain line — the pin is GOTOOLCHAIN's job, not go.mod's"

step "no CI workflow, no release workflow, no dependency bot"
# operations/ci.md: the gates run from the Makefile on the developer's machine, and
# nowhere else. A workflow here is a second gate list nobody keeps in sync.
[ ! -e .github/workflows ] || fail ".github/workflows exists — the gates run from the Makefile; delete it"
[ ! -e .github/dependabot.yml ] || fail ".github/dependabot.yml exists — dependencies move by hand; delete it"
# stack/makefile.md rule 1: git archive honours export-ignore and the go command
# does not, so make ci would test a tree go install never builds.
! grep -qs 'export-ignore' .gitattributes || fail ".gitattributes marks something export-ignore — make ci would skip it; remove the attribute"

step "Makefile: targets alphabetical, check the default"
# stack/makefile.md rule 3: you find a target by its name, not its place, so the
# Makefile names the default. Recipes are indented, so an unindented `name:` is a target.
TARGETS="$(grep -E '^[A-Za-z][A-Za-z0-9_-]*:' Makefile | cut -d: -f1)"
[ "$TARGETS" = "$(printf '%s\n' "$TARGETS" | LC_ALL=C sort)" ] \
    || fail "Makefile targets are not alphabetical — reorder them: $(printf '%s' "$TARGETS" | tr '\n' ' ')"
grep -q '^\.DEFAULT_GOAL = check$' Makefile || fail "Makefile does not name check as .DEFAULT_GOAL"

step "the brief: SPEC.md carries job, why, guardrails, and done means"
# The baseline's README.md *The task brief*: every project keeps its brief at the root,
# and every task's brief is a delta against it.
[ -f SPEC.md ] || fail "SPEC.md is missing — the project's brief lives at the repo root"
for f in Job Why Guardrails 'Done means'; do
    grep -Eq "\*\*$f:?\*\*|^ *[-*]? *$f:" SPEC.md || fail "SPEC.md has no **$f** or $f: line — spell the field one of those two ways"
done

step "tests (race, shuffled)"
go test -race -shuffle=on ./...

step "vendored htmx checksum"
if command -v sha256sum >/dev/null 2>&1; then
    echo "$HTMX_SHA256  web/static/js/htmx.min.js" | sha256sum -c -
else
    echo "$HTMX_SHA256  web/static/js/htmx.min.js" | shasum -a 256 -c -
fi

step "the WebAssembly client: pinned, sized, and two scripts"
# patterns/wasm-client.md. The module is committed (rule 2), so nothing here
# needs TinyGo: the Makefile's pin is VERSIONS.md's, the .build file records
# that pin, and the committed module is under the size the Makefile names.
grep -qx "TINYGO_VERSION = $TINYGO_VERSION" Makefile || fail "the Makefile's TINYGO_VERSION is not VERSIONS.md's $TINYGO_VERSION"
grep -qx "tinygo-version $TINYGO_VERSION" web/static/roommap.wasm.build \
    || fail "roommap.wasm was not built with TinyGo $TINYGO_VERSION — run make wasm"
grep -qx "tinygo-tags $WASM_TAGS" web/static/roommap.wasm.build \
    || fail "roommap.wasm was not built under the Makefile's WASM_TAGS — run make wasm"
# Both versions (rule 2): TinyGo runs wasm-opt on every wasm build, so the
# optimiser is named in the Makefile, checked by make wasm against the binary
# `tinygo env WASMOPT` names, and recorded beside the module.
WASMOPT_VERSION="$(sed -n 's/^WASMOPT_VERSION = //p' Makefile)"
[ -n "$WASMOPT_VERSION" ] || fail "the Makefile names no WASMOPT_VERSION"
grep -qx "wasm-opt-version $WASMOPT_VERSION" web/static/roommap.wasm.build \
    || fail "roommap.wasm was not built with wasm-opt $WASMOPT_VERSION — run make wasm"
grep -q 'tinygo env WASMOPT' Makefile || fail "make wasm does not check the wasm-opt that tinygo runs"
# The module closes its socket as its page is hidden, and reloads a page the
# browser brings back from its cache (The two scripts). No gate here drives a
# browser, so this holds the two listeners in the source the digest covers.
grep -q '"pagehide"' cmd/roommap/main.go || fail "the module does not close its socket on pagehide"
grep -q '"pageshow"' cmd/roommap/main.go || fail "the module does not reload on a persisted pageshow"
MAX="$(sed -n 's/^WASM_MAX_BYTES = //p' Makefile)"
SIZE="$(wc -c < web/static/roommap.wasm | tr -d ' ')"
[ -n "$MAX" ] && [ "$SIZE" -le "$MAX" ] || fail "roommap.wasm is $SIZE bytes, over WASM_MAX_BYTES ($MAX)"
# Under web/static/js: htmx, the unedited wasm_exec.js, one loader, nothing else.
[ "$(ls web/static/js | tr '\n' ' ')" = "htmx.min.js wasm_app.js wasm_exec.js " ] \
    || fail "web/static/js holds more than htmx and the module's two scripts: $(ls web/static/js | tr '\n' ' ')"
grep -q 'dataset.module' web/static/js/wasm_app.js || fail "the loader does not read data-module"
# The anti-pattern: 'unsafe-eval' would make the module load and allow eval too.
grep -qi "'unsafe-eval'\|'unsafe-inline'" internal/app/middleware.go && fail "the CSP carries a banned keyword"

step "the layout keeps every line htmx 4 needs"
# stack/html.md. Each line fails silently when it goes: htmx 4 boosts nothing
# without :inherited, swaps an error page over whatever asked without the
# hx-status lines (and takes its title), and a script in <body> runs again on
# every boosted swap.
L=web/templates/layout.html
for want in 'hx-boost:inherited="transition:true"' \
    'hx-status:422:inherited="push:false"' \
    "hx-status:4xx:inherited=\"swap:'none transition:false ignoreTitle:true' push:false\"" \
    "hx-status:5xx:inherited=\"swap:'none transition:false ignoreTitle:true' push:false\"" \
    '"includeIndicatorCSS":false' '"history":"reload"'; do
    grep -qF "$want" "$L" || fail "layout.html lost $want"
done
# Transitions run for boosted navigation alone (patterns/css-motion.md): turned
# on for every swap, htmx 4 wraps each empty 204 poll in one, and the reader's
# clicks land on nothing while it runs.
grep -q '"transitions"' "$L" && fail "view transitions are on for every swap"
sed -n '/<head>/,/<\/head>/p' "$L" | grep -q '<script src="/static/js/htmx.min.js?v={{version}}" defer></script>' \
    || fail "htmx is not loaded deferred from <head>"
grep -B1 '^</head>' "$L" | head -1 | grep -q 'htmx.min.js' \
    || fail "htmx is not last in <head>: a page's own head block goes before it (stack/htmx.md)"
sed -n '/<body/,/<\/body>/p' "$L" | grep -q '<script' && fail "a <script> sits in <body>, where every boosted swap runs it again"
grep -q 'noSwap' "$L" && fail "noSwap is read before hx-status, so a boosted error would push its URL"

step "a link to a file opts out of the boost"
# patterns/go-file-uploads.md, tier 1. Boosted, htmx parses the file as HTML
# and acts on any htmx attribute in it, so an uploaded file could post as the
# reader. Every file link says hx-boost="false"; none says download, which
# saves a lapsed session's sign-in page as the file.
BAD="$(grep -n 'href="/rooms/[^"]*/files/' web/templates/*.html \
    | grep -v -e 'hx-boost="false"' || true)"
[ -z "$BAD" ] || fail "a file link the boost would swap: $BAD"
! grep -n -E '<a [^>]*[[:space:]]download([[:space:]>=])' web/templates/*.html \
    || fail "a link carries download, which saves the sign-in page for a lapsed session"

step "css: type sizes track the reader's font-size setting"
# clamp()'s middle argument is the fluid one. Built from vw alone it ignores the
# reader's font-size setting and fails WCAG 1.4.4 — and the rem in the min and max
# hides that from a naive grep, so read field 3 specifically. Each clamp is one line.
BAD="$(grep -o 'font-size: *clamp([^)]*)' web/static/css/app.css | awk -F'[(,]' '$3 !~ /rem/')"
[ -z "$BAD" ] || fail "font-size clamp() without a rem term in its fluid middle: $BAD"
BAD="$(grep -o 'font-size: *[0-9.]*px' web/static/css/app.css || true)"
[ -z "$BAD" ] || fail "font-size in px ignores the reader's font-size setting: $BAD"

step "css: icon masks are well-formed data URIs"
# Both failure modes are silent in the stylesheet: an SVG without xmlns is an
# invalid image, which a mask renders fully transparent, and a raw # opens a URL
# fragment that truncates the shape.
BAD="$(grep -- '--icon:' web/static/css/app.css | grep -cv "xmlns='http://www.w3.org/2000/svg'" || true)"
[ "$BAD" = "0" ] || fail "$BAD icon data URI(s) without xmlns — the icon renders transparent"
BAD="$(grep -c -- "--icon:.*#" web/static/css/app.css || true)"
[ "$BAD" = "0" ] || fail "$BAD icon data URI(s) contain a # — it truncates the shape"

step "css: every icon a template asks for is defined"
# A misspelled icon class is silent in both files: the stylesheet keeps its
# shapes and the span renders as a solid 1em square.
for CLASS in $(grep -oh 'icon-[a-z][a-z-]*' web/templates/*.html | sort -u); do
    grep -q -- "\.$CLASS *{" web/static/css/app.css || fail "a template uses .$CLASS, which app.css does not define"
done

step "css: a list that drops its markers keeps its semantics"
# css-layout.md: Safari hands a marker-less list to VoiceOver as plain content,
# so "list, N items" is never announced. role="list" is the one sanctioned ARIA
# patch — and nothing in either file shows when it is missing.
for CLASS in $(awk '
    /^[[:space:]]*\.[a-z][a-z-]*[[:space:]]*\{/ { sel = $1; sub(/^\./, "", sel) }
    /list-style:[[:space:]]*none/ && sel != ""   { print sel }
' web/static/css/app.css | sort -u); do
    if grep -hE "class=\"[^\"]*\<$CLASS\>" web/templates/*.html | grep -qv 'role="list"'; then
        fail ".$CLASS drops its markers, but a template writes it without role=\"list\""
    fi
done

step "the adapter depends on the domain and nothing else of ours"
# patterns/go-ports-adapters.md: internal/chatapi is the only package that knows
# the server speaks HTTP. If it ever imports internal/app, the dependency
# direction has been inverted and the CLI drags the whole web application in.
DEPS="$(go list -deps ./internal/chatapi | grep baseline-reference | grep -v 'internal/chatapi$' || true)"
[ "$DEPS" = "github.com/andygeiss/baseline-reference/v6/internal/domain" ] \
    || fail "internal/chatapi depends on more than the domain: $DEPS"

step "the model adapter depends on the domain and nothing else of ours"
# patterns/go-llm-adapter.md: internal/anthropic is the only package that knows
# Anthropic's API. If it ever imports internal/app, the port has been inverted
# and the vendor's shape has reached the application.
DEPS="$(go list -deps ./internal/anthropic | grep baseline-reference | grep -v 'internal/anthropic$' || true)"
[ "$DEPS" = "github.com/andygeiss/baseline-reference/v6/internal/domain" ] \
    || fail "internal/anthropic depends on more than the domain: $DEPS"

step "no HTTP client skips certificate verification"
# patterns/go-http-client.md, tier 1: a certificate that fails to verify is the
# system working. Both adapters dial with a clone of the default transport; a
# test that wants TLS uses httptest's own client, never this switch.
BAD="$(grep -rln 'InsecureSkipVerify' --include='*.go' . || true)"
[ -z "$BAD" ] || fail "InsecureSkipVerify is set: $BAD"

step "the prompt lives in the domain, not in an adapter"
# One prompt, shared. An adapter carrying its own copy is two products that
# answer differently depending on a flag nobody connects to the symptom.
grep -q "SystemPrompt" internal/domain/assistant.go || fail "the system prompt is not in the domain"
for ADAPTER in internal/anthropic/anthropic.go internal/echo/echo.go; do
    grep -q "You are a participant" "$ADAPTER" && fail "$ADAPTER carries its own copy of the prompt"
done

step "every column naming a user says what happens when that user goes"
# patterns/go-data-deletion.md rule 2. A user column with no REFERENCES clause
# cascades from nothing: the delete succeeds, the rows stay, and every test is
# still green. The defect is an absence, so this gate looks for the absence
# rather than for a symptom.
MISSING="$(grep -hE '^[[:space:]]*(user_id|author_id|uploader_id)[[:space:]]+TEXT|ADD COLUMN[[:space:]]+(user_id|author_id|uploader_id)[[:space:]]+TEXT' \
    internal/store/migrations/*.sql | grep -v 'ON DELETE' || true)"
[ -z "$MISSING" ] || fail "a column names a user and says nothing about their deletion:$MISSING"

step "every child of users is indexed"
# Deleting a parent runs SELECT rowid FROM <child> WHERE <child key> = ? once
# per child table. Without an index that is a linear scan, once per table.
#
# Table and column together, not the column name alone: two tables share the
# name user_id, and indexing one of them would otherwise answer for both.
for PAIR in $(awk '
    /^CREATE TABLE/ { t = $3; sub(/\(.*/, "", t) }
    /^ALTER TABLE/  { t = $3 }
    /(user_id|author_id|uploader_id)[ \t]+TEXT/ {
        for (i = 1; i <= NF; i++)
            if ($i ~ /^(user_id|author_id|uploader_id)$/) print t "." $i
    }
' internal/store/migrations/*.sql | sort -u); do
    TBL="${PAIR%.*}"
    COL="${PAIR#*.}"
    grep -qE "CREATE (UNIQUE )?INDEX[[:space:]]+[a-z_]+[[:space:]]+ON[[:space:]]+$TBL[[:space:]]*\\($COL\\)" \
        internal/store/migrations/*.sql \
        || fail "$TBL.$COL is a child of users with no index: every account deletion scans $TBL"
done

step "the account delete is confirmed by the server, not by a dialog"
# patterns/go-data-deletion.md: hx-confirm is what the token revoke uses, and it
# is drawn by htmx -- so it is nothing at all with htmx switched off, and the
# server cannot check it. An irreversible action asks for something the server
# verifies: here the name retyped, and the password.
grep -q 'hx-confirm' web/templates/account-delete.html \
    && fail "the delete page leans on hx-confirm, which the server cannot check"
grep -q 'name="password"' web/templates/account-delete.html \
    || fail "the delete page does not ask for the password"
grep -q 'name="name"' web/templates/account-delete.html \
    || fail "the delete page does not ask for the account name to be retyped"

step "main waits for the work its handlers started"
# patterns/go-background-work.md. srv.Shutdown waits for in-flight requests, and
# a goroutine a handler started is not one — so the process exits mid-reply and
# logs nothing, because from the server's side the shutdown was clean.
#
# The three handler-side lines each have a test that fails without them, in
# internal/app/assistant_test.go. main does not: nothing here runs it, so the one
# rule no test reaches is gated at the source.
#
# Order, not only presence: waiting before the cancel holds the process for the
# whole budget instead of joining work that is already stopping.
awk '/err = g\.Wait\(\)/ { seen = 1 } /a\.Wait\(\)/ && seen { found = 1 } END { exit !found }' \
    cmd/server/main.go || fail "main does not wait for detached work after g.Wait()"

step "local HTTPS: the binary never serves TLS"
# patterns/local-https.md rule 1. The tempting fix for "install needs HTTPS" is a
# -tls-cert flag. It splits the server into two shapes, and the one nobody deploys
# is the one that gets tested. Caddy in front is the answer here and in production.
# Serving TLS is what is banned, not using it: an outbound client that pins its own
# roots is fine, so this looks for the serving calls rather than for crypto/tls.
BAD="$(grep -rln 'ListenAndServeTLS\|ServeTLS\|tls-cert\|tls-key' --include='*.go' . || true)"
[ -z "$BAD" ] || fail "the binary serves TLS: $BAD"

step "local HTTPS: Caddyfile.lan is the local artefact, not the deployment one"
# patterns/local-https.md rule 2. An edited copy of the deployment Caddyfile drifts
# from a template nothing rebuilds it from. Three markers make this the local file:
# its own authority, no :80 redirect listener, and a loopback upstream.
[ -f Caddyfile.lan ] || fail "Caddyfile.lan is missing, but the README opts this project in"
grep -q 'tls internal' Caddyfile.lan || fail "Caddyfile.lan does not use the local authority (tls internal)"
grep -q 'auto_https disable_redirects' Caddyfile.lan || fail "Caddyfile.lan would bind :80 to redirect to a port it does not serve"
grep -q 'reverse_proxy 127.0.0.1:8080' Caddyfile.lan || fail "Caddyfile.lan does not proxy to the app on loopback"

step "local HTTPS: nothing that ships reads Caddyfile.lan"
# patterns/local-https.md rule 3. A deployment that needs this file is a deployment
# doing something wrong, and an embedded copy would ship a developer's hostname.
BAD="$(grep -rln 'Caddyfile.lan' --include='*.go' . || true)"
[ -z "$BAD" ] || fail "Go code names Caddyfile.lan: $BAD"

step "local HTTPS: no certificate or key was ever committed"
# patterns/local-https.md rule 4. The authority stays on the machine that made it.
# A committed root key mints certificates every trusting device accepts.
BAD="$(git log --all --pretty=format: --name-only | sort -u | grep -E '\.(crt|key|pem|p12)$' || true)"
[ -z "$BAD" ] || fail "a certificate or key is in this repository's history: $BAD"

step "local HTTPS: the README says the project opts in"
# patterns/local-https.md rule 5. The feature is invisible until someone follows
# the steps, so the opt-in is written next to how to run the app.
grep -q 'opts into local HTTPS' README.md || fail "the README does not record the opt-in"

step "local HTTPS: the Caddyfile is valid"
# Read by Caddy rather than by eye. Caddy is a system binary, not a `go run` tool,
# so it is absent on plenty of machines that still need a green run — skipped there,
# and the five gates above still hold.
if command -v caddy >/dev/null 2>&1; then
    caddy validate --config Caddyfile.lan >/dev/null 2>&1 || fail "caddy validate rejects Caddyfile.lan"
else
    echo "   caddy is not installed here — the config is validated where it is"
fi

step "static build (CGO_ENABLED=0, trimpath)"
CGO_ENABLED=0 go build -trimpath -o "$WORKDIR/server" ./cmd/server
CGO_ENABLED=0 go build -trimpath -o "$WORKDIR/gochat" ./cmd/gochat

step "config: an invalid value is refused before anything is created"
# The baseline's go-config.md rule: parse and validate first, so a bad value
# costs one line on stderr instead of a half-started process. The database
# assertion is the part with teeth — it fails if validation drifts below the
# call to store.Open.
set +e
"$WORKDIR/server" -port 99999 -database-url "$WORKDIR/never.db" >"$WORKDIR/badcfg.log" 2>&1
CODE=$?
set -e
[ "$CODE" = "2" ] || fail "invalid port: exit $CODE, want 2"
grep -q "want a number from 0 to 65535" "$WORKDIR/badcfg.log" || fail "invalid port: no usable message"
[ ! -e "$WORKDIR/never.db" ] || fail "database created despite invalid config"

step "config: a stray argument is refused, and the flags after it are not ignored"
# go-config.md: flag stops at the first argument that is not a flag, so in
# "server prod -port 9000" the -port was never parsed. Started anyway, the
# server listens on the default port and says nothing.
set +e
"$WORKDIR/server" prod -port 9000 -database-url "$WORKDIR/never-stray.db" >"$WORKDIR/stray.log" 2>&1
CODE=$?
set -e
[ "$CODE" = "2" ] || fail "a stray argument: exit $CODE, want 2"
grep -q 'unexpected argument "prod"' "$WORKDIR/stray.log" || fail "a stray argument: no usable message: $(cat "$WORKDIR/stray.log")"
[ "$(wc -l < "$WORKDIR/stray.log" | tr -d ' ')" = "1" ] || fail "a stray argument is reported more than once: $(cat "$WORKDIR/stray.log")"
[ ! -e "$WORKDIR/never-stray.db" ] || fail "database created despite a stray argument"

step "config: -h names the environment and the credentials, not only the flags"
# go-config.md rule 5: -h is the whole contract, so a variable that appears in
# no flag's help text still has to be listed.
set +e
"$WORKDIR/server" -h >"$WORKDIR/help.txt" 2>&1
set -e
grep -q "ENV" "$WORKDIR/help.txt" || fail "-h does not name ENV"
grep -q "CREDENTIALS_DIRECTORY" "$WORKDIR/help.txt" || fail "-h does not name the credentials directory"
grep -q "invite_code" "$WORKDIR/help.txt" || fail "-h does not name the invite_code credential"

step "config: two settings that are one setting are checked as a pair"
# go-config.md rule 7: -assistant=anthropic and its credential are one setting
# in two halves. Rule 2 checks one field at a time and cannot see a pair, so
# half-configured the app would start fine and fail on the first mention —
# the worst place to find out.
set +e
"$WORKDIR/server" -assistant anthropic -database-url "$WORKDIR/never2.db" >"$WORKDIR/pair.log" 2>&1
CODE=$?
set -e
[ "$CODE" = "2" ] || fail "assistant without a key: exit $CODE, want 2"
# STYLE.md: name the fix, not just the fault — both ways out are in the line.
grep -q "anthropic_key" "$WORKDIR/pair.log" || fail "the error does not name the file to write"
grep -q "assistant=echo" "$WORKDIR/pair.log" || fail "the error does not name the other way out"
[ ! -e "$WORKDIR/never2.db" ] || fail "database created despite a half-configured pair"

# The other half of the pair: a key with no adapter to use it. Its own
# directory — the boot below needs a credentials directory holding the invite
# code and nothing else, and this rule is strict on purpose.
mkdir -p "$WORKDIR/creds-pair"
printf 'sk-test\n' > "$WORKDIR/creds-pair/anthropic_key"
set +e
CREDENTIALS_DIRECTORY="$WORKDIR/creds-pair" "$WORKDIR/server" -assistant echo \
    -database-url "$WORKDIR/never3.db" >"$WORKDIR/pair2.log" 2>&1
CODE=$?
set -e
[ "$CODE" = "2" ] || fail "a key with -assistant=echo: exit $CODE, want 2"
grep -q "assistant=anthropic" "$WORKDIR/pair2.log" || fail "the error does not name the fix"

step "config: an unknown time zone is refused at boot, not at the first page"
# time.LoadLocation runs once, in parseConfig. A name nobody has heard of is a
# line on stderr, not a nil location found weeks later by the one reader who
# looked at a timestamp (patterns/time-and-dates.md).
set +e
"$WORKDIR/server" -timezone Mars/Olympus -database-url "$WORKDIR/never-tz.db" \
    >"$WORKDIR/tz.log" 2>&1
CODE=$?
set -e
[ "$CODE" = "2" ] || fail "an unknown zone: exit $CODE, want 2"
grep -q "Europe/Berlin" "$WORKDIR/tz.log" || fail "the error does not show what a zone name looks like"
[ ! -e "$WORKDIR/never-tz.db" ] || fail "database created despite an unknown zone"

step "config: how mail goes out is checked as one setting, not four"
# Each of these starts fine and fails at the one moment somebody needed it — a
# person who cannot sign in asking for a link (patterns/go-config.md rule 7).
set +e
"$WORKDIR/server" -mailer smtp -database-url "$WORKDIR/never-mail.db" \
    >"$WORKDIR/mail1.log" 2>&1
CODE=$?
set -e
[ "$CODE" = "2" ] || fail "smtp with no relay: exit $CODE, want 2"
grep -q "smtp-addr" "$WORKDIR/mail1.log" || fail "the error does not name the flag to set"
grep -q "mailer=log" "$WORKDIR/mail1.log" || fail "the error does not name the other way out"

set +e
ENV=prod BASE_URL=https://chat.example.com "$WORKDIR/server" -mailer log -database-url "$WORKDIR/never-mail2.db" \
    >"$WORKDIR/mail2.log" 2>&1
CODE=$?
set -e
# logmail writes the whole message, reset link and all, to the log. That is what
# makes it useful on a laptop and unacceptable where the log is not one person's.
[ "$CODE" = "2" ] || fail "the logging mailer in production: exit $CODE, want 2"
grep -q "mailer=smtp" "$WORKDIR/mail2.log" || fail "the error does not name the fix"
[ ! -e "$WORKDIR/never-mail.db" ] || fail "database created despite a half-configured mailer"

step "config: ENV=prod without BASE_URL is refused"
# The fallback is the listener's own address, and a deployment sits behind a
# proxy: every emailed link would point at 127.0.0.1 (patterns/go-config.md
# rule 8). The mailer here is complete, so BASE_URL is the only thing missing.
set +e
ENV=prod BASE_URL= "$WORKDIR/server" -mailer smtp -smtp-addr mail.example.com:587 -smtp-from chat@example.com \
    -database-url "$WORKDIR/never-base.db" >"$WORKDIR/base.log" 2>&1
CODE=$?
set -e
[ "$CODE" = "2" ] || fail "ENV=prod with no BASE_URL: exit $CODE, want 2"
grep -q "BASE_URL" "$WORKDIR/base.log" || fail "the error does not name BASE_URL: $(cat "$WORKDIR/base.log")"
[ ! -e "$WORKDIR/never-base.db" ] || fail "database created despite no BASE_URL"

step "config: ENV=prod with an http BASE_URL is refused"
# A deployment's public origin is the proxy's TLS listener; an http one mails
# every reset link in the clear (patterns/go-config.md rule 8). The mailer here
# is complete, so the scheme is the only thing wrong.
set +e
ENV=prod BASE_URL=http://chat.example.com "$WORKDIR/server" -mailer smtp -smtp-addr mail.example.com:587 -smtp-from chat@example.com \
    -database-url "$WORKDIR/never-http.db" >"$WORKDIR/http.log" 2>&1
CODE=$?
set -e
[ "$CODE" = "2" ] || fail "ENV=prod with an http BASE_URL: exit $CODE, want 2"
grep -q "want https" "$WORKDIR/http.log" || fail "the error does not ask for https: $(cat "$WORKDIR/http.log")"
[ ! -e "$WORKDIR/never-http.db" ] || fail "database created despite an http BASE_URL"

step "smoke: test ports are free"
# Without this, a leftover server from an earlier run answers every gate below
# and the gauntlet passes on the wrong binary.
for P in "$PORT" "$OPS_PORT"; do
    if curl -s -o /dev/null --max-time 2 "localhost:$P/"; then
        fail "something is already listening on :$P — stop it, or set PORT/OPS_PORT"
    fi
done

step "smoke: booting server on :$PORT (ops :$OPS_PORT)"
# The secret arrives as a file in a directory the deployment names — never as a
# flag, which shows up in ps, and never as an environment variable, which every
# child process inherits (patterns/go-config.md).
mkdir -p "$WORKDIR/creds"
printf '%s\n' "$INVITE" > "$WORKDIR/creds/invite_code"
# Four snapshots from days long gone, for the pruning check further down.
for day in 2026-01-01 2026-01-02 2026-01-03 2026-01-04; do
    : > "$WORKDIR/snapshot-$day.db"
done
# -timezone is a named zone on purpose: a minimal container has no
# /usr/share/zoneinfo, so booting with one is what proves the database is inside
# the binary (patterns/time-and-dates.md).
CREDENTIALS_DIRECTORY="$WORKDIR/creds" \
    "$WORKDIR/server" -port "$PORT" -ops-port "$OPS_PORT" -database-url "$WORKDIR/app.db" \
    -timezone Europe/Berlin \
    >"$WORKDIR/server.log" 2>&1 &
SERVER_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
    curl -fsS "localhost:$OPS_PORT/healthz" >/dev/null 2>&1 && break
    sleep 0.3
done

step "smoke: health endpoint reports ok"
curl -fsS "localhost:$OPS_PORT/healthz" | grep -q '"status":"ok"' || fail "healthz"

step "smoke: sign-in page with CSP header"
curl -fsS -D "$WORKDIR/headers" "localhost:$PORT/login" | grep -q "Sign in" || fail "login body"
# img-src must keep data:, or the browser blocks every mask icon in app.css.
# base-uri and form-action have no default-src fallback, so dropping either is
# silent: the page keeps working and the protection is simply gone.
# script-src adds 'wasm-unsafe-eval' for the room map's module and nothing else
# (patterns/security-headers.md).
grep -qi "content-security-policy: default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'" \
    "$WORKDIR/headers" || fail "CSP header"
grep -qi "strict-transport-security" "$WORKDIR/headers" || fail "HSTS header"
grep -qi "x-content-type-options: nosniff" "$WORKDIR/headers" || fail "nosniff header"
grep -qi "referrer-policy: same-origin" "$WORKDIR/headers" || fail "Referrer-Policy header"

step "smoke: install manifest linked, served as application/manifest+json"
curl -fsS "localhost:$PORT/login" | grep -q 'rel="manifest"' || fail "manifest not linked from layout"
curl -fsS -D "$WORKDIR/mheaders" "localhost:$PORT/static/manifest.webmanifest" \
    | grep -q '"start_url": "/"' || fail "manifest body"
# Go's built-in mime table has no .webmanifest entry and the Unix mime files it
# merges vary by host: this gate proves main.go's AddExtensionType is doing it.
grep -qi "content-type: application/manifest+json" "$WORKDIR/mheaders" || fail "manifest content-type"

step "smoke: install icons served"
for ICON in icon-192.png icon-512.png icon-512-maskable.png apple-touch-icon.png; do
    curl -fsS -o /dev/null "localhost:$PORT/static/$ICON" || fail "icon missing: $ICON"
done

step "smoke: static directory URLs are 404, not a browsable index"
CODE="$(curl -s -o /dev/null -w '%{http_code}' "localhost:$PORT/static/css/")"
[ "$CODE" = "404" ] || fail "a static directory URL answered $CODE, want 404"

step "smoke: signed out, every private route sends you to the sign-in page"
for PATH_ in / /rooms /rooms/general /profile; do
    CODE="$(curl -s -o /dev/null -w '%{http_code}' "localhost:$PORT$PATH_")"
    [ "$CODE" = "303" ] || fail "GET $PATH_ signed out: got $CODE, want 303"
done

step "smoke: registration needs the invite code from the credential file"
CODE="$(curl -s -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/register" \
    -d "name=Mallory&password=correct-horse&invite=guess")"
[ "$CODE" = "422" ] || fail "a wrong invite code: got $CODE, want 422"

step "smoke: the invite code never reaches the logs"
# The Config allowlist is what keeps it out: LogValue names every safe field and
# omits this one, so adding a secret to the struct does not add it to the log.
grep -q "$INVITE" "$WORKDIR/server.log" && fail "the invite code was written to the log"
grep -q "registration_gated=true" "$WORKDIR/server.log" || fail "the boot log does not record that registration is gated"

step "smoke: registering with the right code signs you in"
CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/register" \
    -d "name=Ada&password=correct-horse&invite=$INVITE")"
[ "$CODE" = "303" ] || fail "registering: got $CODE, want 303"

step "smoke: the session cookie carries its flags"
# scs defaults HttpOnly to true and SameSite to Lax, but Secure to false. This
# binary speaks plain HTTP behind a TLS proxy, so Secure follows ENV and is off in
# this dev run. Only the two unconditional flags are gated: demanding Secure here
# would pin a production-only setting, and this run over loopback cannot tell the
# difference anyway — curl returns a Secure cookie to localhost either way.
grep -q "session" "$JAR" || fail "no session cookie was set"
curl -s -D "$WORKDIR/cookieheaders" -c "$JAR" -b "$JAR" -o /dev/null "localhost:$PORT/rooms"
FLAGS="$(grep -i '^set-cookie: session' "$WORKDIR/cookieheaders" || true)"
if [ -n "$FLAGS" ]; then
    echo "$FLAGS" | grep -qi "HttpOnly" || fail "the session cookie is not HttpOnly"
    echo "$FLAGS" | grep -qi "SameSite=Lax" || fail "the session cookie is not SameSite=Lax"
fi

step "smoke: signing in again renews the session token"
# Without RenewToken a token an attacker planted before the login still works
# after it.
BEFORE="$(awk '/session/ {print $7}' "$JAR" | tail -1)"
curl -s -c "$JAR" -b "$JAR" -o /dev/null -X POST "localhost:$PORT/logout"
curl -s -c "$JAR" -b "$JAR" -o /dev/null -X POST "localhost:$PORT/login" \
    -d "name=Ada&password=correct-horse"
AFTER="$(awk '/session/ {print $7}' "$JAR" | tail -1)"
[ -n "$BEFORE" ] && [ -n "$AFTER" ] || fail "no session token to compare"
[ "$BEFORE" != "$AFTER" ] || fail "the session token survived the login"

step "smoke: a request in flight across a logout does not bring the session back"
# patterns/go-auth-sessions.md: scs commits every session a request loaded when
# its handler returns. A request that is still reading its body when the logout
# lands would write the logged-out session back, and whoever held the cookie —
# its owner or a thief — would be signed in again. The store refuses that
# commit. A person of her own, from an address of her own, so the buckets and
# the jar above are left alone.
SLOWJAR="$WORKDIR/cookies-slow"
curl -s -c "$SLOWJAR" -b "$SLOWJAR" -o /dev/null -X POST "localhost:$PORT/register" \
    -H 'X-Forwarded-For: 198.51.100.15' -d "name=Slowpoke&password=correct-horse&invite=$INVITE"
SLOWTOKEN="$(awk '/session/ {print $7}' "$SLOWJAR" | tail -1)"
[ -n "$SLOWTOKEN" ] || fail "no session to test a logout with"
# -T - streams the body as it arrives: the handler is inside ParseForm for a second.
( printf 'name='; sleep 1; printf 'Slow Room' ) | curl -s -o /dev/null -T - -X POST \
    -H 'Content-Type: application/x-www-form-urlencoded' -H "Cookie: session=$SLOWTOKEN" \
    "localhost:$PORT/rooms" &
SLOWPID=$!
sleep 0.4
curl -s -o /dev/null -H "Cookie: session=$SLOWTOKEN" -X POST "localhost:$PORT/logout"
CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: session=$SLOWTOKEN" "localhost:$PORT/rooms")"
[ "$CODE" = "303" ] || fail "the logout did not sign the cookie out: got $CODE"
wait "$SLOWPID"
CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: session=$SLOWTOKEN" "localhost:$PORT/rooms")"
[ "$CODE" = "303" ] || fail "the slow request saved the logged-out session again: the old cookie got $CODE, want 303"

step "smoke: a wrong password and an unknown name answer the same way"
curl -s -o "$WORKDIR/wrongpw.html" -X POST "localhost:$PORT/login" \
    -d "name=Ada&password=wrong-horse"
curl -s -o "$WORKDIR/nouser.html" -X POST "localhost:$PORT/login" \
    -d "name=Nobody&password=correct-horse"
for F in "$WORKDIR/wrongpw.html" "$WORKDIR/nouser.html"; do
    grep -q "We do not know that name and password." "$F" \
        || fail "$(basename "$F") does not carry the shared message"
done

step "smoke: repeated sign-in attempts are rate limited"
# The bucket holds five, then refills one every three seconds. Nothing else is
# limited — the polling route is hit by every open tab on a timer.
LIMITED=""
for _ in 1 2 3 4 5 6 7 8; do
    CODE="$(curl -s -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/login" \
        -H 'X-Forwarded-For: 203.0.113.9' -d "name=Ada&password=wrong-horse")"
    [ "$CODE" = "429" ] && LIMITED="yes" && break
done
[ -n "$LIMITED" ] || fail "eight bad sign-in attempts were never rate limited"
curl -s -D "$WORKDIR/limited" -o /dev/null -X POST "localhost:$PORT/login" \
    -H 'X-Forwarded-For: 203.0.113.9' -d "name=Ada&password=wrong-horse"
grep -qi "retry-after" "$WORKDIR/limited" || fail "a 429 without Retry-After says nothing about when to return"

step "smoke: creating a room, and the dialog that offers it"
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/rooms.html" "localhost:$PORT/rooms"
grep -q 'command="show-modal"' "$WORKDIR/rooms.html" || fail "no invoker button opens the new-room dialog"
grep -q '<dialog id="new-room"' "$WORKDIR/rooms.html" || fail "no dialog to open"
# stack/html.md asks for a full-page fallback beside the dialog, for a browser
# that does not know invoker commands.
curl -fsS -c "$JAR" -b "$JAR" -o /dev/null "localhost:$PORT/rooms/new" || fail "the dialog has no full-page fallback"
CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/rooms" -d "name=General Chat")"
[ "$CODE" = "303" ] || fail "creating a room: got $CODE, want 303"
# With a room, the empty state's link is gone: the fallback must still be there.
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/rooms.html" "localhost:$PORT/rooms"
grep -q 'href="/rooms/new"' "$WORKDIR/rooms.html" || fail "with rooms, nothing links to the new-room page"

step "smoke: the bottom bar marks where you are"
# Colour alone would not reach a screen reader (patterns/css-layout.md).
grep -q 'href="/rooms" aria-current="page"' "$WORKDIR/rooms.html" || fail "the bar does not mark the current section"
curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/profile" | grep -q 'href="/profile" aria-current="page"' \
    || fail "the profile page does not mark its own section"

step "smoke: a room slugging to a route is refused"
CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/rooms" -d "name=New")"
[ "$CODE" = "422" ] || fail "a room named New: got $CODE, want 422 (it would shadow /rooms/new)"

step "smoke: plain form flow (post a message -> 303 -> the room)"
CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' \
    -X POST "localhost:$PORT/rooms/general-chat/messages" -d "body=hello from a form")"
[ "$CODE" = "303" ] || fail "plain post: got $CODE, want 303"
curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/rooms/general-chat" | grep -q "hello from a form" \
    || fail "the posted message is not in the room"

step "smoke: the room map is a page that is a program"
# patterns/wasm-client.md. The room links to it unboosted, its two scripts are
# deferred in <head> before htmx, and the canvas names the module.
curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/rooms/general-chat" \
    | grep -q 'href="/rooms/general-chat/map" hx-boost="false"' || fail "the room does not link to its map, unboosted"
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/map.html" "localhost:$PORT/rooms/general-chat/map"
# Leaving needs nothing: the module stops itself once its canvas is swapped
# out, and Back or Forward is a full load under "history":"reload" (checked on
# the layout above). So the links out keep the boost.
sed -n '/<\/head>/,$p' "$WORKDIR/map.html" | grep -o '<a [^>]*>' > "$WORKDIR/map.links"
[ -s "$WORKDIR/map.links" ] || fail "the map page has no links"
grep -q 'hx-boost="false"' "$WORKDIR/map.links" && fail "a link out of the map opts out of the boost"
# htmx stays last in <head> (stack/htmx.md): the page's own scripts come first.
sed -n '/<head>/,/<\/head>/p' "$WORKDIR/map.html" | grep -v '^[[:space:]]*$' | tail -2 | head -1 | grep -q 'htmx.min.js' \
    || fail "htmx is not last in the map's <head>"
sed -n '/<head>/,/<\/head>/p' "$WORKDIR/map.html" | grep -q '<script src="/static/js/wasm_exec.js?v=[^"]*" defer></script>' \
    || fail "wasm_exec.js is not loaded deferred from the map's <head>"
sed -n '/<head>/,/<\/head>/p' "$WORKDIR/map.html" | grep -q '<script src="/static/js/wasm_app.js?v=[^"]*" defer></script>' \
    || fail "wasm_app.js is not loaded deferred from the map's <head>"
MODULE="$(sed -n 's|.*data-module="\([^"]*\)".*|\1|p' "$WORKDIR/map.html" | head -1)"
[ -n "$MODULE" ] || fail "the map page names no module"
# instantiateStreaming refuses any other type.
curl -fsS -D "$WORKDIR/wasm.head" -o "$WORKDIR/served.wasm" "localhost:$PORT$MODULE"
grep -qi '^content-type: *application/wasm' "$WORKDIR/wasm.head" || fail "the module is not served as application/wasm"
cmp -s "$WORKDIR/served.wasm" web/static/roommap.wasm || fail "the served module is not the committed one"

step "smoke: the socket checks Origin itself, and acts only for a cookie"
# patterns/wasm-client.md rules 5 and 6. The CSRF middleware lets every GET by,
# so these refusals are the handshake's own.
socket() { # $1 cookie jar or "", $2 room, then extra curl arguments
    J="$1"; R="$2"; shift 2
    curl -s -o /dev/null -w '%{http_code}' --max-time 2 ${J:+-b "$J"} \
        -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
        -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "$@" "localhost:$PORT/ws?room=$R" || true
}
SELF="Origin: http://localhost:$PORT"
[ "$(socket "$JAR" general-chat -H 'Origin: https://evil.example')" = "403" ] || fail "/ws let another site's page open the socket"
[ "$(socket "$JAR" general-chat)" = "403" ] || fail "/ws opened with no Origin at all"
[ "$(socket "" general-chat -H "$SELF")" = "401" ] || fail "/ws opened with no cookie"
[ "$(socket "$JAR" no-such-room -H "$SELF")" = "404" ] || fail "/ws opened for a room no form made"
[ "$(socket "$JAR" general-chat -H "$SELF")" = "101" ] || fail "/ws refused the page's own origin with a cookie"

step "smoke: htmx post returns the chat region, not a page"
FRAGMENT="$(curl -fsS -c "$JAR" -b "$JAR" -X POST "localhost:$PORT/rooms/general-chat/messages" \
    -H 'HX-Request: true' -H 'HX-Request-Type: partial' -d "body=hello from htmx")"
echo "$FRAGMENT" | grep -q 'id="chat"' || fail "fragment missing the chat region"
echo "$FRAGMENT" | grep -q '<html' && fail "fragment is a full page"

step "smoke: the poll answers 204 when there is nothing new"
# htmx does not swap a 204, so the poller keeps the cursor it has. This is the
# quiet case, and it is most of them.
LATEST="$(curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/rooms/general-chat" \
    | sed -n 's|.*messages?since=\([0-9]*\).*|\1|p' | head -1)"
[ -n "$LATEST" ] || fail "the room page carries no cursor"
CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' -H 'HX-Request: true' -H 'HX-Request-Type: partial' \
    "localhost:$PORT/rooms/general-chat/messages?since=$LATEST")"
[ "$CODE" = "204" ] || fail "a current cursor: got $CODE, want 204"

step "smoke: the poll brings back what is new, and moves the cursor on"
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/poll.html" -H 'HX-Request: true' -H 'HX-Request-Type: partial' \
    "localhost:$PORT/rooms/general-chat/messages?since=0"
grep -q "hello from a form" "$WORKDIR/poll.html" || fail "the poll missed a message"
grep -q 'id="poll"' "$WORKDIR/poll.html" || fail "the poll answer carries no new poller, so polling would stop"
grep -q "since=$LATEST" "$WORKDIR/poll.html" || fail "the poll did not move the cursor on"

step "smoke: the polling route is htmx-only"
# It is an optimization of "reload the page", not a feature of its own, so a
# plain reader is sent to the page rather than handed a fragment.
CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' \
    "localhost:$PORT/rooms/general-chat/messages?since=0")"
[ "$CODE" = "303" ] || fail "the poll route without htmx: got $CODE, want 303"

step "smoke: a boosted post takes the plain form's 303"
# A boosted form sends HX-Request: true as well, but its answer replaces the
# body, so it gets the redirect, never the chat fragment.
CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' \
    -X POST "localhost:$PORT/rooms/general-chat/messages" \
    -H 'HX-Request: true' -H 'HX-Boosted: true' -H 'HX-Request-Type: full' -d "body=hello boosted")"
[ "$CODE" = "303" ] || fail "a boosted post: got $CODE, want 303"

step "smoke: an empty message is refused with 422 and a message"
# 422 is the one error status the layout lets htmx swap (its hx-status:422
# line), so this code is what makes the form show its errors in a browser.
CODE="$(curl -s -c "$JAR" -b "$JAR" -o "$WORKDIR/invalid.html" -w '%{http_code}' \
    -X POST "localhost:$PORT/rooms/general-chat/messages" -H 'HX-Request: true' -H 'HX-Request-Type: partial' -d "body=%20%20")"
[ "$CODE" = "422" ] || fail "an empty message: got $CODE, want 422"
# A picture on its own is a message, so the words name both ways to send one.
grep -q "Write something, or attach a file" "$WORKDIR/invalid.html" || fail "422 without a message"
# go-forms-validation.md: adjacent is enough for the eye and nothing for a
# screen reader, so the failing control points at the message it just grew.
grep -q 'aria-invalid="true"' "$WORKDIR/invalid.html" || fail "422 without aria-invalid on the field"
grep -q 'aria-describedby="body-error"' "$WORKDIR/invalid.html" || fail "422 without aria-describedby on the field"
grep -q 'id="body-error"' "$WORKDIR/invalid.html" || fail "aria-describedby points at no element"
# Both appear only when the error does — a permanently invalid field says nothing.
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/valid.html" "localhost:$PORT/rooms/general-chat"
grep -q 'aria-invalid' "$WORKDIR/valid.html" && fail "aria-invalid on a form with no error"
grep -q 'role="list"' "$WORKDIR/valid.html" || fail "the rendered list lost its role=\"list\""

step "smoke: a message is text, never markup"
# The whole product is user-written text on a shared page, so this is the gate
# that matters most.
curl -s -c "$JAR" -b "$JAR" -o /dev/null -X POST "localhost:$PORT/rooms/general-chat/messages" \
    --data-urlencode 'body=<script>alert("xss")</script>'
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/escaped.html" "localhost:$PORT/rooms/general-chat"
grep -q '<script>alert' "$WORKDIR/escaped.html" && fail "a message reached the page as live markup"
grep -q '&lt;script&gt;' "$WORKDIR/escaped.html" || fail "the message was not escaped into text"

step "smoke: an upload is stored as what its bytes are, not what it claims"
# A document that can carry script, named .png and declared image/png. Neither
# the name nor the declaration is consulted (patterns/go-file-uploads.md).
printf '<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"></svg>' > "$WORKDIR/avatar.png"
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/lied.html" -H 'HX-Request: true' -H 'HX-Request-Type: partial' \
    -F 'body=totally a picture' \
    -F "file=@$WORKDIR/avatar.png;type=image/png;filename=avatar.png" \
    "localhost:$PORT/rooms/general-chat/messages"
FILE_URL="$(sed -n 's|.*href="\(/rooms/general-chat/files/[^"/]*\)".*|\1|p' "$WORKDIR/lied.html" | head -1)"
[ -n "$FILE_URL" ] || fail "the uploaded file is not linked from the room"
curl -fsS -c "$JAR" -b "$JAR" -D "$WORKDIR/file.head" -o /dev/null "localhost:$PORT$FILE_URL"
grep -qi '^content-type: *image/' "$WORKDIR/file.head" && fail "an SVG came back as an image"
grep -qi '^content-type:.*\(svg\|html\)' "$WORKDIR/file.head" && fail "an SVG came back as a document"
# Anything the app does not render in its own pages downloads instead of opening.
grep -qi '^content-disposition: *attachment' "$WORKDIR/file.head" \
    || fail "a file the app does not render inline is not sent as an attachment"
# Never stored: Back after signing out must not show it from the cache.
grep -qi '^cache-control: *no-store' "$WORKDIR/file.head" \
    || fail "the download may be stored by the browser: $(grep -i '^cache-control' "$WORKDIR/file.head")"
# nosniff is what makes the stored type binding rather than a hint.
grep -qi '^x-content-type-options: *nosniff' "$WORKDIR/file.head" \
    || fail "the download is served without nosniff"

step "smoke: a picture round-trips byte for byte"
# The usual way to lose the first 512 bytes is to sniff them off a stream and
# store what is left, so the whole file is compared.
# Well over 512 bytes, which is how much the sniff reads.
printf '\211PNG\r\n\032\n' > "$WORKDIR/real.png"
head -c 4096 /dev/urandom >> "$WORKDIR/real.png"
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/png.html" -H 'HX-Request: true' -H 'HX-Request-Type: partial' \
    -F 'body=' -F "file=@$WORKDIR/real.png;type=application/octet-stream;filename=shot.png" \
    "localhost:$PORT/rooms/general-chat/messages"
PNG_URL="$(sed -n 's|.*<img src="\([^"]*\)".*|\1|p' "$WORKDIR/png.html" | head -1)"
[ -n "$PNG_URL" ] || fail "the picture is not rendered in the room"
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/back.png" "localhost:$PORT$PNG_URL"
cmp -s "$WORKDIR/real.png" "$WORKDIR/back.png" || fail "the picture did not survive the round trip"

step "smoke: a long room pages backwards, and the two cursors stay apart"
i=1
while [ "$i" -le 55 ]; do
    curl -s -c "$JAR" -b "$JAR" -o /dev/null -X POST \
        "localhost:$PORT/rooms/general-chat/messages" --data-urlencode "body=line $i"
    i=$((i + 1))
done
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/long.html" "localhost:$PORT/rooms/general-chat"
grep -q 'older?before=' "$WORKDIR/long.html" || fail "a long room offers no way back through it"
# One cursor walks forward at the arrival end, one backward at the far end.
# Sharing a name is how they answer each other's questions (patterns/htmx-lists.md).
grep -q 'messages?since=' "$WORKDIR/long.html" || fail "the poller's cursor is gone"
grep -q 'older?since=' "$WORKDIR/long.html" && fail "the two cursors have swapped names"
grep -q '>line 1<' "$WORKDIR/long.html" && fail "the whole room came back at once — nothing is paged"
BEFORE="$(sed -n 's|.*older?before=\([0-9]*\).*|\1|p' "$WORKDIR/long.html" | head -1)"
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/older.html" -H 'HX-Request: true' -H 'HX-Request-Type: partial' \
    "localhost:$PORT/rooms/general-chat/older?before=$BEFORE"
grep -q '<html' "$WORKDIR/older.html" && fail "the older fragment is a whole page"
grep -q '>line 1<' "$WORKDIR/older.html" || fail "paging back did not reach the older messages"
# The same URL without htmx is a whole page, which is what makes it linkable.
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/older-page.html" \
    "localhost:$PORT/rooms/general-chat/older?before=$BEFORE"
grep -q '<!doctype html>' "$WORKDIR/older-page.html" || fail "a plain click on Show older got a fragment"

step "smoke: every time on a page is machine-readable and names its zone"
grep -q '<time datetime="' "$WORKDIR/long.html" || fail "the room carries no machine-readable time"
# "+0000 UTC" is what {{.CreatedAt}} prints. Finding it means a time.Time
# reached a template (patterns/time-and-dates.md).
grep -q '+0000 UTC' "$WORKDIR/long.html" && fail "a raw time.Time reached a template"
# The zone the deployment named, with its abbreviation, because "11:14" is a
# different moment for every reader. This also proves tzdata is in the binary.
grep -qE 'CES?T' "$WORKDIR/long.html" || fail "the rendered time does not name the configured zone"

step "smoke: the assistant answers a mention, and stays out of the way otherwise"
# The whole loop with no key and no model: -assistant=echo is the default, so
# an empty environment exercises mention -> port -> adapter -> storage -> the
# page (patterns/go-llm-adapter.md rule 10).
curl -fsS -c "$JAR" -b "$JAR" -o /dev/null -X POST \
    "localhost:$PORT/rooms/general-chat/messages" -d "body=quiet+line+nobody+asked+about"
# Half a second before reading, because proving a negative against detached work
# means giving it a chance to be wrong. The mention below is the positive
# control: if the reply path were broken outright, that gate fails instead.
sleep 0.5
curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/quiet.html" "localhost:$PORT/rooms/general-chat"
grep -q "echo:" "$WORKDIR/quiet.html" && fail "the assistant answered a message that did not mention it"

curl -fsS -c "$JAR" -b "$JAR" -o /dev/null -X POST \
    "localhost:$PORT/rooms/general-chat/messages" -d "body=%40assistant+are+you+there%3F"
# The POST no longer waits for the model, so the room is read again until the
# answer arrives — which is what a reader's poll does for them.
#
# A retry loop rather than a wait on the app's counter, and that is the price of
# testing from outside the process: `go test` gets App.Wait, a shell gets a
# bounded retry. Bounded, so a reply that never comes fails this gate rather
# than hanging it (patterns/go-background-work.md).
TRIES=0
until grep -q "echo:" "$WORKDIR/mention.html" 2>/dev/null; do
    TRIES=$((TRIES + 1))
    [ "$TRIES" -lt 100 ] || fail "the assistant did not answer a mention within 10s"
    sleep 0.1
    curl -fsS -c "$JAR" -b "$JAR" -o "$WORKDIR/mention.html" "localhost:$PORT/rooms/general-chat"
done
# It posts as a user like anybody else, so the join that reads a room resolves
# its name — migration 0002 seeds that row.
grep -q "Assistant" "$WORKDIR/mention.html" || fail "the reply is not attributed to the assistant"
# The required step stands on its own: the person's message is in the room
# whatever the model did.
grep -q "are you there" "$WORKDIR/mention.html" || fail "the mention itself is missing from the room"

step "smoke: making a machine token takes the password, not only the session"
# patterns/go-auth-sessions.md, Machine tokens rule 3: a token outlives the
# session that made it, so a browser found unlocked must not be enough to leave
# with one. Its own client IP: the route checks a password, so it is limited
# like the login.
for FORM in "label=verify.sh" "label=verify.sh&password=not-the-password"; do
    CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/profile/tokens" \
        -H 'X-Forwarded-For: 198.51.100.20' -d "$FORM")"
    [ "$CODE" = "422" ] || fail "a token asked for with '$FORM': got $CODE, want 422"
done
curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/profile" | grep -q 'action="/profile/tokens/' \
    && fail "a token was made without the password"

step "smoke: a machine token's secret is in the answer that made it, and nowhere after"
# patterns/go-auth-sessions.md, Machine tokens rule 3. A redirect would have to
# carry the secret to the next page in the session, and the session is a row in
# the database. So the POST answers 200 with the page, the secret on it.
CODE="$(curl -s -c "$JAR" -b "$JAR" -D "$WORKDIR/token.head" -o "$WORKDIR/token.html" -w '%{http_code}' \
    -X POST "localhost:$PORT/profile/tokens" \
    -H 'X-Forwarded-For: 198.51.100.20' -d "label=verify.sh&password=correct-horse")"
[ "$CODE" = "200" ] || fail "making a token with the password: got $CODE, want 200"
SECRET="$(grep -o 'gochat_[A-Za-z0-9_-]*' "$WORKDIR/token.html" | head -1)"
[ -n "$SECRET" ] || fail "the answer to making a token showed no secret"
# The browser never stores that answer, or Back would show the secret again
# with no request made.
grep -qi '^cache-control: *no-store' "$WORKDIR/token.head" \
    || fail "the answer that carries the secret may be stored by the browser"
# Shown once: nothing carried it to the next page, and the server kept only its
# hash — neither the database nor its write-ahead log holds the secret.
curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/profile" | grep -q "$SECRET" \
    && fail "the token secret is on the page after the answer: something stored it"
for F in "$WORKDIR/app.db" "$WORKDIR/app.db-wal"; do
    if [ -e "$F" ] && grep -aq "$SECRET" "$F"; then
        fail "$(basename "$F") holds the token's secret"
    fi
done

step "smoke: a machine token signs a program in"
# No cookie at all: the token is the only credential.
CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $SECRET" "localhost:$PORT/rooms")"
[ "$CODE" = "200" ] || fail "a machine token: got $CODE, want 200"
CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer gochat_nothing" "localhost:$PORT/rooms")"
[ "$CODE" = "401" ] || fail "a bad token: got $CODE, want 401 (a program cannot read a login page)"

step "smoke: the JSON surface needs a token, and says so in JSON"
# /api is its own surface: a program cannot read a sign-in page, and a 303 to
# one would look like success to anything checking only the status.
curl -s -o "$WORKDIR/api401.json" -D "$WORKDIR/api401.head" -w '%{http_code}' \
    "localhost:$PORT/api/rooms" > "$WORKDIR/api401.code"
[ "$(cat "$WORKDIR/api401.code")" = "401" ] || fail "GET /api/rooms with no token: want 401"
grep -qi "content-type: application/json" "$WORKDIR/api401.head" || fail "/api answered in something other than JSON"
grep -q '"error"' "$WORKDIR/api401.json" || fail "a 401 from /api with no reason in it"

step "smoke: the command-line client talks to the server"
printf '%s\n' "$SECRET" > "$WORKDIR/token"
export GOCHAT_ADDR="http://localhost:$PORT"
export GOCHAT_TOKEN_FILE="$WORKDIR/token"
[ "$("$WORKDIR/gochat" whoami)" = "Ada" ] || fail "gochat whoami did not name the token's owner"
"$WORKDIR/gochat" rooms | grep -q "^general-chat	General Chat$" || fail "gochat rooms did not list the room"
SEQ="$("$WORKDIR/gochat" post general-chat "hello from the command line")"
[ -n "$SEQ" ] || fail "gochat post printed no cursor for a script to carry on from"
"$WORKDIR/gochat" read -json general-chat | grep -q '"body":"hello from the command line"' \
    || fail "gochat read -json did not bring the message back"
# stdout is data and stderr is everything else, so the cursor must not be in
# the pipe: `gochat read | wc -l` counts messages, never notes.
"$WORKDIR/gochat" read general-chat 2>/dev/null | grep -q "next cursor" \
    && fail "the cursor was written to stdout, where the data goes"
# The message the browser posted and the one the CLI posted are the same room.
curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/rooms/general-chat" \
    | grep -q "hello from the command line" || fail "the CLI's message is not on the page"

step "smoke: the client reads a message from a pipe"
echo "piped in" | "$WORKDIR/gochat" post general-chat - >/dev/null || fail "gochat post could not read stdin"
"$WORKDIR/gochat" read -json general-chat | grep -q '"body":"piped in"' || fail "the piped message did not arrive"

step "smoke: the client's exit codes"
set +e
"$WORKDIR/gochat" dance >/dev/null 2>&1; CODE=$?
set -e
[ "$CODE" = "2" ] || fail "an unknown command exited $CODE, want 2"
set +e
GOCHAT_TOKEN_FILE="" GOCHAT_TOKEN="gochat_nope" "$WORKDIR/gochat" rooms >/dev/null 2>&1; CODE=$?
set -e
[ "$CODE" = "1" ] || fail "a refused token exited $CODE, want 1"

step "smoke: the client refuses an argument it would have ignored"
# patterns/go-cli.md: flag stops at the first argument, so the -json after it
# was never parsed and the command printed the other format with exit 0.
set +e
"$WORKDIR/gochat" rooms extra -json >"$WORKDIR/stray.out" 2>/dev/null; CODE=$?
set -e
[ "$CODE" = "2" ] || fail "'gochat rooms extra -json' exited $CODE, want 2"
[ -s "$WORKDIR/stray.out" ] && fail "'gochat rooms extra -json' printed the rooms anyway"

step "smoke: the client's errors carry nothing the server wrote, and no URL"
# patterns/go-http-client.md and go-errors-logging.md, Never log: stderr is
# somebody's log. The server's refusal of an empty message names the rule in
# its own words; the tool prints the status and the rule in the tool's.
set +e
"$WORKDIR/gochat" post general-chat "   " >/dev/null 2>"$WORKDIR/refused.err"; CODE=$?
set -e
[ "$CODE" = "1" ] || fail "a refused message exited $CODE, want 1"
grep -q 'status 422' "$WORKDIR/refused.err" || fail "the refusal does not name the status: $(cat "$WORKDIR/refused.err")"
grep -q 'A message is 1 to' "$WORKDIR/refused.err" || fail "the refusal does not say what a message may be"
grep -q 'Write something' "$WORKDIR/refused.err" && fail "the server's own words reached stderr: $(cat "$WORKDIR/refused.err")"
# A port nothing listens on: the type of what went wrong is printed and none of
# its text, which can quote the URL and whatever the peer sent. The host is the
# address the person configured; the path and the query are what was sent.
set +e
GOCHAT_ADDR="http://127.0.0.1:1" "$WORKDIR/gochat" read -since 7 general-chat >/dev/null 2>"$WORKDIR/refused.err"; CODE=$?
set -e
[ "$CODE" = "1" ] || fail "an unreachable server exited $CODE, want 1"
grep -qF 'GET 127.0.0.1:1: no usable answer (*net.OpError)' "$WORKDIR/refused.err" \
    || fail "the error does not name the host and the type of what went wrong: $(cat "$WORKDIR/refused.err")"
grep -q 'connection refused\|dial tcp' "$WORKDIR/refused.err" && fail "the transport error's text reached stderr: $(cat "$WORKDIR/refused.err")"
grep -q 'since=\|/api/\|general-chat' "$WORKDIR/refused.err" && fail "the URL reached stderr: $(cat "$WORKDIR/refused.err")"
# An address that does not parse, pasted with a space after it: building the
# request fails with an error that quotes the whole URL, a password in it
# included. The tool says what is wrong and prints none of it.
set +e
GOCHAT_ADDR="http://ada:hunter2@127.0.0.1:1 " "$WORKDIR/gochat" read -since 7 general-chat >/dev/null 2>"$WORKDIR/refused.err"; CODE=$?
set -e
[ "$CODE" != "0" ] || fail "an address that does not parse exited 0"
grep -q 'the base URL does not parse' "$WORKDIR/refused.err" || fail "the error does not say the address is wrong: $(cat "$WORKDIR/refused.err")"
grep -q 'hunter2\|127\.0\.0\.1\|since=\|/api/\|general-chat' "$WORKDIR/refused.err" && fail "the address reached stderr: $(cat "$WORKDIR/refused.err")"

step "smoke: a token file with a second line is refused before anything is sent"
# patterns/go-cli.md: net/http refuses that header on every request, and says
# which header, not which file.
printf '%s\n%s\n' "$SECRET" "gochat_pasted_twice" > "$WORKDIR/token-two-lines"
set +e
GOCHAT_TOKEN_FILE="$WORKDIR/token-two-lines" "$WORKDIR/gochat" whoami >/dev/null 2>"$WORKDIR/token.err"; CODE=$?
set -e
[ "$CODE" = "2" ] || fail "a two-line token file exited $CODE, want 2"
grep -q 'control character' "$WORKDIR/token.err" || fail "the refusal does not say what is wrong: $(cat "$WORKDIR/token.err")"
grep -q "$SECRET\|gochat_pasted_twice" "$WORKDIR/token.err" && fail "the refusal prints the token"

step "smoke: a token from the environment is trimmed and checked like one from a file"
# patterns/go-cli.md, Config precedence: both sources reach one trim and one
# check. A variable set from a file can carry the file's line break along; a
# second line in it is refused, as it is in a file.
NL='
'
[ "$(GOCHAT_TOKEN_FILE="" GOCHAT_TOKEN="$SECRET$NL" "$WORKDIR/gochat" whoami 2>"$WORKDIR/token.err")" = "Ada" ] \
    || fail "a token variable ending in a line break did not sign in: $(cat "$WORKDIR/token.err")"
set +e
GOCHAT_TOKEN_FILE="" GOCHAT_TOKEN="$SECRET${NL}gochat_pasted_twice" "$WORKDIR/gochat" whoami >/dev/null 2>"$WORKDIR/token.err"; CODE=$?
set -e
[ "$CODE" = "2" ] || fail "a two-line token variable exited $CODE, want 2"
grep -q 'control character' "$WORKDIR/token.err" || fail "the refusal does not say what is wrong: $(cat "$WORKDIR/token.err")"
grep -q "$SECRET\|gochat_pasted_twice" "$WORKDIR/token.err" && fail "the refusal prints the token"

step "smoke: an empty token is refused before anything is sent"
# patterns/go-cli.md, Config precedence: sent as no token, it reads as "not
# signed in", and the reader looks at the server instead of the file.
: > "$WORKDIR/token-empty"
set +e
GOCHAT_TOKEN_FILE="$WORKDIR/token-empty" "$WORKDIR/gochat" whoami >/dev/null 2>"$WORKDIR/token.err"; CODE=$?
set -e
[ "$CODE" = "2" ] || fail "an empty token file exited $CODE, want 2"
grep -q "no token in token file" "$WORKDIR/token.err" || fail "the refusal does not name the source: $(cat "$WORKDIR/token.err")"
grep -q -- "-token-file or GOCHAT_TOKEN_FILE" "$WORKDIR/token.err" || fail "the refusal does not name the fix: $(cat "$WORKDIR/token.err")"
unset GOCHAT_ADDR GOCHAT_TOKEN_FILE

step "smoke: another signed-in user cannot revoke your token"
# patterns/go-authorization.md: the actor is in the WHERE clause, so guessing
# somebody else's token id revokes nothing. Both halves are already tested in Go
# — the store against real SQLite, the handler against the real routes over
# fakes — and this is the one place they run together, through the real binary
# against the real database.
TOKEN_ID="$(curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/profile" \
    | sed -n 's|.*action="/profile/tokens/\([^/]*\)/delete".*|\1|p' | head -1)"
[ -n "$TOKEN_ID" ] || fail "no token id on the profile page"
JAR2="$WORKDIR/cookies-intruder"
# Its own client IP: the auth limiter is per-IP, and this gate is about who owns
# the row, not about how often anybody may ask.
CODE="$(curl -s -c "$JAR2" -b "$JAR2" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/register" \
    -H 'X-Forwarded-For: 198.51.100.7' -d "name=Intruder&password=correct-horse&invite=$INVITE")"
[ "$CODE" = "303" ] || fail "the second user could not register: got $CODE, want 303"
CODE="$(curl -s -c "$JAR2" -b "$JAR2" -o /dev/null -w '%{http_code}' \
    -X POST "localhost:$PORT/profile/tokens/$TOKEN_ID/delete")"
# The same answer an already-revoked token gets: somebody else's row and a row
# that never existed are indistinguishable from outside.
[ "$CODE" = "303" ] || fail "the intruder's revoke answered $CODE, want the ordinary 303"
CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $SECRET" "localhost:$PORT/rooms")"
[ "$CODE" = "200" ] || fail "the token answered $CODE after somebody else tried to revoke it — the WHERE clause has lost its user_id"

step "smoke: revoking a token stops it"
TOKEN_ID="$(curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/profile" \
    | sed -n 's|.*action="/profile/tokens/\([^/]*\)/delete".*|\1|p' | head -1)"
[ -n "$TOKEN_ID" ] || fail "no token id on the profile page"
curl -s -c "$JAR" -b "$JAR" -o /dev/null -X POST "localhost:$PORT/profile/tokens/$TOKEN_ID/delete"
CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $SECRET" "localhost:$PORT/rooms")"
[ "$CODE" = "401" ] || fail "a revoked token still answers $CODE — revocation is a DELETE, not a flag"

step "smoke: a reset link is delivered, works once, and ends the other sessions"
# The whole loop with no relay and no account anywhere: -mailer=log is the
# default, so an empty environment exercises request -> outbox -> ticker ->
# adapter -> the link (patterns/go-email.md). It runs against the second user,
# so the browser every gate above uses keeps its session.
curl -fsS -c "$JAR2" -b "$JAR2" -o /dev/null -X POST "localhost:$PORT/profile/email" \
    -H 'X-Forwarded-For: 198.51.100.24' -d "email=intruder@example.com&password=correct-horse"
# This account also holds a machine token, made under the password the reset is
# about to replace. The step after this one reads what became of it.
CODE="$(curl -s -c "$JAR2" -b "$JAR2" -o "$WORKDIR/token-before-reset.html" -w '%{http_code}' \
    -X POST "localhost:$PORT/profile/tokens" \
    -H 'X-Forwarded-For: 198.51.100.23' -d "label=before-the-reset&password=correct-horse")"
[ "$CODE" = "200" ] || fail "the second user making a token: got $CODE, want 200"
OLDSECRET="$(grep -o 'gochat_[A-Za-z0-9_-]*' "$WORKDIR/token-before-reset.html" | head -1)"
[ -n "$OLDSECRET" ] || fail "the answer to the second user's token showed no secret"
CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $OLDSECRET" "localhost:$PORT/rooms")"
[ "$CODE" = "200" ] || fail "the second user's token before the reset: got $CODE, want 200"
JAR3="$WORKDIR/cookies-reset"
# Host is whatever the client sent. A link built from it mails a working token
# to whoever asked for one — the tier-1 rule this gate exists for.
# Asked for twice: the second link is the one used below, and the first is the
# link that was issued before that reset and must be dead after it.
for _ in 1 2; do
    CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/reset" \
        -H 'Host: evil.example' -H 'X-Forwarded-For: 198.51.100.8' -d "name=Intruder")"
    [ "$CODE" = "303" ] || fail "asking for a reset link: got $CODE, want 303"
done

# The ticker drains the outbox every five seconds.
LINK=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    sed -n 's|.*\(http://[^ "\\]*reset/confirm?t=[A-Za-z0-9_-]*\).*|\1|p' \
        "$WORKDIR/server.log" > "$WORKDIR/reset-links"
    [ "$(wc -l < "$WORKDIR/reset-links")" -ge 2 ] && break
    sleep 1
done
[ "$(wc -l < "$WORKDIR/reset-links")" -eq 2 ] || fail "two reset links were asked for, and $(wc -l < "$WORKDIR/reset-links") arrived within ten seconds"
OLDER_LINK="$(sed -n 1p "$WORKDIR/reset-links")"
LINK="$(sed -n 2p "$WORKDIR/reset-links")"
[ "$OLDER_LINK" != "$LINK" ] || fail "the two reset links are the same link"
echo "$LINK" | grep -q "evil.example" && fail "the link was built from the Host header"
echo "$LINK" | grep -q "127.0.0.1:$PORT" || fail "the link was not built from the configured base URL"

TOKEN="${LINK##*t=}"
# Three requests from the session this reset is about to end, each with its body
# held open across it: the server has loaded the account's row and is inside
# ParseForm for two seconds. They carry the old password, and the step after
# this one reads their answers. An address each, since each checks a password.
HELDSESSION="$(awk '/session/ {print $7}' "$JAR2" | tail -1)"
[ -n "$HELDSESSION" ] || fail "no session to hold a request open with"
( printf 'label=held-open&password='; sleep 2; printf 'correct-horse' ) | curl -s -o /dev/null \
    -w '%{http_code}' -T - -X POST -H 'Content-Type: application/x-www-form-urlencoded' \
    -H "Cookie: session=$HELDSESSION" -H 'X-Forwarded-For: 198.51.100.21' \
    "localhost:$PORT/profile/tokens" > "$WORKDIR/held-token.code" &
HELDTOKENPID=$!
( printf 'name=Intruder&password='; sleep 2; printf 'correct-horse' ) | curl -s -o /dev/null \
    -w '%{http_code}' -T - -X POST -H 'Content-Type: application/x-www-form-urlencoded' \
    -H "Cookie: session=$HELDSESSION" -H 'X-Forwarded-For: 198.51.100.22' \
    "localhost:$PORT/account/delete" > "$WORKDIR/held-delete.code" &
HELDDELETEPID=$!
# A third sets the address a reset link is mailed to. Signed in when its headers
# arrive, finished after the reset has replaced the password it carries, it
# would point the next link at whoever the reset locks out.
( printf 'email=elsewhere%%40example.net&password='; sleep 2; printf 'correct-horse' ) | curl -s -o /dev/null \
    -w '%{http_code}' -T - -X POST -H 'Content-Type: application/x-www-form-urlencoded' \
    -H "Cookie: session=$HELDSESSION" -H 'X-Forwarded-For: 198.51.100.25' \
    "localhost:$PORT/profile/email" > "$WORKDIR/held-email.code" &
HELDEMAILPID=$!
sleep 0.4
# Its own client IP throughout: the reset endpoints are rate limited per address
# like every other way in, and this gate is about the link, not about how often
# anybody may ask for one.
CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' -X POST \
    "localhost:$PORT/reset/confirm" -H 'X-Forwarded-For: 198.51.100.8' \
    -d "token=$TOKEN" --data-urlencode "password=a whole new password")"
[ "$CODE" = "303" ] || fail "using the link: got $CODE, want 303"
CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' "localhost:$PORT/rooms")"
[ "$CODE" = "200" ] || fail "the reset did not sign the person in: got $CODE"

# The point of resetting a password somebody else may know.
CODE="$(curl -s -c "$JAR2" -b "$JAR2" -o /dev/null -w '%{http_code}' "localhost:$PORT/rooms")"
[ "$CODE" = "303" ] || fail "the session on the other machine survived the reset: got $CODE"

# Single use: the link is spent in the transaction that writes the new hash.
CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' -X POST \
    "localhost:$PORT/reset/confirm" -H 'X-Forwarded-For: 198.51.100.8' \
    -d "token=$TOKEN" --data-urlencode "password=another new one")"
[ "$CODE" = "422" ] || fail "the link worked a second time: got $CODE, want 422"

# And so is every other link that user had (patterns/go-auth-sessions.md,
# Password reset). The older one is still in an inbox somewhere; used now, it
# would set the password after the reset that was meant to lock its holder out.
CODE="$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    "localhost:$PORT/reset/confirm" -H 'X-Forwarded-For: 198.51.100.8' \
    -d "token=${OLDER_LINK##*t=}" --data-urlencode "password=the older link's password")"
[ "$CODE" = "422" ] || fail "a link issued before the reset still set the password: got $CODE, want 422"
CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' "localhost:$PORT/rooms")"
[ "$CODE" = "200" ] || fail "the older link ended the session the reset started: got $CODE, want 200"

step "smoke: a password reset deletes the user's machine tokens"
# patterns/go-auth-sessions.md, Machine tokens rule 5. The token was made under
# the password the reset replaced, and whoever knew that password may hold it:
# the reset's transaction deletes it with the links.
CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $OLDSECRET" "localhost:$PORT/rooms")"
[ "$CODE" = "401" ] || fail "a token made before the reset still answers $CODE, want 401"

step "smoke: a token creation, an account delete and an address write held open across the reset change no row"
# patterns/go-auth-sessions.md rule 1: every statement a password allowed names
# the password counter its request loaded, and no row changed is a refusal. Both
# requests passed the sign-in check before the reset and checked the old
# password against the row they had loaded; by user id alone the first left
# with a token made after the reset that deletes them, and the second erased
# the account the reset was made to keep.
wait "$HELDTOKENPID" || fail "the held-open token request did not finish"
wait "$HELDDELETEPID" || fail "the held-open delete request did not finish"
CODE="$(cat "$WORKDIR/held-token.code")"
[ "$CODE" = "422" ] || fail "a token creation held open across a reset answered $CODE, want 422"
CODE="$(cat "$WORKDIR/held-delete.code")"
[ "$CODE" = "422" ] || fail "an account delete held open across a reset answered $CODE, want 422"
curl -fsS -c "$JAR3" -b "$JAR3" "localhost:$PORT/profile" > "$WORKDIR/held-profile.html" \
    || fail "the account a held-open delete named is gone"
grep -q 'action="/profile/tokens/' "$WORKDIR/held-profile.html" \
    && fail "a token was made with a password that had been reset"
# The address write checks the password too, and names the counter like the
# other two: the address is where the next reset link goes.
wait "$HELDEMAILPID" || fail "the held-open address request did not finish"
CODE="$(cat "$WORKDIR/held-email.code")"
[ "$CODE" = "422" ] || fail "an address write held open across a reset answered $CODE, want 422"
grep -q 'value="intruder@example.com"' "$WORKDIR/held-profile.html" \
    || fail "a request held open across the reset changed the address a reset link is mailed to"

step "smoke: asking for a reset says the same thing whoever asks"
# Three requests the server knows three different things about, and one answer.
# Anything that varied would make this form a way to ask which accounts exist.
for NAME in Intruder "Nobody At All" Ada; do
    curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}\n' -X POST "localhost:$PORT/reset" \
        -H 'X-Forwarded-For: 198.51.100.9' --data-urlencode "name=$NAME"
done > "$WORKDIR/reset-codes"
sort -u "$WORKDIR/reset-codes" > "$WORKDIR/reset-codes-unique"
[ "$(wc -l < "$WORKDIR/reset-codes-unique")" -eq 1 ] \
    || fail "the answer changes with who is asking: $(tr '\n' ' ' < "$WORKDIR/reset-codes")"
grep -q '^303$' "$WORKDIR/reset-codes-unique" || fail "asking for a link does not answer 303"

step "smoke: deleting an account takes the person with it"
# patterns/go-data-deletion.md, end to end through the real binary against the
# real database. The Intruder is the account this run is finished with.
#
# Neither half of the confirmation is enough on its own.
#
# The form checks a password, so it sits behind the login's limiter, in the
# login's bucket. These three come from an address of their own, as a person's
# would: from this machine's they would find the bucket the steps above emptied.
DELETER='X-Forwarded-For: 198.51.100.12'
CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/account/delete" \
    -H "$DELETER" -d "name=Intruder" --data-urlencode "password=not the password")"
[ "$CODE" = "422" ] || fail "deleting with the wrong password answered $CODE, want 422"
CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/account/delete" \
    -H "$DELETER" -d "name=Somebody Else" --data-urlencode "password=a whole new password")"
[ "$CODE" = "422" ] || fail "deleting with the wrong name answered $CODE, want 422"
CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' "localhost:$PORT/rooms")"
[ "$CODE" = "200" ] || fail "two refused deletes signed the person out: got $CODE"

# Guessing the password here is limited like guessing it at the sign-in page: a
# session found unlocked is not a way to find out the password at full speed.
LIMITED=""
for _ in 1 2 3 4 5 6 7 8; do
    CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/account/delete" \
        -H 'X-Forwarded-For: 198.51.100.13' -d "name=Intruder" --data-urlencode "password=guess")"
    [ "$CODE" = "429" ] && LIMITED="yes" && break
done
[ -n "$LIMITED" ] || fail "eight wrong passwords on the delete form were never rate limited"

CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/account/delete" \
    -H "$DELETER" -d "name=Intruder" --data-urlencode "password=a whole new password")"
[ "$CODE" = "303" ] || fail "deleting the account answered $CODE, want 303"

# No cascade reaches a session row: it is keyed by token and its payload is
# opaque to SQL. What ends this one is authenticate resolving the credential to
# a row that is not there any more.
CODE="$(curl -s -c "$JAR3" -b "$JAR3" -o /dev/null -w '%{http_code}' "localhost:$PORT/rooms")"
[ "$CODE" = "303" ] || fail "the deleted account's cookie still opens a page: got $CODE"

# The name comes free, which is only true of a row that is gone rather than
# hidden behind a flag.
CODE="$(curl -s -c "$WORKDIR/cookies-again" -b "$WORKDIR/cookies-again" -o /dev/null -w '%{http_code}' \
    -X POST "localhost:$PORT/register" -H 'X-Forwarded-For: 198.51.100.11' \
    -d "name=Intruder&password=correct-horse&invite=$INVITE")"
[ "$CODE" = "303" ] || fail "the name did not come free after the delete: got $CODE"

step "smoke: cross-site POST rejected (CSRF)"
CODE="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' -X POST "localhost:$PORT/rooms" \
    -H 'Sec-Fetch-Site: cross-site' -d "name=Nope")"
[ "$CODE" = "403" ] || fail "CSRF: got $CODE, want 403"

step "smoke: the backup snapshot is written and opens"
# patterns/go-sqlite.md: this app's answer to "if the server disappears right
# now, what have you lost?" is "up to a day", so it writes a consistent copy
# beside the database at boot and once a day after.
# The dates sort as text, so the last name is the one this boot wrote.
SNAPSHOT="$(ls "$WORKDIR"/snapshot-*.db 2>/dev/null | tail -1)"
[ -n "$SNAPSHOT" ] || fail "no snapshot was written at boot"
case "$SNAPSHOT" in
    */snapshot-2026-01-*) fail "no snapshot was written at boot: only the planted ones are there" ;;
esac
# A snapshot that cannot be read is not a backup. VACUUM INTO writes a whole
# database, so sqlite's own header is what proves it.
head -c 15 "$SNAPSHOT" | grep -q "SQLite format 3" || fail "the snapshot is not a SQLite database"

step "smoke: old snapshots are pruned to the three the README names"
# patterns/go-data-deletion.md: each snapshot holds everyone deleted since it
# was written, so the ticker that writes one deletes the rest. Four were planted
# before boot; the newest two of them and today's are what may be left.
KEPT="$(ls "$WORKDIR"/snapshot-*.db | wc -l | tr -d ' ')"
[ "$KEPT" = "3" ] || fail "$KEPT snapshots beside the database, want 3"
[ ! -e "$WORKDIR/snapshot-2026-01-01.db" ] && [ ! -e "$WORKDIR/snapshot-2026-01-02.db" ] \
    || fail "the oldest snapshots were not the ones removed"

step "smoke: state survives restart"
# A fresh message rather than one from the top of this run: the room pages, so
# an early message is behind a "Show older" control by now and its absence from
# the first screen would say nothing about what survived.
curl -s -c "$JAR" -b "$JAR" -o /dev/null -X POST "localhost:$PORT/rooms/general-chat/messages" \
    --data-urlencode "body=written just before the restart"
kill -TERM "$SERVER_PID" && wait "$SERVER_PID" 2>/dev/null || true
CREDENTIALS_DIRECTORY="$WORKDIR/creds" \
    "$WORKDIR/server" -port "$PORT" -ops-port "$OPS_PORT" -database-url "$WORKDIR/app.db" \
    -timezone Europe/Berlin \
    >>"$WORKDIR/server.log" 2>&1 &
SERVER_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
    curl -fsS "localhost:$OPS_PORT/healthz" >/dev/null 2>&1 && break
    sleep 0.3
done
# The session outlives the restart too: it lives in SQLite, not in memory.
curl -fsS -c "$JAR" -b "$JAR" "localhost:$PORT/rooms/general-chat" \
    | grep -q "written just before the restart" \
    || fail "the conversation was lost after the restart"

step "smoke: graceful shutdown closes an open socket with 1001"
# patterns/wasm-client.md rule 8: srv.Shutdown does not track a hijacked
# connection, so the app closes each socket itself and waits for it.
curl -s -o /dev/null --max-time 30 -b "$JAR" -H "Origin: http://localhost:$PORT" \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
    -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "localhost:$PORT/ws?room=general-chat" &
HOLD_PID=$!
OPENED=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(grep -c 'socket opened' "$WORKDIR/server.log")" -gt "$(grep -c 'socket closed' "$WORKDIR/server.log")" ] && OPENED=yes && break
    sleep 0.2
done
[ -n "$OPENED" ] || fail "the socket held for the shutdown never opened"
kill -TERM "$SERVER_PID"
wait "$SERVER_PID" || fail "server exited non-zero on SIGTERM"
SERVER_PID=""
kill "$HOLD_PID" 2>/dev/null || true
grep -q "shutting down" "$WORKDIR/server.log" || fail "no graceful shutdown log line"
tail -n 20 "$WORKDIR/server.log" | grep 'socket closed' | grep -q 'code=1001' \
    || fail "the open socket was not closed with 1001 on shutdown"

printf '\nAll gates passed.\n'
