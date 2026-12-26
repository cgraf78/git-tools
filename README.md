# git-tools

[![Tests](https://github.com/cgraf78/git-tools/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/cgraf78/git-tools/actions/workflows/test.yml?query=branch%3Amain)
[![License](https://img.shields.io/badge/license-MIT-67ac09)](LICENSE)
[![Bash](https://img.shields.io/badge/bash-%3E%3D3.2%20%283.2%20not%20CI--tested%29-blue)](#install)
[![Platform](https://img.shields.io/badge/platform-Linux%20%7C%20macOS%20%7C%20WSL%20%7C%20Termux-lightgrey)](#install)

Plain-Git subcommands for a GitHub pull-request workflow. Open, watch,
restack, and land pull requests and PR stacks, then clean up local branches
only when their work provably landed.

- **Stacks without a new model.** A stack is ordinary branches and ordinary
  pull requests, each based on its parent's branch. `git pr-land-stack` lands
  it parent to child and rebases each child onto the base as it goes, so
  squash-merged parents don't conflict. There is no stack metadata, no commit
  trailers, and no server: it works from what Git and GitHub already show.
- **Cleanup that won't eat work.** By default, `git cleanup-repo` deletes
  squash-, rebase-, and cherry-pick-merged branches only with exact proof that
  their work landed on the base branch. With `--remove-worktrees` it also removes
  their linked worktrees, but only clean ones whose commits are reachable
  elsewhere.
- **Built for scripts and agents.** `git pr-checks` and `git pr-ready` have
  stable `--porcelain` output, and `git pr-checks` and `git pr-watch` exit 8
  while checks are pending, so a caller can tell pending from failed without
  parsing prose.

Runtime support requires Bash 3.2 or newer and Git 2.29 or newer. The
`git pr-*` commands also need an authenticated [`gh`](https://cli.github.com/);
see [Requirements](#requirements) for the rest.

## Quick start

Install the commands into `~/.local/bin` (which must be on `PATH`), along with
their man pages and shell completions:

```sh
curl -fsSL https://raw.githubusercontent.com/cgraf78/git-tools/main/install.sh | bash
```

Then, from a branch with commits in a GitHub repository:

```sh
git pr-open --fill          # push the branch and open a pull request
git pr-watch --wait         # wait until checks are green or need action
git pr-land 123             # merge pull request #123 and sync the local base
git cleanup-repo --dry-run  # preview which merged local branches would go
```

`git pr-watch` prints one line per pull request and a result line, and its
exit status says the same thing. For two merged pull requests:

```text
$ git pr-watch 100 99
pr=100 state=done reason=merged head=895f32b3cf1c
pr=99 state=done reason=merged head=d8ffcd30d49b
result: 0 reason=merged prs=100,99
```

[Install](#install) covers clone-based installs and custom destinations.
Every command has `-h` usage text and a man page (`git pr-land --help`).

## Commands

| Group | Command | What it does |
|---|---|---|
| Pull requests | [`git pr-open`](#git-pr-open) | Push the current branch and create a pull request without prompts |
| | [`git pr-submit`](#git-pr-submit) | Turn commits made on the default branch into a pull request with auto-merge queued |
| | [`git pr-checks`](#git-pr-checks) | Summarize a pull request's checks |
| | [`git pr-ready`](#git-pr-ready) | Check whether a pull request is open, non-draft, conflict-free, and green (or in a repository without CI) |
| | [`git pr-watch`](#git-pr-watch) | Report whether pull requests are done, need action, or are pending; optionally wait |
| | [`git pr-land`](#git-pr-land) | Verify and merge one ready pull request, then sync the local base |
| Stacks | [`git pr-stack`](#git-pr-stack) | Discover the linear stack connected to a pull request |
| | [`git pr-sync-stack`](#git-pr-sync-stack) | Restack every pull request in a stack without merging |
| | [`git pr-restack`](#git-pr-restack) | Rebase one pull request's branch onto a base and push it |
| | [`git pr-land-stack`](#git-pr-land-stack) | Land a ready stack parent to child |
| Repo hygiene | [`git cleanup-repo`](#git-cleanup-repo) | Update the base and delete local branches proven merged |
| | [`git branch-audit`](#git-branch-audit) | List local branches with merge state, age, and pull request |
| | [`git worktree-audit`](#git-worktree-audit) | Report every worktree's branch, dirty state, and pull request |
| | [`git stash-audit`](#git-stash-audit) | List, show, or drop stashes, including ones whose branch is gone |
| Other | [`git repo-state`](#git-repo-state) | Print a read-only report of branch, upstream, worktree, and pull request state |
| | [`git resolve-base`](#git-resolve-base) | Print the point the current branch diverged from |
| | [`git absorb-and-rebase`](#git-absorb-and-rebase) | Fold staged fixes into earlier commits with `git-absorb` |

A sourceable [shell integration](#interactive-shell-workflows) adds fzf
pickers and worktree helpers for Bash and zsh.

The sections below are the full reference for each command.

### `git pr-ready`

Checks whether a GitHub pull request is open, non-draft, conflict-free, and has
passing checks, or no checks in a repository that runs no CI (`no-ci`, as in
`git pr-land`).

```sh
git pr-ready
git pr-ready 123
git pr-ready feature/my-branch
```

Use `--porcelain` for stable `key=value` output that other scripts can compose:

```sh
git pr-ready --porcelain
```

### `git pr-checks`

Summarizes GitHub pull request checks with stable aggregate output.

```sh
git pr-checks
git pr-checks 123
git pr-checks feature/my-branch --watch
```

Use `--porcelain` for stable aggregate fields and tab-separated check records:

```sh
git pr-checks --porcelain
```

The command returns `0` when checks pass, `8` while checks are pending, and `1`
when checks fail, are cancelled, or are missing.

### `git pr-watch`

Reports whether one or more GitHub pull requests are done (checks green, no CI,
or merged), need action, or are still pending, with one exit status for the set.
A pull request with no checks in a repository that runs no CI (no
`.github/workflows` at its head, base branch, or default branch, and no checks
on either branch tip) is done with reason `no-ci` once its merge state is
`CLEAN`, instead of stalling on `no-checks`.

```sh
git pr-watch
git pr-watch 123 124 125
git pr-watch feature/my-branch
git pr-watch --wait 123 124
```

Each pull request is judged on its current head commit. The newest run of each
workflow replaces older runs on the same commit, and a check counts as green
only once its whole workflow run has finished. A failure while the rest of the
run continues is reported at once; other failures and cancellations are
reported after they have stood for 150 seconds, which leaves room for an
automatic re-run. A workflow that failed to start, or that is waiting for a
maintainer's approval, is reported as such. Right after a push, while GitHub
still shows the previous head, the pull request is pending. With auto-merge
enabled, done means merged, and falling behind the base needs action.

When the token cannot read checks (a fine-grained token on a private
repository, say), `git pr-watch` reads them through the Actions API instead,
which needs `jq` and Actions read access. Check runs from other apps are then
invisible: passing Actions checks count as green only under a `CLEAN` merge
state, and report `checks-partial` otherwise. Without `jq` or Actions access,
open pull requests stall as `checks-unreadable`; `git-pr-watch(1)` lists the
limits.

Output is one `pr=<n> state=<done|action|pending|stall> reason=<reason>
head=<oid>` line per pull request, then details for pull requests that need
action (failing checks and a command for each failed job's log), and a final
`result:` line. A run takes at most 20 pull requests, all from the current
checkout's repository. The test suite needs `jq` and skips without it.

So that other tools, such as agent hooks, can tell whether a pull request is
being watched or has finished, `git pr-watch` keeps small state files under
`$XDG_STATE_HOME/git-tools/pr-watch/` (`~/.local/state/...` by default); their
layout is a stable interface described in `git-pr-watch(1)` under STATE FILES.
`git pr-land` runs a one-shot `git pr-watch` after each merge, so a landed pull
request is recorded as merged there too. `GIT_PR_WATCH_STATE=0` turns them off.

With `--wait`, it keeps checking (every 60 seconds by default) until a pull
request needs action, every pull request is done, or the ones left are stalled
on something outside the pull request, such as a required check that never
reported or a workflow awaiting approval. A failure ends the wait as soon as it
is final, a new head is followed, and the wait stops after six hours
(`--timeout` sets a shorter limit). Run it in the background.

The command returns `0` when every pull request is done, `1` when one needs
action, `8` while one is pending or stalled, `3` when GitHub could not be
read, and `2` for usage, not-found, authentication, environment, and internal
errors.

Clients that support MCP can start `git-pr-watch --mcp` as a local stdio server
on Unix with Python 3.9 or newer. The `watch_pull_requests` tool takes the
absolute `worktree` you pushed from and 1–20 explicit `pull_requests` numbers.
An optional `timeout_seconds` shortens the watch. Configure the client tool
timeout above the watch limit plus time for final queries (21,900 seconds for the
default six-hour watch). The call returns the watcher's exit code and combined
output, including its terminal report, plus elapsed time and a UTC observation
timestamp. The response preserves terminal PR status lines separately and keeps
the last 32 KiB of combined output with a truncation flag. Cancelling the
request, closing the connection, or losing the MCP server stops its watch.
The shell command above needs no Python or MCP client.

### `git pr-open`

Pushes the current branch with upstream tracking and creates a GitHub pull
request without interactive prompts.

```sh
git pr-open --title "Add thing" --body-file /tmp/pr-body.md
git pr-open --title "Add thing" --draft
git pr-open --fill --dry-run
```

Hard-wrapped lines of the body are joined, because GitHub shows every newline
in a pull request as a line break. So a commit message wrapped at 72 columns
can be the body as it is. Code, tables, quotes and hard breaks stay.

The command refuses dirty worktrees, refuses to open from the base branch, and
rejects a stale local base branch when it differs from the exact remote base
OID. Pull request creation and structured default-branch discovery are pinned
to the host and owner/repository derived from the current checkout. Ambient
`GH_REPO` and `GH_HOST` values, a foreign remote named `origin`, and local
remote-HEAD configuration cannot redirect them. The base fetch remote is
validated against that checkout repository, then the exact `refs/heads/<base>`
source is fetched through its validated URL without applying the remote's fetch
refspecs or importing tags. The feature push target is resolved independently;
fork heads are qualified as `owner:branch`, so a base branch tracking upstream
cannot redirect the feature push upstream. OpenSSH `Host` aliases are accepted
when their effective hostname matches the configured repository host. Git SSH
command and variant overrides are rejected because a plain OpenSSH expansion
cannot prove where those transports will go. The feature branch is pushed by
immutable OID through the captured validated URL, then its remote OID is
verified. Upstream tracking is written locally only after the named remote is
revalidated against that captured URL; a concurrent configuration change leaves
the pushed branch intact but aborts PR creation with a tracking-incomplete
diagnostic. The remote head is checked again immediately before creation. After
GitHub returns, the created PR's canonical repository, head and base refs, head
repository, cross-repository state, and head OID must match the requested
topology. A PR created during a server-side race is reported with its URL as an
actionable nonzero state instead of clean success. Composition callers can add
`--expect-head <oid>` and `--expect-repo <host/owner/repository>` leases. These
stop before push when the branch commit or checkout identity has changed since
the caller inspected it.

### `git pr-submit`

Turns commits made directly on the protected default branch into a pull
request, queues squash auto-merge, and returns the checkout to the default
branch:

```sh
git commit -m "Fix typo"
git pr-submit
```

The command requires a clean worktree and an ahead-only default branch. It
fetches the exact remote default-branch object ID, creates a deterministic
`pr/<short-oid>` branch at the local head, and then atomically restores the
local default branch to the fetched object. The existing `git pr-open` command
performs the validated push and PR creation under expected-head, repository,
and base leases. Auto-merge is requested with the exact submitted head object
ID and never uses administrator bypasses, so all required checks and reviews
still apply.

For one commit, its subject becomes the PR title and its body becomes the PR
description. For multiple commits, the configured Git editor opens before any
branch is moved. Its buffer contains every full commit message in chronological
order; edit the first line into the PR title and the remainder into the PR
description. Exiting unsuccessfully, leaving the normalized buffer unchanged,
or saving an empty title cancels without changing local refs or creating a PR.

If PR creation fails after the generated branch is pushed, the command leaves
that branch checked out and names it in the diagnostic, while local `main`
remains restored. If auto-merge is unavailable for the repository, including
on plan-limited private repositories, PR creation still succeeds and the
command reports that manual landing is required. A
failure to queue auto-merge is nonzero but retains and prints the created PR
URL. Generated local branches can be removed after landing with
`git cleanup-repo`.

### `git repo-state`

Prints a read-only repository workflow report: current branch, default branch,
upstream divergence, dirty worktree counts, active operation, stash count, and
current-branch PR details when GitHub data is available.

```sh
git repo-state
git repo-state --porcelain
git repo-state --json
```

The command does not require GitHub access. If `gh` is unavailable or
unauthenticated, local repository state is still reported. When PR data is
available, lookup is pinned to the checkout repository.

`pr: none` means that GitHub knows no pull request for the branch, and
`pr: unknown` that it gave no answer. `--porcelain` and `--json` say `found`,
`none`, or `unknown` in `pr_lookup`. A worktree whose status cannot be read is
an error, never a clean one.

### `git pr-stack`

Discovers the linear GitHub PR stack connected to a target PR and prints it in
parent-to-child order.

```sh
git pr-stack
git pr-stack 123
git pr-stack feature/my-branch
```

Use `--porcelain` for the original tab-separated schema-v1 records that other
scripts can compose. Its nine columns remain fixed as `kind`, `index`, `number`,
`base`, `head`, `ready`, `reason`, `checks`, and `url`. Use `--porcelain=v2`
when exact-operation metadata is required; v2 appends `head_oid`,
`head_repository`, and `cross_repository`.

```sh
git pr-stack --porcelain
git pr-stack --porcelain=v2
```

If a stack branches, contains a cycle, or has multiple same-repository PRs for
one parent head, the command stops instead of guessing a landing order. URL
targets must belong to the current GitHub repository. Discovery fetches one
sentinel beyond its 200-PR safety cap and fails closed instead of returning a
truncated stack. Repository identity is derived with ambient GitHub CLI routing
removed, and every list, view, and checks request is pinned to that identity.
Structured records must keep their number, canonical URL, draft/cross-repository
flags, canonical 40- or 64-digit lowercase hexadecimal head OID, head
repository, and head/base refs internally consistent. Explicit
numeric and URL targets must resolve back to the same pull request number;
branch targets must resolve back to that exact head branch.
The target's independently viewed topology must also match its inventory record;
a concurrent retarget stops discovery instead of yielding a stale stack.

### `git pr-sync-stack`

Restacks every PR in a linear stack, parent-to-child, without merging anything.

```sh
git pr-sync-stack 123
git pr-sync-stack 123 --dry-run
git pr-sync-stack 123 --base main --no-push
```

The command composes `git pr-stack` and `git pr-restack`. Use `--base` to
override only the root PR's base; child PRs continue to rebase onto their parent
heads. Qualified PR URLs and expected topology are preserved between discovery
and every restack. Each child uses its parent's original head OID as the
immutable fork boundary, and every pushed rewrite must match both the local
branch and a fresh GitHub PR record before the next restack begins. In
`--no-push` mode, each rewritten local parent OID becomes the child's exact
local base instead of falling back to a stale remote parent branch.

### `git pr-restack`

Rebases one open PR's head branch onto a target base and pushes with
`--force-with-lease`.

```sh
git pr-restack 123
git pr-restack 123 --base main
git pr-restack 123 --base main --no-push
```

Use `--base` when a parent PR landed and the child should now target the landed
base branch. The command updates the PR base after the local rebase succeeds.
With `--no-push`, it rebases locally and skips remote PR base edits.

Before rebasing, the command separately resolves one fetch URL for the
checkout/base repository and one push remote whose sole effective push URL
matches the structured PR head repository. It requires the live head OID from
that exact push URL to equal the PR record. Named base and fork branches are
fetched as exact `refs/heads/*` sources through the validated base-repository
URL, without named-remote refspecs or tags, and converted to immutable commit
OIDs before rebase. Internal commit handoffs use an explicit `oid:<hex>`
namespace, so hex-looking branch names remain unambiguous branches. The PR head
is fetched directly from the validated head URL and must yield the same OID
before checkout. The push transport is pinned against further Git URL
rewrites and uses an explicit lease. Missing heads, multiple push URLs,
ambiguous remotes, rewrite mismatches, and concurrent updates fail closed.
After pushing, GitHub must report the exact local rewritten OID before the
command edits the PR base.

A rebase leaves merge commits out. The command refuses, before it changes
anything, when a merge commit of the PR holds edits of its own, such as a call
adapted to a renamed function. Plain merges of the base are rebased as usual, and
so are merges that only resolve conflicts, because the rebase stops at the same
conflict again. It does not when it leaves out the conflicting commits, such as
those of a parent that has landed; then the command refuses as well, unless the
parent resolved the conflict in the same way. Git before 2.38 cannot tell these
apart; there the command only prints a note.

Git's rebase overwrites an ignored file, such as a local `.env`, where a commit
on its way tracks that path, and deletes it where a later commit stops tracking
it. The command refuses when the branch, the new base, or a commit in between
has the path of an untracked or ignored file, and names the file.
The checked-out PR branch, `HEAD`, worktree cleanliness, and expected OID are
revalidated after checkout and immediately before rebase and push. The push
source is the captured immutable OID, so checkout hooks or concurrent local ref
updates cannot inject another commit into the force-push.
Credential-bearing HTTP URLs, query/fragment suffixes, unsafe git-config key
bytes, and invalid GitHub owner/repository components are rejected before exact
transport helpers run. SSH usernames in normal `user@host:path` remotes remain
supported.
When called by stack orchestration, the command binds the discovered PR number,
head, head OID, base, head repository, cross-repository state, and canonical URL
at every rebase, push, and base-edit boundary.

A plain rebase replays everything since the merge base, which re-applies a
squash-merged parent's commits and conflicts. Use `--fork <ref>` to name the old
base so its commits are dropped instead (`git rebase --onto <base> <ref>`):

```sh
git pr-restack 123 --base main --fork parent-branch
```

### `git pr-land`

Verifies and merges one ready GitHub PR, syncs the base branch locally, and
deletes the local PR head when every local commit is in what landed. Remote PR
heads are retained and reported for manual cleanup, with their exact OID when a
configured remote maps to the head repository.

```sh
git pr-land 123
git pr-land 123 --method merge
git pr-land 123 --keep-branch
```

The default merge method is `squash`. The command refuses draft PRs, merge
conflicts, non-passing checks, and local base branches that cannot fast-forward.
A PR with no checks lands only when its repository runs no CI for the head
being landed (no `.github/workflows` at that head, the base branch, or the
default branch, and no checks on either branch tip), with a note saying so.
CI that runs without workflow files, is not required, and reports on neither
branch tip is not seen. Anything that puts checks on a branch tip (GitHub
Pages built from a branch, Dependabot version updates, an installed checks
app) counts as CI, so such a repository's PRs with no checks are refused as
before.
Right after a sibling PR lands, GitHub reports the merge state as `UNKNOWN` for
a while, so the command reads it again for up to 30 seconds. A PR that is behind
its base is refused with `next:` lines naming the `gh pr update-branch` command
and the `git pr-watch --wait` run to follow before landing again. When the token
cannot read the PR's checks, they are read through the Actions API as in
`git pr-watch`; a failed read refuses the landing.
URL targets are repository-qualified before PR lookup, so a same-number PR URL
from another repository cannot redirect the merge. Numeric and branch targets,
checks, merge, and post-merge verification are also pinned to the checkout
repository regardless of ambient GitHub CLI routing.
Returned structured data must bind the requested number to its canonical URL
and describe a coherent same-repository or fork head before any merge begins.
The base fetch URL is validated against the checkout repository before the
irreversible merge. Preflight and post-merge synchronization fetch only the
exact `refs/heads/<base>` source and merge its captured OID; named-remote
refspecs, tracking refs, and colliding tags are not trusted. Stack-driven
landing revalidates the discovered topology
immediately before merging, and post-merge verification remains bound to that
same PR number and topology. The merge request is pinned with GitHub's
`--match-head-commit`, and an exactly mapped live remote head must equal the
structured PR head OID.
The local base is synchronized under the same rules as `git cleanup-repo`: it
is fast-forwarded in the worktree that has it checked out, the main worktree
may switch to it, and a linked worktree never does, advancing only the base ref
when nothing has it checked out. Any update to another checkout is reported.
Neither the switch nor the fast-forward overwrites an ignored file (a local
`.env`) with a newly tracked one; the base is then left for you, and the
diagnostic says the PR already merged. The command refuses before merging when
the worktree that would receive the base has local changes or an active
operation, or when a rebase or bisect reserves the base. A base checked out in
a main worktree whose files live outside its Git directory (such as a
`core.worktree` dotfiles checkout), or in one that `gitTools.managedCheckout`
names, is never touched or inspected; it is reported with a `not updating`
message, and the tool that manages it brings it up to date. The command refuses to run, before
merging, in a main checkout that Git reaches only through
`GIT_DIR`/`GIT_WORK_TREE` or `core.worktree` (a dotfiles checkout of `$HOME`,
which a Git launcher may route any directory into): land from a linked worktree
of that repository instead. Checkouts whose `.git` directory or file leads back
to their Git directory, including separate Git directories and submodules, are
not affected. A dry run makes the same local checks and, where the real run
would refuse, reports `would refuse: <reason>` and exits 1 instead of
describing a landing. If GitHub reports an error after completing the
server-side merge, the command rechecks structured PR state and identifies any
remaining work as incomplete cleanup instead of incorrectly reporting that the
merge failed. After a successful merge, the local PR head is deleted when it is
exactly the landed head, or an earlier snapshot of it that tracks the PR head,
through the same engine as `git cleanup-repo`: a clean linked worktree holding
it is removed first, while the current worktree, a worktree with local content
or an active operation, or one a process is using keeps the branch. A local
head with commits the landed head lacks is kept and reported. Git has no
portable primitive that serializes branch deletion with a checkout that already
resolved the ref, so deletion is also refused while any worktree of the
repository holds an index or HEAD lock, which a checkout in progress does. Use
`--keep-branch` to keep the local head and its worktree. Right after the merge
is verified, the command runs a one-shot `git pr-watch` on the PR so its state
files record it as merged. A run that does not report the merge is retried
once; if the merge is still not reported, the command prints
`git pr-land: next: git pr-watch <n>` on stderr, and running that `git pr-watch`
later records it. Neither case changes the exit status. Remote deletion stays
manual: a repository-scoped open-PR query cannot prove that a fork head is
unused by PRs targeting another base repository, and a new consumer can appear
after any query.

### `git pr-land-stack`

Lands a linear stack of ready GitHub PRs from parent to child.

```sh
git pr-land-stack 123
git pr-land-stack 123 --method merge
git pr-land-stack 123 --dry-run
```

The command composes `git pr-stack`, `git pr-land`, and `git pr-restack`. It
refuses the whole stack before merging anything if any PR is not ready, or when
run in a checkout that `git pr-land` refuses to land from. URL
targets and every discovered PR must belong to the current GitHub repository.
Qualified URLs are retained across stack, land, restack, and readiness polling
handoffs.
As each parent lands, the next child is restacked onto the root base branch
before it is landed. The child is first moved to that base on GitHub, unless
GitHub already did so because the repository deletes the branches of merged pull
requests. A run that stops later therefore never leaves the child on the landed
parent's branch. The restack passes the just-landed parent's original head
OID as `git pr-restack --fork`, so squash-merged parent commits drop out cleanly
instead of conflicting
when they are replayed onto the root base. This works for every merge method.
After each restack, the next expected topology accepts the rewritten head OID
only when it matches both the local branch and a fresh GitHub PR record.
Each parent is landed with `--keep-branch`, because the next restack still
needs its head; the final PR's local head is deleted as `git pr-land` would,
and running `git cleanup-repo` afterward removes the landed parents. Each
landing records its merge in `git pr-watch` state as `git pr-land` does. Remote
heads are
retained for manual cleanup. Stack topology uses
repository identity as well as branch names, so a same-named fork head cannot
be mistaken for a base-repository parent. Cycles and ambiguous parents fail
closed.
Every land and restack handoff re-reads the live PR and requires its
mutation-relevant topology to match the expected stack state. Retargeting during
discovery, a parent action, or readiness polling stops before the next mutation,
except that a landed parent's child may move to the root base.
A stack whose root targets the unchanged branch of an already merged PR is
refused with the command that moves it, because landing it there would not reach
the base its parent went to. A branch that PRs were merged into before, such as a
long-lived `develop`, is not refused.

### `git branch-audit`

Lists local branches with their state relative to the default branch: last
commit age, ahead/behind counts, merged-into-default status, and the open PR
number when GitHub data is available. The default branch is the reference point
and is omitted from the listing.

```sh
git branch-audit
git branch-audit --porcelain
git branch-audit --base main
```

Use `--porcelain` for stable tab-separated `branch` records (name, merged,
ahead, behind, PR number, commit timestamp, a `gone` flag for deleted
upstreams, the proof kind, and the branch's full OID) that other scripts can
filter. New fields are only ever appended.

PR lookup is best-effort: when `gh` is missing or unauthenticated, the audit
still reports local branch state and omits PR numbers.

A branch counts as merged when its pinned tip is an ancestor of a pinned default
branch snapshot or exact replay evidence exists. For a squash merge, patch IDs
locate transitions on the default branch's first-parent history after the
branch merge base, including merge-commit transitions. The branch's raw net
delta must exactly equal the candidate's first-parent-to-commit delta. A later
mainline edit therefore does not erase an exact historical squash proof.
Multi-commit rebase and cherry-pick matches require every commit's patch ID and
the exact net delta in the pinned default snapshot. Raw comparisons include
full object IDs, types, modes, paths, and deletions, so
patch-ID-equivalent but byte-distinct content does not count as merged. A
branch whose complete tree equals a snapshot on the default branch's
first-parent history also counts as merged (`tree-landed`). These are the
local proofs `git cleanup-repo` uses. Cleanup can additionally use network
pull request evidence and an age limit, so it may delete or keep a branch the
audit reports differently.

The audit only reports. The former `--drop-merged`, `--yes`, and `--dry-run`
options, which listed cleanup candidates without deleting them, were removed;
preview cleanup with `git cleanup-repo --dry-run` instead.

### `git cleanup-repo`

Resolves the remote's fetch endpoint, fetches the exact base ref (the remote's
default branch unless `--base` names another), then deletes stale local
branches whose exact OIDs are proven merged.

```sh
git cleanup-repo
```

By default the command deletes local branches that are already merged into the
base branch. This includes squash-, rebase-, and cherry-pick-merged branches:
patch IDs locate candidates, but exact raw-delta evidence is also required. A
squash candidate must be a transition after the branch merge base on the pinned
base's first-parent history. Its first-parent-to-commit delta must exactly match
the branch's net delta; this also covers transitions introduced by merge
commits. Later mainline edits do not erase that historical proof; byte, mode,
path, deletion, or gitlink differences still reject it. Multi-commit rebase and
cherry-pick matches retain an exact-current-snapshot check. A branch whose
complete tree equals some snapshot on the base's first-parent history also
counts as merged (`tree-landed`): a stacked landing can bring a branch to the
base through several commits that neither detector matches, yet every byte of
the branch is then recoverable from mainline history. When `gh` and `jq` are
available and the remote is on GitHub (github.com, or another host `gh` has a
credential for; an SSH Host alias remote such as `work:owner/repo` resolves
through `ssh -G`), a branch whose tip belongs to a merged pull request on the
base also counts (`merged-pr`): the PR's own commit list must contain the tip
and its merge commit must be in the pinned base, so an earlier snapshot of a
squash-merged PR is recognized. An open PR containing the tip, or named after
the branch, keeps it (`open-pr`). Missing tools, a host `gh` has no credential
for, and `--no-fetch` leave this evidence out; a failed lookup keeps the branch
(`pr-unknown`). The complete branch and upstream-state inventory is validated
before the first mutation. Each candidate is rechecked before deletion, and the
ref is deleted only if it still has the exact proven OID. Use `--gone` to also
select branches whose own remote branch (the same name on a real remote) is
gone. A branch that tracks a different branch, such as the base it was cut from,
is never selected that way, because its upstream's deletion says nothing about
its own commits; neither is one whose upstream was a default branch (`main`,
`master`, `trunk`, or the branch the remote's recorded `HEAD` names), since a
default branch disappears when it is renamed, not after landing. A gone upstream
says the remote branch was retired, not that every local commit reached it, so
with pull request evidence `--gone` also keeps a branch whose tip GitHub has
never seen (`unpublished`: it holds commits made after the remote branch went)
or whose lookup failed (`pr-unknown`). For a github.com remote, or a host `gh`
holds a credential for, that means `--gone` deletes nothing it cannot prove
otherwise while its pull request lookups fail (offline, or logged out of
github.com; logging out of another host removes its credential, and with it
the evidence). It also counts as a failed lookup when a setting hides where a
github.com remote really goes (`core.sshCommand`, `ssh.variant`, a `GIT_SSH*`
variable, or an `insteadOf` alias): no lookup is made then, and cleanup says so. Without that
evidence (no `gh` or `jq`, any other host, or `--no-fetch`), `--gone` still
deletes such a branch and drops its unpushed commits. Symbolic refs under `refs/heads` (an alias such as
`master` pointing at `main`) and the branches they point at are never deleted.
The command deliberately does not run configured fetch or prune mappings;
refresh other remote-tracking state separately when needed.

Base updates do not depend on configured fetch refspecs or short ref names. The
command pins exactly `refs/heads/<base>` from the resolved endpoint, fetches it
without tags or remote-tracking ref updates, validates its native SHA-1 or
SHA-256 object ID, and checks the local fast-forward relationship before
changing anything. It then creates or fast-forwards the base using that same
OID. A divergent base fails before the current branch or local base is changed.
Where the update happens depends on which checkout owns the base, and cleanup
says so whenever it updates a checkout other than the one it runs in:

- If the current checkout has the base checked out, or no checkout has it and
  cleanup runs from the main worktree, cleanup switches to the base there and
  fast-forwards it with `git merge --ff-only`. The exception is a main checkout
  that Git reaches only through `GIT_DIR`/`GIT_WORK_TREE` or `core.worktree`,
  such as a dotfiles checkout of `$HOME`: cleanup never switches or merges
  there, even when it runs there, and plans the base like a linked worktree
  would. Branches already merged into its local base are still deleted.

- If another worktree has the base checked out, the base is fast-forwarded
  there with `git merge --ff-only`. A worktree that has local changes or an
  active operation, cannot be inspected, or refuses the fast-forward (for
  example over an untracked file `status.showUntrackedFiles` hides) is left
  alone, and cleanup proves merges against the unchanged local base.

- A main worktree whose files live outside its Git directory, such as a
  dotfiles checkout with `core.worktree` set or a bare repository used through
  `GIT_DIR` and `GIT_WORK_TREE`, is never updated from another checkout. Its
  own tooling may validate, back up, or normalize what it checks out, so
  cleanup reports `not updating <base> in <path>` and leaves it alone. A bare
  repository counts as having its HEAD branch checked out when it has an
  index; remove a leftover index (for example from converting a clone to a
  bare repository) if no work tree uses it.

- A main worktree that `gitTools.managedCheckout` names is never updated either,
  by cleanup or by `git pr-land`, whichever checkout they run in. Set it for an ordinary clone whose
  files are in use where they are, such as one a dotfiles manager links into
  `$HOME`: moving it without that manager would show changed files before the
  links of the new files they need. The value is an absolute path or a pattern
  of one, may start with `~/`, and can be given more than once:

  ```sh
  git config --global --add gitTools.managedCheckout '~/.dotfiles-*'
  ```

  Both commands still run in such a checkout; they only leave its branch and
  files where they are, and say so. `git pr-land-stack` has to restack in the
  checkout it runs in, so it refuses to start there. Commands whose purpose is
  to change the current checkout, such as `git pr-restack`, still do.

- Otherwise a linked worktree advances only the base ref with a guarded
  `git update-ref`, and only by fast-forward. It never switches to the base, so
  it never releases its own branch for deletion or locks the main worktree out
  of the base.

- If a rebase or bisect reserves the base, a linked worktree leaves the base
  alone, and from the main worktree `git switch` refuses it. A linked worktree
  also leaves the base alone when worktrees cannot be inspected, for example a
  deleted worktree that was never pruned (or is locked), or Git older than
  2.36. Without a local base, cleanup stops instead.

Whenever the base update is skipped, cleanup still exits 0, because it did
everything it safely could, but its final `done; ...` line ends with
`<base> not updated (<reason>)`, and branches it keeps are reported as not
proven against that un-updated local base. Upstream state in those messages
comes from remote-tracking refs as of the last fetch. When a worktree cannot
be inspected, cleanup prints once how to prune it (and unlock it first if it
is locked).

A dry run stops, with exit status 2 and `would refuse: <reason>`, wherever the
real run refuses before changing anything (a dirty worktree, an active
operation, or a local base that cannot fast-forward), instead of describing a
cleanup that would not happen. That includes Git refusing the base switch or
fast-forward because an untracked or ignored file is in the way, which the dry
run predicts by checking for untracked or ignored files at the paths the base
would add.

Dry-run uses isolated temporary object storage, so it leaves no permanent
objects or refs behind. The command retains the single raw configured fetch URL
for both remote inspection and fetch, which lets Git apply any `insteadOf`
rewrite exactly once per operation. Remotes with zero or multiple fetch URLs are
rejected because there is no single endpoint to pin.

Use `--all` to delete every local branch except the base branch regardless of
merge state:

```sh
git cleanup-repo --all
```

Branches checked out or reserved by another worktree are skipped by default.
Use `--remove-worktrees` to remove a linked worktree before deleting its branch.
It never removes the current worktree or the main worktree, so a branch still
checked out in either after the base update is kept. The branch checked out in
the checkout cleanup runs from is never deleted. Only worktrees with no tracked
changes, index-hidden local content, or active
rebase/merge/cherry-pick/revert/bisect operation are eligible, and a worktree
that any visible process (an idle shell or agent session) uses as its working
directory is kept. That check reads `/proc` on Linux and `lsof` elsewhere; when
neither can list working directories, worktrees are kept. Only working
directories count: an editor or build that merely holds files open from
elsewhere is not detected. Unknown untracked
or ignored content still blocks removal, and removal never uses `--force`.
Git's own final clean check is run with untracked files visible, so a file
created after these checks stops the removal even in a repository that sets
`status.showUntrackedFiles=no`. A worktree's HEAD reflog and its own refs
(`refs/worktree/*`, `refs/bisect/*`, `refs/rewritten/*`) go with it, so one
whose reflog or refs hold a commit that no branch, tag, or remote branch
reaches is kept (`unique-commits`). Precisely:

- Always protected: commits held by the worktree's `refs/worktree/*`,
  `refs/bisect/*`, or `refs/rewritten/*` that no branch, tag, remote branch,
  or the stash reaches; none of the exceptions below apply to them.
- Protected: every commit the HEAD reflog names, on either side of any entry
  (a checkout, reset, amend, rebase, or a tool's own `GIT_REFLOG_ACTION`), on
  a branch or detached. Old sides are read from the reflog file itself: after
  gc expires old entries, a surviving entry's old side can be the only record
  of a commit, and Git keeps it alive through that entry. With reftable
  reflogs there is no such file, so a worktree whose HEAD reflog has entries
  is kept (`uninspectable`).
- Not protected, because their loss is accepted elsewhere or they were
  replaced:
  - commits a branch, tag, remote branch, or the stash reaches;
  - commits named by the reflog of a branch that still exists or that the
    same run deletes (an amended, reset, or rebased branch tip): deleting
    that branch, not this removal, drops them, and a dry run judges them the
    same way;
  - the current HEAD's history, which the removal reason covers;
  - the tips of branches the same run deletes;
  - commits whose work is proven in the base by the same proofs that delete
    branches, and the commits they were built on, such as an earlier branch
    of the worktree that was squash-merged and deleted since. Proofs run
    after the cheaper checks; once eight have failed, the rest stay
    protected;
  - commits replaced rather than discarded: an amend, or a rebase step that
    makes a new commit (`rebase (pick)`, `rebase -i (fixup)`, `pull --rebase
    origin main (pick)`, and reword, edit, squash, merge, or continue), moved
    HEAD from the commit to one that is safe. A reset, a rebase's reset or
    abort, or a checkout discards or leaves, so detached work reset away
    (even to a newer `origin/main`) keeps the worktree;
  - clean copies an aborted rebase made (pick, reword, edit, fixup, squash):
    their originals are still on the branch or the tip it returned to. A copy
    excuses only itself, so a conflict resolved and continued before the
    abort, and commits made or amended by hand during it, stay protected.

```sh
git cleanup-repo --all --remove-worktrees
```

Before removing an otherwise eligible worktree, the command can prune three
classes of disposable entries:

- A real top-level directory (or an ignored nested directory) with no
  tracked content whose real, untracked
  `CACHEDIR.TAG` file begins with the standard
  `Signature: 8a477f597d28d172789f06886806bc55` line. A directory holding
  tracked files is a source directory and never counts, so a committed tag
  cannot authorize deleting untracked work. A nested cache with an
  intervening symlink or a nested Git repository is not disposable.
- An ignored `__pycache__` directory containing only regular, ignored
  CPython bytecode for adjacent tracked Python sources. No other files
  inside that directory are authorized for removal.
- A literal top-level entry named by the target repository's local
  `cleanupRepo.worktreePrunePath` configuration.

For example, a repository that intentionally creates a disposable `.cache`
entry in its linked worktrees can opt in with:

```sh
git config --local --add cleanupRepo.worktreePrunePath .cache
```

This setting is deletion authorization. Values must be single top-level names;
absolute, nested, traversal, `.git`, newline-bearing, and path-separator values
are rejected. Global and command-line configuration cannot grant this
authorization. Pruning uses a path-limited `git clean -fdx` for tagged or
explicitly opted-in entries, and individual unlinks for recognized Python
bytecode. It then repeats the
full tracked, untracked, ignored, and index-hidden checks. If unknown content is
already present at preflight, no disposable entry is pruned. Content observed
by the post-prune recheck stops worktree and branch removal. Dry-run reports the
entries it would prune without changing them.

Useful options:

```sh
git cleanup-repo --dry-run
git cleanup-repo --gone
git cleanup-repo --base main
git cleanup-repo --remote upstream
```

Other tools can drive cleanup without changing the checkout they run from.
`--no-update-base` proves merges against the pinned remote base but leaves the
local base, the current branch, and a dirty or mid-operation current checkout
alone. When the base was inferred, from `<remote>/HEAD` (which Git records at
clone time and never refreshes) or the `main`/`master`/`trunk` fallback, and a
fetching run finds the remote no longer has it (it renamed `master` to `main`),
`--no-update-base` follows the remote's own default branch with a note and
keeps the old local default protected like the base. A run that updates the
base stops instead of switching the checkout and suggests `--base <branch>`.
When `<remote>/HEAD` named the missing branch, the note and the stop also
suggest `git fetch <remote> && git remote set-head <remote> --auto`. An
explicit `--base` is never redirected, and `--no-fetch` cannot ask the remote.
`--no-fetch` proves against the existing `<remote>/<base>` remote-tracking ref
as of the last fetch, without network access. A ref that is merely behind keeps
more branches, but if the remote base was rewound since, the ref can still
contain commits the remote dropped, so prefer a fetching run when the base may
have been rewritten. `--worktree <path>` (repeatable, implies
`--remove-worktrees`) limits removal to the listed linked worktrees, so a
caller can apply its own policy, such as an age limit, to which checkouts may
go; an explicit `--remove-worktrees` alongside it still removes every eligible
worktree. `--interface-version` prints an integer that grows whenever the
options, records, codes, or exit statuses gain or change anything a caller
relies on, so a driver can require a version instead of probing for options:

- 1: exit status 3; the `pr-unknown`, `closed-pr`, `symref`, and `submodule`
  codes; the `default-upstream-gone` detail; `pr-unknown` keeping a requested
  retirement; following a renamed remote default branch.
- 2: the `unpublished` and `unique-commits` codes; `pr-unknown` and
  `unpublished` keeping a branch from `--gone` and its worktree from
  upstream-gone retirement; `--min-age` dating a branch whose reflog expired
  by its tip's commit (so `too-new` can carry a commit time); `submodule` also
  covering files in an unpopulated submodule directory.

`--porcelain` prints one record per decision on stdout and leaves only
diagnostics on stderr:

```text
<event> TAB <subject> TAB <code> TAB <detail>
```

| Event | Subject | Code | Detail |
| --- | --- | --- | --- |
| `delete-branch`, `would-delete-branch` | branch | `merged`, `content-merged`, `tree-landed`, `merged-pr`, `upstream-gone`, `all` | proven OID |
| `keep-branch` | branch | see below | see below |
| `remove-worktree`, `would-remove-worktree` | worktree path | its branch's deletion code, or its retirement code | branch, or empty when detached |
| `keep-worktree` | selected worktree path | see below | see below |
| `prune-entry`, `would-prune-entry` | worktree path | `disposable` | entry name |

`keep-branch` codes, with their detail:

| Code | Detail | Meaning |
| --- | --- | --- |
| `merge-unproven` | `upstream-gone`, `default-upstream-gone`, `other-upstream-gone`, `upstream`, or `no-upstream` | no proof; the detail is the upstream state (`default-upstream-gone`: its own upstream was a default branch and is gone, which `--gone` never selects) |
| `open-pr` | PR number | an open pull request contains the tip or is named after the branch |
| `closed-pr` | PR number | no proof, and a pull request containing the tip was closed unmerged |
| `pr-unknown` | empty | no proof, and its pull requests could not be looked up (for example, `gh` failed); `--gone` keeps it too |
| `unpublished` | empty | no proof, and its own upstream is gone, but GitHub has never seen its tip, so it holds commits that were never pushed; `--gone` keeps it |
| `symref` | the aliases' branch names, space-separated | a symbolic ref under `refs/heads` points at it |
| `too-new` | reflog time (the tip's commit time once the reflog expired), or empty when the age is unknown | proven only by ancestry, but younger than `--min-age` |
| `current-worktree` | worktree path | checked out in the checkout cleanup runs from |
| `checked-out` | worktree path | checked out in a worktree cleanup may not remove |
| `main-worktree`, `locked`, `dirty`, `hidden` | worktree path | that worktree must stay |
| `operation` | operation name | the worktree has an active rebase, merge, or similar |
| `submodule` | worktree path | the worktree has a populated submodule, which Git cannot remove, or files in an unpopulated submodule's directory, which status does not show and Git would remove |
| `in-use` | process ID | a process's working directory is in the worktree |
| `unique-commits` | a commit OID | the worktree's own refs (`refs/worktree`, `refs/bisect`, `refs/rewritten`), or its HEAD reflog, hold a commit no branch, tag, or remote branch reaches and no exception excuses (see `--remove-worktrees`) |
| `uninspectable` | worktree path or empty | Git or the process view could not be read |
| `branch-changed`, `reserved` | path or empty | the branch moved or was checked out during cleanup |
| `checkout-in-flight` | lock path | a Git command holds an index or HEAD lock, so a checkout may be in progress |
| `prune-failed`, `remove-failed` | worktree path | the worktree could not be removed safely |
| `ref-delete-failed` | proven OID | the exact ref deletion failed |

Every selected worktree gets exactly one `remove-worktree`,
`would-remove-worktree`, or `keep-worktree` record (two spellings of the same
worktree select it once). A `keep-worktree` carries the code that kept its
branch (or the gate code that kept the checkout) with the same detail as above,
except that `merge-unproven`, `closed-pr`, `pr-unknown`, `unpublished`, and
`symref` carry the branch name. Other `keep-worktree` codes are
`current-worktree`, `main-worktree`, `missing` (the path or its directory is
gone), `not-linked` (not a linked worktree of this repository, including a
subdirectory of one), and `unreachable-head` with the detached HEAD's OID.
`pr-unknown` also keeps a requested retirement that could not confirm that no
open pull request holds the branch. Retirement codes are `requested`,
`upstream-gone`, `closed-pr`, or, for a detached HEAD, its merge proof.

Worktree subjects are the paths Git's worktree list records, and selection
arguments are matched to whole worktrees by those paths. Backslash, tab, and
newline inside a field are written as `\\`, `\t`, and `\n`. Exit status 0 means
every decision was reported, including kept branches and failed removals; 2
means a usage, repository, or remote error, after which printed records may be
incomplete; 3 means the remote base could not be reached or fetched, before any
decision, so retrying with `--no-fetch` is safe. A deletion is reported only
after it succeeded.

```sh
git cleanup-repo --no-update-base --porcelain --worktree ../old-feature
```

A selected worktree whose branch cleanup keeps can still be retired, keeping the
branch, when its own evidence allows: a detached HEAD proven merged, an own-name
upstream that is gone, or, with `--include-closed`, a branch only a closed
unmerged pull request contains; a branch kept as `unpublished` or `pr-unknown`
is not retired on its gone upstream. `--retire-worktree <path>` retires a linked
worktree on the caller's say-so, except a detached HEAD that no branch, remote
branch, or tag reaches, whose commits would become unreachable. Its branch stays
unless cleanup proves it merged, in which case the branch goes as it would for
`--worktree`, and a branch kept for a protective reason (`open-pr`, `too-new`,
or `pr-unknown`, since a request cannot vouch that no open pull request holds
it) keeps its checkout, as does a gate code such as `unique-commits`. With
`--remove-worktrees`, every eligible worktree is still considered; selections
only add their own retirement. Every removal gate still applies, and a worktree
whose HEAD moves during cleanup is kept.

`--min-age <days>` keeps a branch proven only by ancestry that was created or
moved more recently than that: a branch with no commits of its own looks
exactly like one that was fast-forward merged. Its reflog says when; reflog
entries expire (`gc.reflogExpire`, 90 days by default) and leave an empty
reflog, so a branch whose reflog is empty is dated by its tip's commit instead.
That is safe because creating or moving a logged branch writes an entry, so a
new branch at an old commit still reads as new. A branch with no reflog at all
was never logged (with `core.logAllRefUpdates=false`, or created by
`git worktree add -b` in a bare repository), so its age is unknown and it is
kept.

Unless `--no-update-base` is given, the command refuses to run with a dirty
current worktree or an active rebase/merge/cherry-pick/revert. Git cannot
atomically combine worktree reservation checks with ref deletion, so do not
create, switch, or mutate worktrees concurrently with cleanup. The command
rechecks observable state and uses expected-old-OID ref deletion to preserve a
branch that advances during cleanup. It also keeps a worktree whose own index
or HEAD lock is held, and keeps every branch while any worktree holds one,
because a `git switch` in progress holds those locks after it has resolved the
branch it checks out. A lock left behind by a crashed Git keeps branches until
it is removed. Switching to or fast-forwarding the base never overwrites an
ignored file (a local `.env`, say) with a newly tracked one. In the invoking
checkout the command then stops with status 2, back where it started (the
message says so if switching back failed); a base checked out in another
worktree is left not updated, as the summary says. In a sparse checkout Git
would overwrite such a file with only a warning, so the command checks first
there and holds back, possibly also for a path outside the sparse patterns that
Git would have left alone. It also refuses to switch away from a branch with no
commits yet.

### `git stash-audit`

Lists stashes, shows one stash, drops one explicit stash, or drops stashes whose
origin branch can be inferred and no longer exists locally.

```sh
git stash-audit
git stash-audit --porcelain
git stash-audit --show 0
git stash-audit --drop-obsolete --dry-run
git stash-audit --drop-obsolete --yes
```

Obsolete classification is conservative: a stash is obsolete only when Git's
stash subject identifies a local origin branch and that local branch is gone. A
stash made on a detached HEAD has no such branch and is never obsolete.

### `git worktree-audit`

Reports state across every worktree: path, checked-out branch, dirty state,
last commit age, and the open PR number when GitHub data is available.
Worktrees whose directory no longer exists are reported as orphans.

```sh
git worktree-audit
git worktree-audit --porcelain
```

Use `--porcelain` for stable tab-separated `worktree` records (path, branch,
dirty, orphan, PR number, HEAD commit, commit timestamp). Dirty state is
`unknown` for bare or orphaned worktrees, which have no working tree to inspect.
PR lookup is best-effort and degrades to local-only output without `gh`.

Use `--prune-orphan` to prune worktrees whose directory no longer exists. With
`--dry-run` it prints what would be pruned:

```sh
git worktree-audit --prune-orphan --dry-run
git worktree-audit --prune-orphan
```

### `git resolve-base`

Resolves the branch point the current branch diverged from and prints it. The
base ref is inferred in order: the configured upstream, a remote default branch
(`origin/HEAD` and friends), then a local default branch (`main`, `master`, or
`trunk`).

```sh
git resolve-base
git resolve-base --ref
git resolve-base --short
```

By default the merge-base commit (the branch point) is printed. Use `--ref` to
print the base ref that resolution selected instead. It shares its inference
with `git absorb-and-rebase` through the `gt_resolve_base` library function, so
the logic lives in one place.

### `git absorb-and-rebase`

Creates `git-absorb` fixup commits for staged changes, then folds those fixups
with a non-interactive autosquash rebase.

```sh
git add path/to/fix
git absorb-and-rebase
```

By default the command derives the branch base from, in order:

- the branch upstream
- remote default branches such as `origin/HEAD`, `origin/main`,
  `origin/master`, or `origin/trunk`
- local default branches such as `main`, `master`, or `trunk`

Pass an explicit base when the branch point is ambiguous:

```sh
git absorb-and-rebase --base origin/main
```

The command only operates on staged changes. It refuses dirty-but-unstaged
changes when nothing is staged, refuses active rebase/merge/cherry-pick/revert
states, and rolls back partial fixup generation if `git absorb` leaves staged
changes behind. The rebase leaves merge commits out, so the command also refuses
when one of them holds edits of its own, and names the `--base` that keeps them.

## Interactive shell workflows

`share/git-tools/shell.sh` is a sourceable Bash and zsh integration for common
interactive Git and worktree workflows. After installation, load it with:

```sh
. "$HOME/.local/share/git-tools/shell.sh"
```

The integration exports namespaced functions so it can coexist with an
existing shell configuration:

- `git_tools_fzf_branch` selects and switches branches.
- `git_tools_fzf_log` selects and shows a recent commit.
- `git_tools_fzf_status` selects a changed file and opens it.
- `git_tools_fzf_stash` selects and, after confirmation, pops a stash.
- `git_tools_worktree_root` prints the repository's worktree root.
- `git_tools_worktree` creates or enters a branch worktree.
- `git_tools_worktree_list` selects and enters an existing worktree.
- `git_tools_worktree_remove` removes a branch worktree.
- `git_tools_worktree_prune` prunes stale and empty worktree state.

The picker functions require
[`fzf`](https://github.com/junegunn/fzf). `git_tools_fzf_status` uses
`$EDITOR`, defaulting to `vi`. Worktrees live under
`$GIT_TOOLS_WORKTREE_PARENT/<repository>` when that variable is set, or under
`$HOME/worktrees/<repository>` otherwise. Slash-separated branch names use
`__` in their worktree directory names.

Consumers own presentation and local shorthand. Define any of these hooks
before sourcing the integration to customize it without copying the Git
workflow implementation:

```sh
git_tools_fzf_preview() { command fzf --height=80% "$@"; }
git_tools_fzf_pick() { command fzf --height=40% "$@"; }
git_tools_edit_file() { "${EDITOR:-vi}" "$1"; }

. "$HOME/.local/share/git-tools/shell.sh"

gbr() { git_tools_fzf_branch "$@"; }
gw() { git_tools_worktree "$@"; }
```

Hooks survive repeated sourcing, which makes the file safe to load from shell
configuration that may be refreshed in place. The provider intentionally does
not define short names such as `gbr` or `gw`; those remain consumer policy.
See [`share/git-tools/README.md`](share/git-tools/README.md) for the complete
embedding contract.

## Requirements

- Bash
- Git. The commands run the `git` binary in Git's own exec path
  (`git --exec-path`), not whichever `git` comes first on `PATH`, so a
  launcher or wrapper there cannot redirect their repository operations.
  Started by name, they also export `GIT_EXEC_PATH` and put that directory
  first on `PATH`, as Git does for its subcommands. If that binary is missing
  they print a note and use `git` from `PATH`. They never start Git's auto
  maintenance in the repository they work on: they export
  `maintenance.auto=false` and `gc.auto=0` as command-scope configuration
  (`GIT_CONFIG_PARAMETERS`), which also reaches the hooks and editors their
  Git commands run. A push to a remote on a local path can still start
  maintenance in that remote repository. Since Git 2.54 that maintenance
  prunes the registration of a worktree moved without `git worktree repair`
  and idle longer than `gc.worktreePruneExpire` (three months by default);
  cleanup would then no longer see the branch as checked out there and could
  delete it. Run `git maintenance run` yourself when you want maintenance.
- [`gh`](https://cli.github.com/), authenticated for the repository's GitHub
  host, for the `git pr-*` commands; `git repo-state`, `git branch-audit`, and
  `git worktree-audit` also use it when available to show PR details
- [`git-absorb`](https://github.com/tummychow/git-absorb) for
  `git absorb-and-rebase`
- Optional: [`fzf`](https://github.com/junegunn/fzf) for the shell integration
  pickers

## Install

Put `bin/` on `PATH`, or link the command files under `bin/` into a directory
on `PATH`. Git discovers executable files named `git-*`, so the installed
commands are invoked as:

```sh
git cleanup-repo
git absorb-and-rebase
git branch-audit
git pr-checks
git pr-land
git pr-land-stack
git pr-open
git pr-ready
git pr-restack
git pr-stack
git pr-submit
git pr-sync-stack
git pr-watch
git repo-state
git resolve-base
git stash-audit
git worktree-audit
```

For a checkout-backed curl install:

```sh
curl -fsSL https://raw.githubusercontent.com/cgraf78/git-tools/main/install.sh | bash
```

This keeps a durable managed checkout under `$XDG_DATA_HOME` when that path is
absolute, or under `$HOME/.local/share` otherwise, preserving the command
family, shared libraries, shell integration, man pages, and completions on one
revision. It does not use a release asset or copy a second runtime tree. Git
and Bash 3.2 or newer are required.

To choose and manage the checkout yourself instead:

```sh
git clone https://github.com/cgraf78/git-tools.git
cd git-tools
bash install.sh
```

Keep that checkout in place: the installed commands resolve their shared
libraries through the symlinks. Rerunning the curl command safely fast-forwards
its clean managed checkout before republishing every link.

Set `PREFIX` or `BIN_DIR` to choose another command destination. The installer
retargets existing symlinks but refuses to replace real files or directories.
It also links bundled man pages and completions using standard XDG-style
subdirectories under `PREFIX/share`:

```text
share/git-tools/shell.sh
share/man/man1/
share/bash-completion/completions/
share/zsh/site-functions/
share/fish/vendor_completions.d/
```

Override `MAN_DIR`, `BASH_COMPLETION_DIR`, `ZSH_COMPLETION_DIR`, or
`FISH_COMPLETION_DIR` when a shell expects a different local directory. Set
`SHELL_INTEGRATION_DIR` to install the sourceable integration elsewhere.

## Test

Run the complete local test suite:

```sh
test/run
```

The runner uses four workers by default. Set `GIT_TOOLS_TEST_JOBS` to a
positive integer to tune concurrency, or to `1` for serial execution.

Or run a focused suite directly. Each command has a `test/<command>-test`
suite, and shared behavior such as installation, launchers, extras, and shell
integration has its own `test/*-test` suite:

```sh
test/git-pr-land-stack-test
test/shell-integration-test
```

If `git-absorb` is not installed, the test suite verifies the dependency error
path and skips rewrite integration cases.

Suites inject failures with fake `git` programs on `PATH`. `test/run` and the
shared `test/lib/test-temp.sh` therefore export `GIT_TOOLS_TEST_PATH_GIT=1`, a
test-only override that makes the commands use `git` from `PATH`; cases that
test the exec-path lookup unset it.

## License

MIT. See [LICENSE](LICENSE).
