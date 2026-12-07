# baseline-reference

Reference implementation and **reproducible acceptance test** of the
[engineering baseline](https://github.com/andygeiss/baseline): **Go Chat**, a
mobile-first chat app with a command-line client, built strictly per the
baseline's `project-types/web-application.md` and `project-types/cli-tool.md`.

Two binaries, one module. The server renders HTML for people and JSON for
programs; `gochat` is the program.

- **[SPEC.md](SPEC.md)** — what this test is: the brief (job, why, guardrails, done
  means), the task, the pinned baseline commit, the acceptance criteria, and the protocol
  for reproducing the test from scratch.
- **[verify.sh](verify.sh)** — the mechanical acceptance run: every gate from the
  baseline plus a live smoke test of both built binaries. `./verify.sh` must exit 0.
- **[DESIGN.md](DESIGN.md)** — the design system: theme values and component
  inventory, lockstep with `web/static/css/app.css`.
- **[GLOSSARY.md](GLOSSARY.md)** — the words this project owns: one per concept,
  the runners-up under _Avoid_.

## Stack

Go 1.27 (stdlib `net/http`, `html/template`, `log/slog`, `encoding/json/v2`) · htmx
4.0.2 (vendored, SHA-256 checked by verify.sh — the only script on every page but the
room map) · one WebAssembly module, the room map, built by TinyGo 0.45.0 and talking
over a hand-written RFC 6455 socket (`patterns/wasm-client.md`) · pure CSS (cascade
layers, mobile-first grid layout, oklch, media-query dark mode, motion-as-feedback with
view transitions on boosted navigation, system font stack, mask icons, a fixed bottom bar, one
`<dialog>`) · SQLite (`modernc.org/sqlite`, WAL, single-writer pool, attachments as
`BLOB`s) · sessions (`alexedwards/scs/v2` over a hand-written two-pool store) · argon2id
(`golang.org/x/crypto`) · per-IP rate limiting (`golang.org/x/time`) · mail over stdlib
`net/smtp`, or a log adapter that needs nothing · the time zone database embedded with
`time/tzdata` · installable (web app manifest + four icons, no service worker) · single
static binaries with all assets embedded.

Every dependency is on the approved list in the baseline's `stack/go.md`, used the
way that list prescribes, so none needs a justification here.

The five UI icons are CSS masks. Their path data comes from
[Lucide](https://lucide.dev), which ships under the ISC license, with the parts it
inherits from Feather under MIT.

## Run

```sh
make run                       # http://localhost:8080, ops on localhost:6060
make test                      # inner loop: race + shuffle, as check runs it
make check                     # default target: every gate, against the working tree
make ci                        # the same gates against the commit — before a push
make build                     # both binaries into bin/
make lan                       # https://<your-mac>.local:8443 for a phone (see below)
make wasm                      # rebuild the room map's module — needs TinyGo 0.45.0
./verify.sh                    # full acceptance gauntlet
```

Open the app, make an account, make a room, say something. Then make a token on
the **You** page and talk to the same rooms from a terminal:

```sh
go install github.com/andygeiss/baseline-reference/v6/cmd/gochat@latest   # Go 1.27.4 or later

echo "$TOKEN" > ~/.config/gochat/token
export GOCHAT_ADDR=http://localhost:8080 GOCHAT_TOKEN_FILE=~/.config/gochat/token

gochat rooms                        # slug and name, one room per line
gochat post general "ship it"         # prints the new cursor
git log --oneline -5 | gochat post general -
gochat read -json general             # one JSON object per line
watch -n3 gochat read general         # a live tail, composed rather than built in
```

`make run` sources a `.env` when one is present (`stack/makefile.md` rule 6). This
app needs no secret to start, so the file is optional here and gitignored; `make
check` and `make test` ignore it on purpose, because a gate must not depend on one
machine.

Attach a file to a message and it comes back through a handler, never a file server:
the type is whatever the bytes turn out to be, and only the pictures this app renders
are shown in the page — everything else downloads. Press **Show older** at the top of
a long room to walk backwards through it.

To try a password reset, put an address on the **You** page and ask for a link. With
no relay configured the default mailer writes the whole message to the log, so the
link is in `make run`'s output within five seconds. That adapter is refused when
`ENV=prod`, because a log is not an inbox. `ENV=prod` also needs `BASE_URL`, and an
`https://` one: the fallback, the listener's own address, is no public origin behind a
proxy, and an `http://` origin would mail every link in the clear.

Configuration: `HOST`, `PORT`, `OPS_PORT`, `DATABASE_URL`, `LOG_LEVEL`, `BASE_URL`,
`TIMEZONE`, `MAILER`, and the three `SMTP_*` settings are flags with env-var defaults
(the flag wins); `ENV` is read from the environment only; the registration invite code
and the SMTP password are read from files in `$CREDENTIALS_DIRECTORY`. `server -h`
prints the whole contract, including the environment-only variables and the
credentials. The `Config` struct and its parser live in `cmd/server/config.go`,
validated before anything binds a port or opens a file — `patterns/go-config.md`.
`BASE_URL` is the one an emailed link is built from, and it is never taken from the
request.

### Reaching it from a phone

**This project opts into local HTTPS** (`patterns/local-https.md`). It is installable,
and a browser only offers install over HTTPS. Install is therefore the one feature
here that a phone cannot try over a plain LAN address, however correct the manifest
is — and it is the only secure-context feature this app has.

```sh
make run    # the app, on 127.0.0.1:8080
make lan    # in a second shell: Caddy on https://<your-mac>.local:8443
```

Caddy is a system binary rather than a `go run` tool, so install it first
(`brew install caddy`) — `make lan` is the one target here that needs something the
Go toolchain does not bring. The operations repository pins the version; this
repository deliberately does not pin a second one.

Then trust Caddy's root on the device — the three iOS steps, including the
**Certificate Trust Settings** toggle people miss, are in the pattern. `sudo caddy
trust` does the same for this machine's own browser.

The binary is untouched by any of it: it speaks plain HTTP on loopback, and Caddy in
front terminates TLS — the same shape as production, on a different machine.
`Caddyfile.lan` is a separate artefact from the deployment Caddyfile, which this
repository does not have at all (see the *Never deployed* waiver below): a `.local`
name, a local authority, and a loopback upstream. Nothing here reaches a server, and
the root certificate it generates is never committed.

## Two surfaces, on purpose

The pages answer in HTML because a browser renders HTML. `/api` answers in JSON
because `gochat` cannot render anything. They are separate surfaces rather than two
representations of one: nothing negotiates on `Accept`, one URL means one thing,
and the two are free to differ — `/api` has no forms, no redirects, and no flash
messages. A signed-out reader gets a redirect to the sign-in page; a program gets
401 and a JSON reason, because a 200 full of HTML reads as success to anything
checking only the status.

`internal/chatapi` is the only package that knows the server speaks HTTP at all.
It imports `internal/domain` and nothing else of ours, and verify.sh proves that
with `go list -deps` — `patterns/go-ports-adapters.md`.

## Who owns what

`patterns/go-authorization.md` makes a project say which rows have an owner, because a
missing predicate and a forgotten one look identical in a diff.

| Table | Owner | What that means here |
|---|---|---|
| `tokens` | whoever created it | Every query names the actor. `ByUser` lists only theirs; `Delete` carries `user_id` in the `WHERE` clause and checks how many rows it hit, so guessing somebody else's token ID revokes nothing. `TestRevokingSomebodyElsesTokenDoesNothing` is that check. A password reset deletes its owner's tokens in the transaction that writes the new hash (`TestRedeem`). |
| `users` | itself | `/profile` reads the signed-in user from the session. No route takes a user ID, so there is nothing to guess. |
| `rooms` | **nobody — shared on purpose** | This is a group chat: every signed-in member sees every room and may post in any of them. `All` and `BySlug` take no actor because there is no owner to match, not because one was forgotten. |
| `messages` | **nobody — shared on purpose** | A message belongs to its room, and rooms are shared. Nobody edits a message and no route deletes one, so the only write from a request is an append that stamps its author from the credential rather than from the request. The one delete is the cascade when its author's account goes — see *What a delete means, table by table* below. |
| `attachments` | **shared to read, owned to delete** | Reading follows the message it hangs on, so `Open` takes no actor: everyone who can read the room can open the file. Deleting does not. `Delete` carries `uploader_id` in the `WHERE` clause and checks how many rows it hit, so somebody else's file answers exactly like one that was never there. `TestOnlyTheUploaderRemovesAFile` is that check. |
| `resets` | whoever asked for it | Never listed and never rendered. The row is found by the SHA-256 of the token in the emailed link and spent in the transaction that writes the new password hash, with every other link that user has: a link works once, and none issued before a new password was set works after it. |
| `outbox` | **nobody — machinery** | One background sender drains it. No route reads it and no page renders it. |

### What a delete means, table by table

`patterns/go-data-deletion.md` makes a project say this the same way and for the same
reason: a missing cascade and a deliberate keep look identical in a schema. Deleting an
account is one `DELETE FROM users WHERE id = ?`, and everything below happens because the
schema says so, not because a handler remembered.

| Table | Answer | Why |
|---|---|---|
| `messages`, `attachments` | **erase** | This chat says that leaving takes what you wrote with you. Anonymizing them — `ON DELETE SET NULL` and a "deleted user" byline — is the other defensible answer, and it is the one to pick if the conversation matters more than the exit. It is the branch this repository does not exercise. |
| `tokens`, `resets` | **erase** | Credentials for an account that no longer exists. |
| `outbox` | **erase** | The row holds an address. It is the only user data outside `users` that nothing pointed back at until this release, and `user_id` is what a delete now follows. |
| `sessions` | **no answer available** | The row is keyed by token and its payload is opaque to SQL, so no foreign key can name the user in it. What signs a deleted account out is `authenticate` resolving the credential to a row — which this app already did, and which is now the rule. |
| `rooms` | **kept** | Shared, and owned by nobody. A room outlives whoever made it. |

Nothing here is *refuse*: this chat holds nothing a person may not walk away from. That
answer is unexercised rather than waived.

Adding membership would change the first column, not the shape: which rooms a user may see
becomes a query with the actor in it, and `All` grows a parameter.

Route protection is not per-handler here either. `internal/app/routes.go` holds one table
whose rows are positional literals, so a route that names no access class does not
compile, and `guard` panics at boot on a class it does not know rather than falling back
to public. `TestPrivateRoutesTurnAwayAnAnonymousRequest` walks that table instead of a
hand-kept list of paths.

## The room map

One page is a program: **See who is here**, on every room, opens a canvas that shows
everyone with the map open and where each of them is pointing. htmx cannot redraw a
canvas twenty times a second, so this is the one place the no-JavaScript rule bends,
exactly as far as `patterns/wasm-client.md` allows: `wasm_exec.js` copied from TinyGo,
one loader `wasm_app.js`, and `'wasm-unsafe-eval'` in the CSP. It is the smallest
feature that exercises every rule of that pattern, and it fits a chat: a room is
where people are, and this shows who is.

- **The module** is `cmd/roommap`, built from it and `internal/presence` (the wire
  format) and nothing else of ours — `deps_test.go` holds that. It is committed as
  `web/static/roommap.wasm`, embedded, and served; `make ci` needs no TinyGo.
  TinyGo compiles under build tags of its own (`tinygo`, `tinygo.wasm`, …), so the
  Makefile names them in `WASM_TAGS` and `make wasm` refuses a TinyGo that prints
  others for `WASM_FLAGS`, and a wasm-opt other than `WASMOPT_VERSION`: TinyGo runs the
  one `tinygo env WASMOPT` names on every build, and the baseline's `VERSIONS.md` has no
  row for it, so the Makefile names the version that built the committed module. The
  `.build` file records both versions, the flags and the tags;
  `roommap.wasm.sum` hashes it with `go.mod` and every Go and embedded file of this
  module's own packages as listed under those tags. `module_test.go` recomputes the
  digest from the `.build`'s tags and the Makefile's `INPUT_FILES` template, so a
  source change without `make wasm` goes red, a file tagged `tinygo` included.
  `check` vets, `go fix -diff`s and staticchecks the same package list for
  `js/wasm` under the same tags, and stops on a list that fails or comes back empty.
- **Into the map is a full load.** The link in carries `hx-boost="false"`: htmx
  swaps only the body, and the two scripts are in `<head>`. Links out stay boosted —
  the module stops itself once its canvas leaves the page — and Back or Forward is a
  full load anyway, since the layout's `htmx-config` sets `"history":"reload"`. Leaving
  by a full navigation closes the socket on `pagehide`, because Chrome keeps the page in
  its back/forward cache with the socket open; brought back from that cache, the module
  reloads the page (`pageshow` with `persisted`). No gate drives a browser, so
  `verify.sh` holds only that both listeners are in the source.
- **The socket** is `GET /ws?room=<slug>`. It refuses another Origin, or none, with
  403, before any upgrade; a request with no session gets 401; a room no form
  made gets 404. An up message is four bytes — a position — and never a name: who is
  pointing is whoever the cookie says — re-resolved, not remembered: every 5 seconds,
  under a 2-second deadline, the socket loads its session from the store by token and checks the user row and
  its password counter in the one lookup every request makes, so signing out, a password reset,
  a deleted account, or — for a socket opened with a machine token — revoking the
  token closes it with 1008 within 5 seconds (1011 if the store cannot answer in
  time). From the moment a check falls due until it answers, moves are dropped. The
  handler returns right after the handshake and the socket runs on a goroutine the
  app counts — before the hijack, since the server forgets the connection there —
  reading the connection itself rather than the reader `Hijack` returns, whose read
  errors cancel the handshake request's context. Caps: 1 KiB a message, its fragments counted together; 30 frames a
  second, pings and empty fragments included; 8 queued toward a slow reader. Past
  one the socket closes (1009, 1008, 1013); a message that is not a position is
  malformed (1002). A sender's own moves never queue: they owe it
  one fresh map, so a flood meets the rate cap (1008), not its own queue (1013).
  Shutdown closes every socket with 1001 and `a.Wait` joins its goroutines.
- **WebSocket by hand, not a dependency.** `internal/ws` is the server half of RFC
  6455, binary frames only, adapted from game-lab's. The pattern names this road first.
- **Installing TinyGo.** The version is the baseline's `VERSIONS.md` row; `make wasm`
  refuses any other. On macOS: the release tarball from
  github.com/tinygo-org/tinygo/releases, with `TINYGOROOT` pointing at it.

## Decisions the baseline makes a project name

Four patterns end by asking for an answer in the README rather than handing out a
default. Here they are, in one place.

- **Time zone: one for the whole app** (`patterns/time-and-dates.md`). No JavaScript
  means no browser clock and no browser zone, so the server picks. Every moment is
  rendered in the zone the deployment names — `-timezone`, `Europe/Berlin` in the
  acceptance run — with its abbreviation beside it, and carries the exact UTC value in
  `<time datetime>`. A per-reader setting would be one more column and one more page,
  and a group chat with one clock does not need it. Nothing calls `Format` outside
  `newStamp`, and no template is ever handed a `time.Time`.
- **A send snaps the room back to the newest page** (`patterns/htmx-lists.md`).
  Posting re-renders the whole chat region, so somebody who had pressed "Show older"
  is at the bottom again afterwards. For a chat that is what pressing Send is expected
  to do. A list people work through rather than talk in would append at the arrival
  end instead and leave the loaded pages alone.
- **Attachment bytes live in the database** (`patterns/go-file-uploads.md`). The
  backup that already protects the messages protects their files, `VACUUM INTO` sees
  everything, and a row and its file cannot disagree — which is why this app has no
  orphan sweeper. The cost is the 2 MB cap: the right size for a screenshot or a log,
  the wrong size for video. That cap is above what the pattern now gives a blob: see
  *Baseline deviations*.
- **Three snapshots are kept** (`patterns/go-data-deletion.md`). Each daily
  `VACUUM INTO` file beside the database still holds everyone deleted since it was
  written, so the number decides how long a deleted account outlives its delete on this
  machine: the ticker that writes a snapshot removes all but the newest three. Three is
  a weekend without anybody looking, and no more. Copies that left the machine are the
  deployment's to expire.

## Baseline deviations

Recorded per the baseline's rules. Entries marked **waived** carry the six fields the
baseline's *Which rules can be waived* requires — rule, document, date, decider, why,
and what contains it. The rest are conformance notes and unexercised patterns, labelled
as such: a reader hunting for gaps counts every bullet here, so each one says which it
is.

- **Never deployed** (`operations/web-application.md`, and the web checklist's
  *Shipping it* section) — waived 2026-08-13 by Andy. This repo is an acceptance test,
  not a service. The binary holds up its end of that contract — the env vars,
  `127.0.0.1` by default, `/healthz` with the version, graceful shutdown, secrets from
  `$CREDENTIALS_DIRECTORY` — and `verify.sh` gates every one of them. The deployment's
  end is absent on purpose: no image, no compose file, no deployment Caddyfile, no
  `GOMEMLIMIT`, and no previous version to roll back to. Those belong to the
  operations repository, [baseline-ops](https://github.com/andygeiss/baseline-ops),
  which builds its own template against a checkout of this repo. The root
  `Caddyfile.lan` is not a counter-example and does not narrow this waiver: it is the
  local-HTTPS artefact from `patterns/local-https.md`, it runs on a developer's
  machine, and rule 3 of that pattern forbids it reaching a server at all.
- **Semver says nothing about the tool** (`operations/cli-release.md`, and the CLI
  checklist's *Tagging and publishing a release* section) — waived 2026-08-15 by Andy,
  narrowed 2026-08-25. This repository's tags mirror the baseline version it was built
  against, so a tag here announces "baseline v4.0.0" rather than a change to
  `gochat`'s contract, and the semver promise `cli-release.md` asks for would be
  hostage to a document release. Contained by the channel working anyway: `go install
  …/cmd/gochat@<tag>` resolves, `gochat version` prints the tag, and the stdout and
  `-json` shapes are treated as a contract in the code and its tests. The tag check is
  by hand at each tag; `TestRunVersion` in `cmd/gochat/run_test.go` only proves the
  subcommand answers.
- **`OPS_PORT` is a config var** (`patterns/go-http-server.md`, which pins the ops
  listener to `127.0.0.1:6060` — "fixed, not a flag") — waived 2026-08-10 by Andy.
  The port is configurable so `verify.sh` can boot test instances beside a running dev
  server. The bind address stays hardcoded to localhost, so the listener is still
  unreachable from off the box.
- **A stale action returns 200 with a message, not 404** — a design decision, not a
  waiver: no baseline rule asks for 404 here. Revoking a token another tab already
  revoked is a stale page, not a bad request — the answer replaces it with current
  truth and says what happened. The 422 flow is reserved for what it targets, *form
  validation*. (The layout's `hx-status` lines swap nothing for any other 4xx, either.)
- **The invite code is a feature written to exercise a pattern** — said plainly
  because it is true. `patterns/go-config.md` §Secrets had no customer in this app
  until registration grew a gate, so the gate exists partly to give
  `$CREDENTIALS_DIRECTORY`, `readCredential`, and the `LogValue` allowlist something
  real to protect. It is a plausible feature — it keeps a public demo from being
  spammed — and it is gated end to end: verify.sh boots the binary with a credential
  file, proves a wrong code is refused, and proves the code never reaches the log.
- **Only the part of the type scale the app renders** (`patterns/css-typography.md`):
  the UI has two heading levels, so `app.css` carries the `h1` and `h2` steps and not
  `h3`–`h6`. `small`, `code`, and the table rules all ship. The scale's rules hold:
  no root `font-size`, no size tokens, and a `rem` term in every `clamp()`, which
  verify.sh gates. No web font: the system stack is the pattern's default answer,
  not a waiver.
- **The assistant calls the API directly, with no SDK** (`patterns/go-llm-adapter.md`
  rule 16) — a conformance note, recorded because that rule asks for it either way.
  A reply to a conversation is one endpoint and a handful of fields, which is the
  document's own stdlib case: it adds no dependency, `stack/go.md` has no Anthropic
  SDK on its approved list, and the wire-contract test in `internal/anthropic` is
  what keeps it honest. The choice departs from the `claude-api` skill's own default
  of reaching for the SDK, which is the half being recorded here. Streaming, a
  tool-use loop, or structured outputs would flip it — and would need the SDK
  justified in this README instead.
- **The assistant replies outside the request** (`patterns/go-background-work.md`,
  *Work a request starts and does not wait for*) — a conformance note.
  `handleMessagePost` persists the message (required), then *starts* the model call
  (enhancement) and answers at once, so a mention costs the sender nothing. The reply
  reaches the room on their next poll. The ordering `patterns/go-errors-logging.md`
  asks for is still visible in one function; what moved is who waits.
  `assistantBudget` has left the timeout ladder with it: there is no socket above
  this work, so 10s is a backstop for a wedged model rather than a rung under
  `WriteTimeout`, and shutdown is what ends a healthy reply early.
  **Losing one costs nothing**, which is what makes an in-memory goroutine the right
  shape here rather than a queue on disk: the mention can simply be made again.
- **Three tests, and each one was proved to fail first.**
  `TestAMentionDoesNotMakeTheSenderWait` proves the POST does not wait for the model.
  `TestShutdownEndsAReplyInFlight` proves shutdown cancels a reply in flight —
  deleting the `AfterFunc` turns it red after the full 10s budget, which is the
  shutdown hang measured rather than argued. `TestWaitJoinsAReplyInFlight` proves the
  counter, which no ordinary test can: an uncounted reply still lands, every time, on
  a machine that is not loaded. It runs in a `testing/synctest` bubble, where
  `synctest.Wait` returns only once every other goroutine is durably blocked, so a
  `Wait` that returned early is visible to a `select` with a `default` — red in 0.04s
  with a bare `go` in place of `a.running.Go`, with no clock and no deadlock. The listener and the scs
  session store stay outside the bubble: one blocks on a socket, which never counts
  as durably blocked, and the other holds a ticker that never exits.
- **`internal/echo` is a product mode, not a test double**
  (`patterns/go-llm-adapter.md` rule 10) — a conformance note. It is the default,
  which is what lets this app start with an empty environment and still exercise the
  whole loop. It lives in `internal/` and config selects it; the fake that tests the
  handlers is a separate thing in `internal/app/fakes_test.go`.
- **Attachment bytes are a `BLOB` on a route that raised its cap**
  (`patterns/go-file-uploads.md`, *Where the bytes live*) — not followed, and not
  waived: it waits on a decision. Since baseline `768e460` the table there decides by
  the route's cap: a blob for what fits the blanket 1 MiB, a directory for any route
  that raised it. `POST /rooms/{slug}/messages` raised it: 2 MiB for the file
  (`domain.MaxAttachmentBytes`) plus 1 MiB for the form around it, 3 MiB in all
  (`uploadLimit` in `internal/app/middleware.go`), and the bytes are a column of
  `attachments`. Following the rule is one of two changes. Lower the cap until the
  whole request fits 1 MiB, and drop the route's own limit: a 2 MB screenshot then no
  longer attaches. Or move the bytes to a directory of their own beside the database,
  behind one `*os.Root`: a temp file renamed into place, the row deleted before its
  file, the names collected inside the transaction that deletes an account, a janitor
  held to that directory and to files older than an hour, a second thing to copy off
  the box — and the bytes already stored moved by Go code at boot, which no `.sql`
  migration can do. Where the bytes live is tier 2 in that document, so a waiver is the
  third way out.
- **Making a token answers its POST with the page, not a redirect**
  (`patterns/htmx-server-rendering.md`, *Standard flows*, against
  `patterns/go-auth-sessions.md`, *Machine tokens* rule 3) — two rules that do not
  compose on this one request, recorded here and not waived. The first answers every
  plain and boosted form with a 303 back to the page. The second, tier 1, shows the
  secret "once, in the answer to that request: a flash would store it", and a 303 has
  no body to show it in. So the token form is a fragment form: htmx swaps the tokens
  region from a 200, which is the first rule's own fragment case, and never boosts it,
  so no POST address reaches the history. A browser without htmx gets the whole page
  as the 200 answer to its POST, where the first rule asks for the 303: a reload there
  asks to send the form again, and sent again it makes a second token. Until the sync
  that followed baseline `26f8f08`, the secret rode the session to the page after a
  redirect; measured on that binary, it was still in the database's write-ahead log
  after the page had shown it.
- **The library project type is unexercised** (`project-types/library.md`,
  `patterns/go-library.md`, `checklists/library.md`) — and for the reason that
  document itself gives. Libraries are *extracted when a second project needs the
  code*; here the second consumer, `cmd/gochat`, lives in the same module, so
  `internal/` is exactly where the shared code belongs. Extracting it to earn a
  checkmark would be the ceremony that document warns about. The first genuine
  second consumer changes this.

## Fed back into the baseline

Findings from this repo that the baseline has since adopted — the reproduction
protocol working as intended. Kept as a record; none of them is a deviation anymore.

- **`img-src 'self' data:` in the CSP** → baseline v1.14.0. Mask icons are data URIs
  and a CSS image is an image request, so `default-src 'self'` alone made Chrome
  refuse every mask. The directive now lives in `patterns/security-headers.md`, which
  owns the whole policy, and the checklist gates it.
- **`fs.Usage` naming the environment-only variables** → baseline v1.14.2. `ENV` is
  read from the environment and appears in no flag's help text, so `-h` was a partial
  contract until the usage function named it. `patterns/go-config.md` rule 5 always
  required this; its canonical snippet did not implement it.
- **The module path carries the major version** → baseline v3.0.1. §Version stamping
  promised `info.Main.Version` is "the tag when HEAD sits on one"; past v1 that holds
  only when `go.mod` ends in the matching `/vN`. On its first v3 tag, this repository
  built a binary reporting `v1.17.1-0.20260815164832-b67cd862f0fb`.
- **Exit 2 for a configuration error** → baseline v1.14.2. `cmd/server/main.go` exits
  2 on any `parseConfig` failure, where `patterns/go-cli.md`'s `default` branch exits
  1. The baseline now states the divergence and why a config error is always a usage
  error rather than presenting the two switches as identical.
- **A `Secure` session cookie does not survive the HTTP this baseline mandates**
  → baseline v3.3.1. `patterns/go-auth-sessions.md` set `sessions.Cookie.Secure = true`
  flat, and `project-types/web-application.md` says the binary only ever speaks plain
  HTTP behind a TLS proxy. Two rules that are each correct and do not compose — the
  class of defect only a running application finds. It took two goes to state
  correctly, because the first telling was measured against nothing: loopback *is* a
  secure context, so `curl` and a browser both return the flagged cookie over
  `http://localhost`, and the flat flag looks fine on a laptop and in `verify.sh`.
  Over a LAN address the cookie is not stored at all — a phone checking the
  mobile-first layout, a container reached by hostname, and a plain-HTTP staging box
  each fail to sign anybody in. Here the flag follows `ENV`, which the deployment sets
  and which is the thing that knows whether TLS is in front: `Secure` in production,
  off in dev, `HttpOnly` and `SameSite=Lax` always.
- **One authenticator, two middlewares, two credential failures** → the same sync.
  `patterns/go-auth-sessions.md` said `requireAuth` takes either credential and
  stopped there. Building a second surface showed what it left out: the lookup is
  shared, but the answer to "nobody is signed in" cannot be, because a 303 to a
  sign-in page is 200 of HTML that reads as success to a program. And a token
  *presented and refused* is not the same as none presented — treating a revoked
  token as "signed out" hides the revocation behind a login form. Both are now rules
  in that document.
- **htmx stops polling on 286 only while `responseHandling` counts 286 as a swap** →
  the same sync. Traced through the vendored htmx 2.0.10: the cancel sits inside the
  swap branch, so the canonical `htmx-config` meta stops polling through its
  `{"code":"[23]..","swap":true}` rule, by luck rather than by design. Narrowing that
  pattern to `2..` — which reads more precise — would leave a poll running forever
  with nothing in the console to say so. Moot from v5.0.0: htmx 4 has no stop code,
  and a poll ends when its answer carries no poller.
- **A script in `<body>` runs again on every boosted swap** → baseline v5.0.0. Found
  by driving this app in Chromium, Firefox, and WebKit during the htmx 4 sync, and true
  of the 2.0.10 it replaced: htmx runs the scripts in the content it swaps, so the tag
  before `</body>` started a fresh htmx on every boosted navigation — a new
  `window.htmx` each time, and every back press asked the server twice. The layout now
  loads it deferred in `<head>`, which no swap touches.
- **htmx 4 swaps errors, and `noSwap` still pushes a boosted URL** → baseline v5.0.0.
  Under 4.0.0's defaults one 500 on a poll replaced the poller, and live updates
  stopped for good. Listing `"4xx"` and `"5xx"` under `noSwap` kept the swap out but
  still pushed a boosted error's URL over the page that did not change. Three
  `hx-status` lines on `<body>` do both jobs, and the 422 line's `push:false` replaced
  the `HX-Push-Url: false` this app used to set on a boosted 422.
- **`ParseForm` silently empties a multipart body** → the upload pattern's rule 1.
  On a multipart request it leaves `PostForm` non-nil and empty, so every
  `PostFormValue` after it answers `""` — the field is on the wire and gone in Go,
  with no error anywhere. `FormFile` is the same shape from the other side: on a plain
  urlencoded post it answers `http.ErrNotMultipart`, which means "no file attached",
  not "something went wrong". Both cost this repository a round of 500s.
- **"Assert the upload is refused" was the wrong test** → the same sweep. An allowlist
  with `text/plain` on it stores a lying SVG as text and hands it back as an
  attachment, which is safe; an allowlist without it stores nothing. Both are correct
  and only one is "refused", so the rule now asks what a file is never *served as*.
- **A paged chat is allowed to snap back to the newest page on Send** → the same
  sweep. The list pattern forbade the whole-region swap outright, which is right for a
  list somebody works through and wrong for one they talk in — pressing Send in a chat
  is expected to take you to the bottom. The rule now names the trade and asks for the
  answer in the README.

## Beyond the baseline

Things this implementation adds that the baseline does not spell out. Each is a
candidate to feed back into it, per the reproduction protocol in [SPEC.md](SPEC.md).

- **A form-level error, beside the per-field ones** (`internal/app/forms.go`). The
  baseline's `Validator` carries `FieldErrors` only. Sign-in needs a failure that
  belongs to no single field: "We do not know that name and password" cannot be
  attached to either box, because saying which half was wrong is exactly what tells
  an attacker which names exist.
- **The page list comes from the directory** (`internal/app/app.go`). A hand-kept
  list of page templates is one a new page gets left out of, and the symptom is a
  500 from one route while every test of every other route stays green. This
  repository shipped exactly that bug for an afternoon.
- **Reads are retried and writes are not** (`internal/chatapi/client.go`). The
  baseline's retry policy is about which status codes deserve another attempt. The
  rule underneath it is which *methods* do: a POST whose answer got lost may already
  have reached the server, and retrying it says the same thing twice in the room.
- **A name may be two characters** (`internal/domain/user.go`). A three-character
  floor is an English-nickname number, and it refuses 李雷 — a whole name in plenty
  of scripts.
- **Every statement a password or a reset link allows names the password counter**
  (`internal/store`). `patterns/go-auth-sessions.md` rule 1 asks it of every such
  statement, and this app has five. A redeemed reset link sets the password and moves the
  counter. Making a machine token, setting the address a reset link goes to, deleting the
  account, and the re-hash a sign-in makes when a password was stored under weaker
  argon2id settings each check a password
  against the row their request loaded, and each names that row's counter: a request
  held open across a reset changes no row and is refused like a wrong password. The
  re-hash sets no password, so it leaves the counter where it is and ends no session.
  This app has no password change — a password is set by registering or by a reset
  link — so no session ever stores the counter "at its own password change"; it stores
  it at sign-in, at registration and after a reset. Two things the rule leaves open are
  decided here: a re-hash deletes no reset link, because a sign-in does not spend one;
  and the reset reads its link and the counter in the transaction that writes, so its
  predicate cannot refuse by itself today — a link another reset has already deleted is
  what refuses.
- **Setting the address asks for the password** (`internal/app/tokens.go`). The
  address is where a reset link is mailed, so a session alone that could set it could
  take the account. Baseline `94cf437` asks for the current password there, as making a
  token does: checked against the row the request loaded, behind the login's limiter in
  the login's bucket, and a wrong one, or none, changes no row and answers 422. The
  write named the counter before any rule asked it (found by the check of baseline
  v6.0.1, 2026-11-10); a request held open across a reset now gets the 422 a wrong
  password gets, where it used to get a 401.
- **Migration 0005 signs everybody out, once.** The counter replaces a time, and a
  stored session recorded the time: there is nothing to read a counter out of. The
  `sessions` table is made again with a nullable `data` column — `NULL` is the mark of a
  deleted session, as the rule's statement has it — and its rows are not copied.
- **The tool words a refusal itself** (`cmd/gochat/run.go`). `patterns/go-http-client.md`
  keeps everything a server wrote out of an adapter's error, so `gochat` no longer
  prints the server's reason for a 401, a 404 or a 422 — it prints the status and its
  own advice. For a refused message that advice is the domain's own limit, which is the
  one rule the tool can state without asking. A server that refuses for a reason the
  tool does not know leaves the person with a status code.
- **Flags before positionals, said out loud** (`cmd/gochat/run.go`). Go's `flag` stops
  at the first plain argument, so `gochat read general -json` silently treats the flag
  as an extra argument. The tool spots that shape and says which order to use
  instead of complaining that a room is missing from a command line that has one.
