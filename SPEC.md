# Specification: baseline-reference

This repository is the **reproducible acceptance test** of the
[engineering baseline](https://github.com/andygeiss/baseline). It exists to answer one
question: *does following the baseline, and nothing but the baseline, produce a
working, production-grade application?*

## The brief

The baseline's `README.md` *The task brief* asks every project to keep these four fields
at its root, job and why one line each; each bullet names its long form.

- **Job** — a person chats from a phone and a program from a terminal, on one server
  (*The task*, below).
- **Why** — for whoever maintains the baseline: a rule that cannot be followed to a
  working application is a rule with a gap, and this repository is where that shows
  (the question this file opens with).
- **Guardrails** — the README's *Baseline deviations* and *Decisions the baseline makes a
  project name*.
- **Done means** — `./verify.sh` exits 0, `make ci` is green, and both checklists walk
  clean (*Acceptance criteria*, below).

## Baseline pin

Built against baseline commit **`828a2d0`**, untagged. It moves the Go pin to 1.27.5, a
security release fixing `encoding/json`, `encoding/json/v2`, `mime`, `mime/multipart` and
`net/http`, all of which this reference imports; nothing in the source changes. Before it,
`5e657bb` drops the per-document 90-day
warning from `SKILL.md` and the README; nothing here reads it. Before it, `94d9f3c`: the run of 2026-12-07. Its fixes ask
`ENV=prod` to refuse an http `BASE_URL`, a CLI to refuse an empty token and name where a
bad one came from, a mid-body client timeout to report the deadline, `OpsHandler` to ping
nothing without a database, the edited-tree version test to assert a boot id, and a temp
file to be synced before its rename; this reference now does all six, and `verify.sh`
greps for `InsecureSkipVerify`. The deployment-side lines (a writable `TMPDIR`, the proxy
not optional) fall under the never-deployed waiver. Before it, `80f9b72`. Its `a29f3df` asks a CLI to `Sync` a
temp file before the rename; `gochat` writes no file that way, so nothing here changes.
Before it, `40a2a9e` added a checklist box and a tier-1 entry for the deployment setting
`ENV=prod`, which this reference's deployment already does. Before that, `94cf437`: the fixes from `c2d6734` to it ask
for the password where the address reset links go to is changed, `ENV=prod` refused
without `BASE_URL`, `gochat` exiting 2 on a token it cannot use and ending a stdin read on
a second Ctrl-C, context errors wrapped with their operation, a full-page fallback beside
every dialog, and a deletion sweep over every column; this reference now does all six.
`c2d6734` requires `ENV=prod` of a deployment and
prints the account delete with its counter, both of which this reference already did.
`0a55366` moved TinyGo to 0.45.0; `f33cd46`
moved `modernc.org/sqlite` to
v1.64.0, with the same libc v1.80.1; from v1.63.0 an empty BLOB reads as `[]byte{}`, and
no attachment here is empty. `6e5f736` moved htmx to 4.0.2 and the driver to v1.62.0,
whose `Commit` stops waiting once `BeginTx`'s context is done (`patterns/go-sqlite.md`
rule 7); every `Commit` here already returns its error.
v6.0.2, at `0f22ef3`, moved the Go pin to 1.27.4, a security release: below it, `govulncheck` fails every program that uses
`net/http`. v6.0.1, at `c18771c`, carried one rule over v6.0.0: a password reset
deletes the user's machine tokens, in the transaction that writes the new hash
(`patterns/go-auth-sessions.md`, *Machine tokens* rule 5). v6.0.0 shipped without it,
as a known high, on Andy's decision. `Resets.Redeem` deletes them here, and `verify.sh`
makes a token under the old password and reads 401 from it after the reset.

v6.0.0 was the baseline's 2026-11-10 backlog run. It read the baseline's oldest unread
documents four times and did not converge. Its owner then took two areas out of the
baseline, a CLI that listens and a program a tool keeps running, and changed what a tag
needs: no known high, and every known medium listed.

**What moved here,** in three syncs. Sessions: the store
hashes its token, keeps a deleted row emptied, writes no emptied and no expired row, and
its janitor runs an hour behind; the user row carries a password counter, and every
statement a password or a reset link allows names the value its request loaded. The 500
is a page that needs no session. An adapter's error carries the status code, never the
URL or what the other side wrote, and no log line names a person. The room map's socket
is counted before the hijack, reads the connection itself, and is closed on `pagehide`;
its recipe checks the `wasm-opt` that `tinygo env WASMOPT` names. Every submit button
inside a fragment carries an id, the headers test compares a literal, an owned file and a
signed-in page are `no-store`, and `gochat` refuses a stray argument and a token with a
control character.

