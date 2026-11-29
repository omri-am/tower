# tower protocol

The contract between the orchestrator role, implementor sessions, and the human owner.
Everything durable lives in files under `.tower/` at the **project root**, committed to
main, except the role mailbox and role registrations described under
[Durable role messages](#durable-role-messages). Sessions are disposable; any session
assuming a role rehydrates from these files.

The project root is where `tower-init` was run: the repo root for a single-project repo, or
a subdirectory (e.g. `monorepo/connectors/`) when one repo holds several projects. Every
tower tool and role discovers its project through the chain in **Project discovery** below,
so a monorepo can hold many independent tower projects side by side. Branches are
namespaced per project (`tower/<project-key>/T###-slug`) because the branch namespace is
repo-wide.

## State directory

```
.tower/
  design.md            living design doc, edited only by the orchestrator
  design-archive.md    older design material, kept outside the rehydration ritual
  learnings.md         curated lessons, path-scoped, selected per card at dispatch
  learnings-archive.md retired lessons, out of every prompt, kept for provenance
  card-sizing.md       card-size limits for this project, confirmed once by the owner
  tasks/               one card per task: T###-slug.md
  handoffs/            one handoff per finished task: T###-handoff.md
  prompts/             finalized dispatch prompts: T###-prompt.md
  reviews/             fix-check records: T###/fix-<N>.md
  templates/           card and handoff templates (copied here by tower-init)
```

The orchestrator commits state changes directly on main with the prefix `tower:`.
`git log --oneline -- .tower/` is the audit trail; `git diff` on `.tower/design.md` is how
the owner reviews design changes.

**Sidecar mode** (`tower-init --sidecar`): for projects whose repo must stay clean of tower
files (e.g. company repos), `.tower/` is its own nested git repo, hidden from the parent via
`.git/info/exclude` — local-only, so not even the exclusion is committed. The protocol is
unchanged; every git command above just runs inside `.tower/` instead of the parent. Sidecar
detection is `.tower/.git` existing. Think before adding a remote to a sidecar: its content
describes the parent codebase, so it usually belongs local-only or on the same-tier host.

**Worktrees**: implementors work in per-task git worktrees, which `tower-dispatch` creates
(at `<repo>-tower-worktrees/<project-key>/T###`, on the card's branch; the key is `root`
for a root project and `projects/<project-relative-path>` otherwise) — `--in-place` opts out and requires a clean checkout,
then creates or checks out the card's branch. `.tower/`
stays canonical in the main checkout; dispatch symlinks it into the worktree's project dir,
so every session — orchestrator in the main checkout, implementors in worktrees — reads and
writes the same state, and a handoff written from a worktree is immediately visible to the
orchestrator. Dispatch also writes the task id to a `.tower-task` marker beside the
symlink; the Stop hook reads it when `TOWER_TASK` is not in the environment, so agents
started by external worktree platforms (after `tower-dispatch --prep`) are equally bound
to the handoff requirement. This requires sidecar mode (a committed `.tower/` would materialize as a
stale per-branch copy in each worktree); dispatch enforces that. After ingesting a task's
handoff, the orchestrator removes its worktree (`git worktree remove`).

Dispatch validates adopted worktrees against the project's common Git directory and
canonical state, and refuses detached HEADs, the project checkout itself, and another
task's marker. A short directory lock inside the state repo's Git directory serializes
dispatch validation and claiming. An uncatchable termination can leave that lock behind;
remove it only after confirming the dispatch process has stopped. `--resume` accepts an
`in-flight` card and reuses the worktree on its recorded branch, including uncommitted
implementation. Dispatch uses the card's model and effort unless the matching flags override
them. It records the selected vendor, model, and effort on the card so resuming retains them.
Never resume while the previous session is still running.

Tower commits must name their intended paths with `git commit --only -- <paths>` so they
do not consume unrelated staged work. Agents committing several state files name all of
those files explicitly.

## Project discovery

Every tool and every role resolves its project the same way, through `tower-locate`, which
prints the project directory on its first line and how it resolved on the second — one of
`env`, `ancestor`, `worktree`, `search`, or `copy`. The chain, in order:

1. `TOWER_PROJECT_DIR`, when set and holding a `.tower/`, and only when the caller did not
   name a directory with `--from` — an explicit argument outranks the environment. A
   `TOWER_PROJECT_DIR` that holds no `.tower/` fails the whole lookup rather than falling
   through, so a stale export can never silently resolve some other project.
2. The nearest ancestor of the current directory containing `.tower/`.
3. The current path mapped into the main checkout, when the current directory is a git
   worktree with no `.tower/` of its own. The main checkout comes from
   `git worktree list --porcelain`, whose first entry is the main worktree — no folder-name
   heuristic, and it stays correct when the main repo is bare, in which case every linked
   worktree is searched instead.
4. A bounded search (`-maxdepth 3`) of the main checkout for a `.tower/` project.
   `--task T###` narrows it to the project whose `tasks/` holds that card, and refuses when
   the id is ambiguous across projects.

Exit 0 resolves; exit 4 means more than one project matched and the caller must choose;
exit 3 means nothing was found. Scripts stop at exit 3. A session assuming a role instead
asks the owner which directory is the project — and never scaffolds a fresh `.tower/` to
recover, because an empty state directory looks like a project and buries the real one.

The two modes fail in opposite directions, and the chain handles both. In sidecar mode
`.tower/` is invisible to any worktree dispatch did not symlink it into, so step 3 is what
finds it. In non-sidecar mode `.tower/` is tracked, so a linked worktree carries a
per-branch copy that step 2 would happily return — and writes to that copy never reach the
orchestrator. A `.tower/` that is a real directory, contains no `.git/`, and sits in a
linked worktree is therefore rejected in favour of the main checkout's. When no better
candidate exists it is returned as kind `copy` rather than `ancestor`, so callers can tell a
degraded resolution from a healthy one: `tower-orchestrate` refuses to launch the role there,
and an implementor stops and tells the owner instead of writing a handoff nobody will read. A session that resolves outside its own directory makes the
resolution stick before working: an implementor symlinks `.tower` in as dispatch does, so
the Stop hook resolves the same state; an orchestrator moves to the main checkout, where
its role belongs.

## Task cards — `tasks/T###-slug.md`

```yaml
---
id: T001
title: Short imperative title
status: draft        # draft | ready | in-flight | in-review | merged | blocked
depends_on: []       # list of task ids, e.g. [T001, T002]
track: ""            # one track name from tracks/, or empty
vendor: any          # claude | codex | any
model: ""            # orchestrator may set; dispatch uses it unless --model is passed
effort: ""           # orchestrator may set; dispatch uses it unless --effort is passed
branch: ""           # filled at dispatch
pr: ""               # filled when the PR is opened
ingested_handoff: "" # git hash-object of the handoff last processed by the orchestrator
---
```

**ID allocation.** Flat numeric ids (`T###`) are allocated by the orchestrator alone,
which is the only role that creates cards. The orchestrator creates cards with
`tower new [--track <name>] "<title>"`, which claims ids atomically and stages the new
card when `.tower/` is in a git work tree. `tower-doctor` flags any id shared by more
than one card and any card whose filename disagrees with its `id:` field.
`tower-dispatch` refuses to dispatch any card while a duplicate id exists.

Body sections, all required:

- `## Goal` — what exists when this task is done, one paragraph.
- `## Interfaces & decisions` — every API shape, naming, and boundary choice, made HERE by
  the orchestrator. A card is decision-complete when the implementor never has to choose an
  interface. If a decision is missing, the implementor escalates instead of deciding.
- `## File ownership` — the files/directories this task may touch. Two in-flight cards must
  never overlap here; overlapping cards are sequenced with `depends_on`. List one normalized,
  project-relative path per `- path` or ``- `path` `` bullet, with any explanation after the
  path. Dispatch conservatively checks literal prefixes of globs against `in-flight`,
  `in-review`, and `blocked` cards while holding its claim lock. Review and blocked work
  retain ownership until explicitly resolved; `merged` releases it.
- `## Out of scope` — explicit non-goals.
- `## Acceptance criteria` — checklist, all unchecked at creation. The card is done when
  every box is checked and verified.
- `## Verification` — exact commands that prove the acceptance criteria.

**Changelog entries.** A project takes changelog fragments when its changelog tooling reads
`changelog.d/`, as tower's own repository does with `scripts/tower-changelog-check` and
`scripts/tower-release`. In such a project, a card's changelog entry goes in its own
`changelog.d/<task-id>.md`, and the card's `## File ownership` lists that path. The card
template documents the path in a comment, so dispatch still refuses a card whose ownership
nobody filled in. Every card owns a different fragment, so two cards never need sequencing
over the changelog. The tooling also accepts a direct `CHANGELOG.md` edit. Use it for a
release or a hand edit that belongs to no card.

Card size: one card is one reviewable PR. Concretely, it crosses one boundary, lists five or
fewer paths under `## File ownership`, and carries seven or fewer acceptance criteria. A card
that wants more than that wants splitting. This is where the protocol's two opposing forces
resolve: file ownership rewards large cards (fewer overlaps to sequence) while
decision-completeness rewards small ones (every interface must be pre-decided), and the
reviewable-PR ceiling is what breaks the tie. Splitting is preferred over widening — a card
too large for one review is a card the owner cannot gate on. The numbers above are
defaults; the project's live limits are `.tower/card-sizing.md`, which the orchestrator
confirms with the owner once and then reads at every rehydration.

Status semantics: `draft` cards are the orchestrator planning ahead — they carry scope,
interfaces, and acceptance criteria but no prompt. The owner approves a draft to make it
`ready`. Prompts are finalized only for `ready` cards whose dependencies are all `merged`.

## Prompts — `prompts/T###-prompt.md`

Written by the orchestrator immediately before dispatch, never in advance. Contents, in
order: the tower-implementor contract reference, the full card, the learnings this card
selects (`tower-learnings --for T###`, never the whole file),
and excerpts of any handoffs that changed this task's assumptions. A prompt is a snapshot;
if it goes stale before launch, the orchestrator regenerates it (cheap by design).

## Handoffs — `handoffs/T###-handoff.md`

Written in two phases. A draft goes in when the PR opens — the Stop hook refuses to let an
implementor session end without one, so early stops and blocks always leave a record. The
real handoff is finalized after the PR merges: review-driven changes are part of what was
done, so the implementor updates the file once the merge lands.

The implementor learns of that merge itself. After opening the PR it backgrounds
`tower-pr-wait`, which reads the card's `pr:` field, polls it, and exits the moment the PR
leaves OPEN — the process exit is what wakes the session, so the owner is never the
notification channel. A harness that limits background commands runs the watch with
`--max-wait` below that limit, and the implementor starts a new watch when the watch prints
`OPEN <pr>`. Finalizing comes before the card flips to `merged`, never after:
flipping first offers a draft up as the deliverable. The degraded case is unchanged — a
`--headless` implementor exits when its turn ends and cannot be woken, and an owner may
close the window early; in both, the draft plus the PR's final diff are what remains, and
`tower-watch` reports the merge, sends the merge wake once, and reports the send exit code
without changing card status. The orchestrator acts on the reported result and sends no
second wake. If the implementor session is gone, the orchestrator reconstructs and
finalizes the handoff from the draft, merged diff and review threads before setting
`merged`. It must not race a live implementor's
finalization; when session liveness is uncertain, leave the card `in-review`.

The orchestrator ingests a handoff only once its card's PR is `merged` — except blocked
escalations, which it reads immediately. Sections: What was done, Decisions made during work, Discoveries,
Suggested follow-up tasks, Candidate learnings, Learnings that were wrong or violated.
*What was done* names the review workflow, its rounds, and the commit that each round
reviewed. The Stop hook blocks an implementor session
from finishing while its handoff is missing.

**Ingestion receipts.** `merged` means the PR merged and the handoff is finalized; it does
not mean the orchestrator processed it. `tower-handoffs` lists merged task IDs whose
handoff hash differs from the card's `ingested_handoff`. Missing or empty receipts mean
unprocessed, including on older cards. A missing handoff on a merged card is an error.
After ingesting, set `ingested_handoff` to `git hash-object handoffs/T###-handoff.md` and
commit that card together with the design, learnings and follow-up cards changed by the
ingest. If a handoff changes during ingest, re-read it before recording its hash. Neither
commit timestamps nor the last `tower:` commit are ingestion cursors.

## Learnings — `learnings.md`

Implementors never write this file; they propose candidates in handoffs and the
orchestrator curates. The failure this format defends against is not length — it is
**contradiction**: an entry from T007 that the design superseded at T031 is read as
current and sends the implementor the wrong way. Length costs tokens; contradiction costs
correctness. Age is not decay, so nothing here is pruned by date.

**The filing rule comes first.** Most rot is a misfiled entry, so before adding one, place
it: a fact about the system goes in `design.md` (which already has supersede discipline);
a rule true for every tower project is promoted into the `tower-implementor` skill or the
card template; only a project-specific way of working or failure mode belongs here. Entries
leave this file upward (promotion) and sideways (design.md), not only downward.

**Format.** `- [category] lesson — why it matters (T###)`, where `T###` is the task whose
handoff paid for it — provenance, not a date: it points at the handoff and the PR, so a
pruner can check whether the context still exists. `##` headings are path scopes:

```markdown
## Always
- [process] verification commands run in the project dir, not the repo root — worktrees
  make them differ (T004)

## scope: bin/**
- [tooling] bash on macOS is 3.2: no mapfile, no associative arrays (T012)
```

**Selection at dispatch, not curation by hope.** `tower-learnings --for T###` intersects
the scope globs with the card's `## File ownership` and prints `## Always` plus the
sections that match. It uses the same bullet-path parser and conservative prefix matcher
as dispatch, including extensionless files and directory boundaries. A wildcard with no
literal prefix matches all paths; `.` owns the whole project. Every unscoped heading is always included, so an unmigrated flat file
still prints whole. Prompts are regenerated per dispatch, so this decouples file size from
prompt cost — the file can grow without every implementor paying for all of it. Scope only
when a lesson is clearly local; under-scoping costs tokens, over-scoping hides the lesson
from the one agent that needed it.

**Budget and retirement.** 60 entries (`tower-learnings --check`, which also flags entries
missing provenance). At the budget, adding requires retiring one — a forced tradeoff,
because a calendar review never happens. Retirement moves the entry to
`learnings-archive.md` with a reason and the retiring task id: out of every prompt, still
greppable, and recoverable without archaeology.

**design.md budget.** The orchestrator keeps `.tower/design.md` at or below 40960 bytes,
measured with `wc -c .tower/design.md`. During an ingest or a flush, check the budget after
editing it. If it is over budget, move answered questions from "Open questions" first,
struck-through (superseded) entries from "Key decisions" second, then dated log sections
oldest first, until it is within budget. Before moving a log section, copy every decision
still in force from it into "Key decisions" as one line naming the date and section title.
Nothing is deleted. At the first move, create `.tower/design-archive.md` next to
`design.md`. The archive is append-only: each move appends one
`## Archived <YYYY-MM-DD> from design.md` heading followed by the moved text unchanged.
Commit the move with the edit, using a `tower:` message.

**When to prune — events, never a schedule.** Three triggers, all during ingest: a
`design.md` change re-checks the entries scoped to the paths it touched; a handoff
reporting an entry wrong or violated fixes or retires it that same pass; crossing the
budget forces a sweep. There is deliberately no citation counter: a preventive entry that
works produces no evidence — nothing goes wrong, so nothing is reported — and counting
mentions would prune exactly the silent guardrails while keeping whatever generates
drama. The only trustworthy signal is negative and comes from the handoff's *Learnings
that were wrong or violated* section.

The standing bar for admitting an entry is unchanged: would it have changed an agent's
behavior? If not, it is noise.

## Lifecycle

```
 owner            orchestrator                 implementor
   |                   |                            |
   |   approve draft   |                            |
   |------------------>| card: draft -> ready       |
   |                   | finalize prompt            |
   |                   | tower-dispatch             |
   |                   |--------------------------->| card: in-flight
   |                   |                            | read learnings + card
   |                   |   (SendMessage correction) | implement, open PR
   |   review PR       |                            | card: in-review + draft handoff
   |                   |                            | tower-pr-wait: hold for merge
   |   merge PR        |                            |
   |----------------------------------------------->| finalize handoff, card: merged
   |                   |<---------------------------| handoff ready to ingest
   |                   | ingest handoff             |
   |                   | update design/tasks/       |
   |                   |   learnings                |
   |   notified of     | finalize next prompts      |
   |<------------------| design diff + ready tasks  |
```

## HITL gates — the owner decides, always

1. Draft cards become `ready` only on owner approval.
2. Design-doc changes triggered by handoffs are surfaced as a git diff for the owner.
3. PRs are merged by the owner (or the owner's review flow), never by tower.

The orchestrator calls `tower-notify` at each gate and otherwise does not interrupt.

## Escalation routing

Escalation is file-based by default: `blocked` card + handoff + `tower-notify`. Direct
session-to-session messages ride on top of that and never replace it: a send can fail while
the files cannot, and delivery to a peer session is gated on approval at the receiving end, so
a message arriving sooner is a possibility, never a guarantee.

Addressing is by session name because a name can belong to a role. `SendMessage` also accepts
`uds:<socket path>`, and that form needs no `[ref]`, but a socket path belongs to a process:
the orchestrator that gets flushed and replaced comes back on a new PID behind a new socket,
so a recorded path dies with the session that wrote it while a role name addresses whichever
session currently holds the role.

Two mechanisms produce those names. The launchers set them via `claude -n`, taking the name
from `tower-session-name`, which is the single definition of the format: `--orch` yields
`tower-<project>-<digest>-orch` and `--task <id>` yields `tower-<project>-<digest>-<task-id>`,
where `<digest>` is the first four hex characters of the project directory's path hash. The
digest is what makes the name an address: a bare basename collides whenever two projects are
called `api`, and `T001` is identical across projects by construction, so without it two
unrelated sessions answer to one name and `ListAgents` shows rows nothing can tell apart.
Never hand-derive the name — run `tower-session-name` so both sides compute the same string.

And `tower-whoami` reads a session's own name back out of the Claude Code session registry,
which is how an orchestrator registers itself in `.tower/orchestrator` even when the role was
assumed by hand in an already-running session — that session carries a derived name, not the
convention one, which is exactly why the file is the authority and the convention is only how
the other side guesses right on the first try.

Only a session named in that file gets messaged; when the file is absent, nobody does. A `--headless` implementor is addressable in neither direction as a target — headless
sessions do not enter the registry, so `-n` labels them without making them reachable, and
their corrections stay in the card. First contact with a session the sender did not spawn is
rejected with an error naming that session's `[ref]`, and the resend carries it as
`<name> [ref]`.

Agents must never guess a role-holder from the machine's session list; unrelated sessions
share the machine. Deriving a name from the project and confirming it in `ListAgents` is not
guessing — picking the plausible-looking row is.

### Durable role messages

`tower send <role> <text>` addresses a role, not a session, and stores the message before it
tries delivery. The mailbox is `<git-common-dir>/tower/<project-key>/mailbox/<role>/` and
role registrations are in `<git-common-dir>/tower/<project-key>/agents/`, so every worktree
of the project shares them. Receipt is best-effort, so **cards and handoffs remain the only
authority for whether work happened**.

Exit 0 means delivered to the vendor adapter, 3 means stored with no live role owner, and 4
means stored but the role cannot be woken automatically. Exit 1 after a delivery attempt
means stored but not delivered: the message returns to `queued/`, or moves to
`undeliverable/` after three failed attempts, `redelivery` increases, and the error is
appended to `mailbox/<role>/delivery.log`. Usage errors exit 2 and other errors exit 1. If
the command printed an ID, the message is stored.

Registration is manual. `tower-register <role> --vendor <vendor>` holds the role's lock and
keeps the role live only while it runs, so leave it running, for example in a spare terminal.
Dispatch does not register a role. When it launches the session itself (`--here`,
`--headless`, or the printed or Terminal command), it sets `TOWER_TASK` and
`TOWER_ROLE=implementor-<task-id>`. A session started by hand after `--prep` gets neither.
`tower-inbox` defaults to `TOWER_ROLE`, so a launched session reads
`mailbox/implementor-<task-id>/`. Without manual registration, nothing owns that role, so a
message sent to it is stored with no live owner. Only a
Codex role registered with `--thread <id>` has `wake: native` today. Every other registration
has `wake: none`, because no other vendor has a verified wake adapter.

## Orchestrators without Claude Code plumbing

Any CLI agent (Codex, others) can hold the orchestrator role — the role is these files, not
a vendor feature. Three substitutions apply: instead of SendMessage, mid-flight corrections
are written into the in-flight card under a `## Corrections` heading (implementors re-read
it) and the owner is notified via `tower-notify`; instead of a background loop or file
watcher, the orchestrator processes handoffs when the owner says a PR merged (or the owner
runs `tower-watch`, which polls the in-review cards' PRs, reports each merge, sends its
merge wake once, and reports the send exit code without changing card status), and always
runs the rehydration ritual at session start. Recover a stopped implementor's final handoff
before marking its card merged; escalations from implementors arrive as
`blocked` cards and handoff files rather than live messages, so check for `status: blocked`
during every ingest pass. `tower-init` copies this file into `.tower/PROTOCOL.md` so the
project is self-contained. Skill names differ by install route: a plugin install namespaces
them (`tower:tower-orchestrator`, `tower:tower-implementor`, `tower:tower-flush`); the
`install.sh` route keeps the bare names.

## Roles are disposable

Orchestrator rehydration ritual, in order: register in `.tower/orchestrator` with
`tower-whoami`, then `design.md`, `card-sizing.md` (absent means the card-size defaults above
apply), all cards with status other than `merged`, `learnings.md`, and every handoff listed
by `tower-handoffs`, plus blocked handoffs. After that the session is the orchestrator, regardless of which session
it is or which vendor runs it — the registration is the one step that names a specific
session, which is why retiring the role deletes it. Search `design-archive.md` with `grep`
when a question needs history.

## Tracks — `tracks/<name>.md`

A track is a workstream: a named group of cards with an optional orchestrator. Each track
has one charter at `tracks/<name>.md` under `.tower/`. No command starts a track's
orchestrator yet.

A charter recognizes only four front matter fields: `name`, `title`, `role`, and `approval`.
`name` equals the file stem, which matches `[a-z0-9][a-z0-9-]*`. `title` is nonempty.
`role` may be absent or empty when the main orchestrator plans the track. Otherwise, it
names the track orchestrator's mailbox role. A nonempty role cannot be `.`, `..`, or
`orchestrator`, or contain `/` or `\`.
`approval` is `owner` or `delegated`; a delegated track needs a nonempty role. Duplicate
or other front matter fields are errors. `## Scope` is required and must contain text.
`## Paths` and `## Log` are optional. Each `## Paths` bullet is a normalized,
project-relative ownership path, with the same syntax as a card's `## File ownership`.
The log records dated changes to the charter.

This charter passes `tower tracks`:

```markdown
---
name: docs
title: Documentation
role: orchestrator-docs
approval: owner
---
## Scope

Documentation work for the project.

## Paths

- docs/

## Log

- 2026-11-24: created with approval: owner
```

Only a card's `track:` field assigns it to a track. An absent field or `track: ""` leaves
the card untracked; a bare `track:` is invalid. `## Paths` is a planning hint and never
decides membership. Two tracks may list the same path.

The report path is derived from the name: `tracks/<name>/report.md`. No command writes
this report yet.

Only the owner creates a track, on the orchestrator's proposal. The orchestrator sets
`track:` when it creates each card. When a track is created, it also tags the open cards
that belong to the track once.

Before an orchestrator drafts a card that owns a path owned by any card in another track
that is not `merged`, it adds that card to `depends_on` and tells the main orchestrator.
This includes cards in `draft`, `in-review`, and `blocked`. The main orchestrator decides
the order.

With `approval: delegated`, a track's orchestrator can move its own cards from `draft`
to `ready`. Delegation needs a `role`. It does not cover changing a card's `track:` value
or changing a charter. Delegation does not grant merge authority.

A charter is never deleted while any card names it. Close a track with a dated `## Log`
line. `tower tracks` and `tower-doctor` report a `track:` value that names no charter.

## Reviews — `reviews/T###/fix-<N>.md`

An implementor runs at most three review rounds, so a fix for a round-3 finding has no round
left. A fix check closes that gap. Before a PR merges, the orchestrator has a fresh reviewer
read every commit after the last reviewed commit, and it records the result in
`reviews/T###/fix-<N>.md`, with N from 1. The implementor keeps its own rounds.

**Rule.** The merged head is always a reviewed head. The last reviewed commit is the
`reviewed_commit` of the card's newest record, or, with no record, the commit of the
handoff's last `- Round <N> reviewed` line. The head is reviewed when it equals the last
reviewed commit and the newest record, if any, has `verdict: clean`. When the head equals the
`reviewed_commit` of the newest record and that record says `changes`, no fix check runs until
the head changes or the handoff answers that record.

**Range.** A fix check reads the commits from the last reviewed commit to the PR head. It
reads the PR's full diff from its merge base instead when there is no last reviewed commit (no
record and no round line), the range holds a merge commit, or the last reviewed commit is not
an ancestor of the head (`git merge-base --is-ancestor <last> <head>` exits nonzero).
`from_commit` is the start of the range. When the handoff has the answer line for a `changes`
record and the head did not change, the next fix check reads the same range as that record.

**Cap.** At most three fix checks for each PR, outside the implementor's three rounds. When
the third returns `changes`, the orchestrator notifies the owner and runs no more fix checks
for that PR. It does the same when a fix check returns `changes` on a finding that the
implementor already rejected.

```markdown
---
task: T###
pr: <url>
from_commit: <40-hex>       # start of the range
reviewed_commit: <40-hex>   # the PR head the reviewer read
reviewer: <host> / <agent> / <model>
verdict: clean | changes
date: <ISO 8601>
---

## Findings

- [important] path/to/file:12 — finding, with its evidence
```

Each finding has a severity: `critical`, `important` or `suggestion`. The verdict is `clean`
when no finding is critical or important. A check with no finding says `None.` under
`## Findings`.

**Answer.** The implementor answers a `changes` record in its handoff, under *What was done*,
with one line for each record:

```
- fix-<N> answer: finding 1 fixed in <40-hex commit>; finding 2 rejected: <reason>
```

Findings are numbered by their order under `## Findings` in the record. The line covers every
critical or important finding.

## Protocol version

`PROTOCOL_VERSION` in the tower checkout holds a single integer, bumped only when the format
of a card, handoff, learnings entry or design file changes in a way an older session
misreads. It is not the tower version and does not move when a feature ships.

`tower-init` records both numbers in `.tower/version`:

```
tower x.y.z
protocol 1
```

`tower-version-check` compares the recorded protocol integer against the running tower's and
warns on mismatch. Nothing migrates automatically: a wrong migration corrupts the audit
trail, which is worse than a warning a human acts on. On a mismatch, re-read
`.tower/PROTOCOL.md` — the copy embedded in the project — before trusting any card format.
Only a project scaffolded by a `tower-init` that already had this file has `.tower/version`
at all, so the mismatch warning cannot fire for a project that predates it, and there is no
migration to backfill one.

Protocol 2 adds `ingested_handoff` and replaces commit-time ingestion discovery with content
receipts. When upgrading a protocol 1 project, stop its old role sessions and watcher,
review and update its embedded protocol and card template, then record `protocol 2` in
`.tower/version`. Existing cards need no automatic rewrite: an absent receipt means
unprocessed. Reconcile already-ingested historical handoffs before recording their hashes;
never mark them processed merely because their cards say `merged`.