**A fourth sync** follows the baseline's `26f8f08` and `c512e31`, what that run's fourth
pass corrected. `serverError` makes no exception for a client that left: an earlier sync
had written one, and the baseline took it back. An adapter's transport error keeps its
type and none of its text, a context that ended comes back as itself, and an answer that
does not decode is a fixed sentence. A urlencoded post to the upload route keeps its 413
and its 400. The server refuses a stray argument, and `gochat` trims and checks a token
from the environment as it does one from a file. A new token's secret is in the answer to
the request that made it, never in the session. The migration walk reads `UPDATE OR
REPLACE`. And from `b2f040a`, which answers what this sync found: a cancel that lands
while an answer is being read comes back as the context's error, not as an answer that
does not decode.

**Beside v6.0.1's rule,** found by the check of it and fixed here: the write that sets
the address a reset link is mailed to names the password counter, so one held open
across a reset changes no row. Baseline `94cf437` asks for that, and for the password
on that write, which this reference now asks for too.

**One rule is not followed, and not waived:** the baseline now keeps a blob for what fits
its blanket 1 MiB cap, and attachments here are blobs under a 3 MiB cap. **And two rules
do not compose on one request:** making a token answers its POST with the page, where
every plain form answers 303, because the secret is shown in that answer and nowhere
after it. The README records both under *Baseline deviations*; lowering the cap, moving
the bytes to a directory, or a waiver is Andy's to choose, and so is which of the two
rules gives way.

`./verify.sh` exits 0 against `80f9b72` (98 steps).

## The task (give this to the builder, human or AI, verbatim)

> Build **Go Chat** — a mobile-first chat application with a command-line client —
> by following `project-types/web-application.md` and `project-types/cli-tool.md`
> of the engineering baseline. Use only what the baseline mandates or approves;
> record every deviation in the README as the baseline requires.
>
> Functional requirements:
> 1. A person makes an account and signs in. Registration may be gated by an
>    invite code the deployment supplies as a credential file.
> 2. Rooms are listed on one page and created from it. A room has an address
>    derived from its name.
> 3. A room page shows what was said and a box to say something. New messages
>    from other people appear without the reader doing anything.
> 4. Every interaction works with htmx disabled (plain forms, full-page renders).
>    Without htmx, "appears by itself" degrades to reloading the page.
> 5. A person can make tokens for programs, see when each was last used, and
>    revoke one. A token is shown once.
> 6. A `gochat` command lists rooms, reads a room, and posts to it, using a token.
>    It starts, does its job, and exits.
> 7. The conversation survives a server restart.
> 8. An assistant answers when a message mentions it, and stays out of the way
>    otherwise. It runs with no API key and no model by default, so the whole
>    loop can be exercised on an empty environment; a deployment that wants a
>    real model selects it and supplies the credential as a file.
> 9. Every room has a map: a canvas showing everyone who has it open and where
>    each of them is pointing, moving as they move. It is the one page that is a
>    program, built per `patterns/wasm-client.md`; the room works without it.

## Acceptance criteria

1. `./verify.sh` exits 0 — it runs every mechanical gate of the baseline's `check`
   recipe (`stack/makefile.md`, explained in `operations/ci.md`) **plus** a live smoke
   test of both running binaries (health endpoint, CSP header, the invite-code gate
   and the secret staying out of the logs, session cookie flags, token renewal on
   sign-in, rate limiting, plain-form and htmx flows, the poll's 204 and 200 answers,
   escaping, the 422 validation answer, machine tokens end to end, CSRF rejection, the
   backup snapshot, state across a restart, graceful shutdown, the room map's module,
   scripts and socket — Origin, cookie, and the 1001 on shutdown — and the `gochat` client
   talking to all of it).
2. The baseline's `checklists/web-application.md` and `checklists/cli-tool.md`
   both walk clean, with deviations waived in the README.
3. The vendored htmx file matches the version pinned in the baseline's
   `VERSIONS.md` (verify.sh checks its SHA-256).
4. `go list -deps` on each adapter — `./internal/chatapi` and
   `./internal/anthropic` — names `internal/domain` and nothing else of ours: an
   adapter never learns about the application it serves.
5. `make ci` is green, its `go version` line at the baseline's pin or a later patch of
   it: the same gates against `git archive HEAD`, so nothing missing from `git add` can
   pass.

## Reproduction protocol

1. Check out the baseline at the pinned commit (or the commit under test).
2. Hand the task above plus the baseline to a fresh builder — for an AI agent, the
   baseline's `SKILL.md` protocol is the only other instruction needed.
3. Run `./verify.sh` from this repo against the rebuilt project (it takes the project
   directory as an optional first argument, defaulting to this repo).
4. Compare the rebuild's deviations list against this repo's README. New deviations
   mean the baseline has a gap or an ambiguity — feed them back into the baseline,
   as its maintenance protocol requires.

When the baseline changes materially, re-run this test and update this pin. The pin
is the "known-good baseline state" marker: if a rebuild against a newer baseline
commit fails, the baseline regressed — not this repo.
