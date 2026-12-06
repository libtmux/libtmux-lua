# Contributing

This repository contains the Lua query, transport and package foundation for
libtmux. Domain coverage remains under development.
Complete product compatibility remains unverified.

[AGENTS.md](../AGENTS.md) governs scope and change discipline.
[WRITING.md](WRITING.md) governs prose and commit messages.

## Environment

[.tool-versions](../.tool-versions) pins the development interpreter. The pin
does not define a supported Lua range or promise LuaJIT compatibility.

Install the pinned interpreter with mise:

```console
$ mise install
```

Check the selected interpreter:

```console
$ mise exec -- lua -v
```

The repository's scripts are Lua. They run on LuaJIT, which the bootstrap builds
from a pinned revision, with `luv` for processes; the pinned development Lua
runs only the bootstrap that builds it. LuaRocks 3.13.0, a C compiler, make,
CMake, git, curl, tar, StyLua 2.4.0 and actionlint 1.7.12 are build
prerequisites. Bootstrap runs outside all test loops and may use the network.

Build the tool LuaJIT, the Lua 5.4.9 lint-tool interpreter and the floor
interpreter:

```console
$ mise exec -- lua scripts/bootstrap/bootstrap.lua runtimes \
    luajit 5.4.9 5.1.5
```

Put the tool LuaJIT on `PATH`; every script below runs on it:

```console
$ export PATH="$PWD/.cache/toolchains/luajit-2.1/bin:$PATH"
```

Install the script and unit-test dependencies, `luv` and the lint tools under
the tool LuaJIT:

```console
$ mise exec -- lua scripts/bootstrap/bootstrap.lua rocks \
    dev live lint \
    --lua=.cache/toolchains/luajit-2.1/bin/luajit
```

Install the unit-test and standalone runtime dependencies for the development
Lua. Luacheck 1.2.0 assigns to a loop variable, which Lua 5.5 rejects, so the
lint gate runs it under the 5.4.9 interpreter; this tool constraint does not
change the library's runtime targets:

```console
$ mise exec -- lua scripts/bootstrap/bootstrap.lua rocks \
    dev live
```

```console
$ mise exec -- lua scripts/bootstrap/bootstrap.lua rocks \
    lint \
    --lua=.cache/toolchains/lua-5.4.9/bin/lua
```

Install LuaLS 3.19.1 into the ignored local cache on Linux x86_64, Linux ARM64
or macOS ARM64.

```console
$ mise exec -- lua scripts/bootstrap/bootstrap.lua luals
```

Bootstrap additional interpreters' unit dependencies with the same `--lua`
option. C modules must be built separately for each interpreter ABI. The
scripts keep LuaJIT and PUC Lua 5.1 rocks in separate cache trees, even though
both report the Lua 5.1 ABI. LuaJIT uses the same absolute prefix during build
and installation, following its [installation guide](https://luajit.org/install.html).

Install the accepted Neovim hosts into separate local cache directories. Use
all four pinned versions on Linux x86_64.

```console
$ luajit scripts/bootstrap/bootstrap.lua hosts \
    0.10.0 0.10.4 0.11.7 0.12.5
```

On Linux ARM64, use the pinned Neovim 0.12.5 archive.

```console
$ luajit scripts/bootstrap/bootstrap.lua hosts 0.12.5
```

The bootstrap verifies each official archive's pinned hash, the executable
and its embedded runtime. `--check` verifies cached hosts offline.

## Validation

The runner discovers unit suites and reports whole-process child timings.
Time the invoking command too when recording gate evidence. Test gates are
offline and fail on missing prerequisites; they never install dependencies.

Run a focused inner suite:

```console
$ mise exec -- luajit scripts/check/check.lua unit query
```

Run unit suites, Lua51 formatting, lint, generated-field drift, links, README
examples and whitespace checks:

```console
$ mise exec -- luajit scripts/check/check.lua mid
```

Each README must open with Quick start and close with What it leaves out and
Support and status. Keep each paragraph and list item to about three lines.
Mark every Lua block with the example program it quotes: `<!-- example: path -->`
for a whole file, or `<!-- excerpt: path -->` for consecutive lines of it.

Run the current outer gates: mid checks, owned-tmux integration, independent
artifact builds/imports, LuaLS diagnostics and actual editor completion:

```console
$ mise exec -- luajit scripts/check/check.lua outer
```

Integration includes real luv and Neovim loop ownership, process cancellation,
post-exit pipe draining and metadata byte round-trips. These use the selected
Lua interpreter and its own luv ABI; Neovim uses its embedded runtime. The
suites are luaunit files, `tests/integration/test_<name>.lua`, each of which
starts real tmux servers and runs the paired `tests/integration/<name>.lua`
program under luv and under Neovim. Run one by name:

```console
$ mise exec -- luajit scripts/check/check.lua integration buffer
```

The package gate builds the SCM rock and installs it into its own temporary
prefix. It checks the installed metadata and imports, then runs the pure
query, snapshot, quickstart and complete API examples outside the checkout.
Live examples use private tmux servers. The gate disables network servers
and ambient Lua paths. Missing dependencies fail locally.

```console
$ mise exec -- luajit scripts/check/check.lua package
```

Use the [release candidate check](#prepare-a-version) to validate a numbered
rockspec and retain its artifacts.

Select a specific tmux binary through `LIBTMUX_TEST_TMUX` (`TMUX_BIN` remains
accepted as a fallback; empty or whitespace-only values count as unset). Run
floor/current versions separately and record their actual identities. The
fixture runner handles SIGINT/SIGTERM by unwinding owned resources before exit.
Linux cleanup after the group leader exits uses pidfd group signals. On hosts
without them, the runner can signal the group while it still owns the leader.
After reaping the leader, it checks for an absent group. If it cannot confirm
cleanup, it closes the capture pipes and reports the failure. Cancellation
still exits with the signal's status.
macOS cleanup remains an explicit unverified gate.

Select the floor Lua and a cached Neovim explicitly:

```console
$ mise exec -- luajit scripts/check/check.lua integration \
    --lua .cache/toolchains/lua-5.1.5/bin/lua \
    --nvim .cache/toolchains/nvim-0.10.0/bin/nvim
```

Install the floor and current tmux with the
[mise-tmux plugin](https://github.com/libtmux/mise-tmux/tree/v0.1.0).

```console
$ mise install vfox:libtmux/mise-tmux@3.3a vfox:libtmux/mise-tmux@3.8
```

Set `LIBTMUX_TEST_TMUX` for each run. This runs the control-mode observation
tests on the plugin's tmux 3.8.

```console
$ LIBTMUX_TEST_TMUX="$(mise where vfox:libtmux/mise-tmux@3.8)/bin/tmux" \
    mise exec -- luajit scripts/check/check.lua integration observation
```

Local WSL2 checks are recorded separately from hosted Linux and macOS.
The official Neovim 0.10.0 archive reports
`prerelease="dev"` through `vim.version()` despite its release CLI version;
the bootstrap records both values and verifies the exact artifact checksum.

Compatibility sweeps, live examples, generated reference checks and benchmarks
will extend these commands as their implementations land. The present outer
gate does not establish the full [compatibility matrix](../docs/compatibility.md).

The [field catalog](../data/tmux-fields.json) generates Lua schemas, LuaLS
annotations and the [field reference](../docs/fields.md). Regenerate after
reviewing a catalog change; the mid gate checks drift without network access:

```console
$ luajit scripts/generate/generate.lua fields
```

The [option catalog](../data/tmux-options.json) generates private release
metadata and the [option reference](../docs/options-reference.md). Normal
generation and drift checks are offline:

```console
$ luajit scripts/generate/generate.lua options
```

Check whitespace in unstaged changes:

```console
$ git diff --check
```

Check whitespace in staged changes:

```console
$ git diff --cached --check
```

Report which checks ran and which remain unavailable. Missing or skipped
compatibility, examples and CI evidence remain open gates.

### Clean the checkout

The [justfile](../justfile) removes build output and caches that
`.gitignore` names. `.env` and untracked files stay. Preview what it deletes:

```console
$ just clean-dry
```

Delete it:

```console
$ just clean
```

`just nuke` also removes untracked files, after a confirmation, and still keeps
`.env`.

### GitHub Actions

[CI](workflows/ci.yml) runs on pull requests, pushes to `master` and manual
dispatch. A pull request and a push test only the oldest and newest released
tmux (3.3a and 3.8). The full scope covers the whole table, and runs for a
release ([Publish](workflows/publish.yml) asks for it) and for a dispatch with
`scope=full`. Ubuntu 24.04 jobs run the existing offline gates after a separate
dependency bootstrap:

- Unit suites on every accepted PUC Lua version and standalone LuaJIT.
- Full outer checks at Lua/Neovim floor and current versions, including format,
  lint, generated files, docs, installed rocks and LuaLS completion. The floor
  job runs on the oldest released tmux. The current job runs on the newest on a
  push and a pull request, and on 3.7c in the full scope, where
  `data/ci-matrix.json` pins it.
- The full integration suite, using current Lua and Neovim, on the oldest and
  newest released tmux. The full scope runs it on every accepted tmux release
  from 3.3a, which includes 3.7d and the pinned `next-3.9` development build.
  Those two have no tag, so they build from a branch commit.
- In the full scope, a refusal lane for each release below the minimum (3.0a,
  3.1c, 3.2a and the unpatched 3.3). It runs only the version check tests,
  which assert the refusal and that no requested operation reached the daemon.
  The 3.0a and 3.1c lanes use that release as the client, then repeat the check
  with a 3.3a client in front of the old daemon (`TMUX_CLIENT_BIN`), which
  covers the 3.1 usage error and the 3.0 "too old for client" answer. That run
  must refuse in under half a second (`LIBTMUX_REFUSAL_MAX_MS`), because a
  pre-3.2 daemon holds the client's output open and the probe timeout is
  750 ms.

Jobs retain tool identities, gate output and build diagnostics. Actions use
pinned commits and read-only repository permissions. Setup failures fail the
job; gates do not install missing dependencies. The job deadline includes
bootstrap and does not replace the test-loop budgets below.

CI installs tmux with
[`libtmux/setup-tmux`](https://github.com/libtmux/setup-tmux/tree/96c8f0d575eae62d1c3419ef919b69ecc43f3cac)
(`v0.1.0`), which pins each release archive by checksum, caches the
installation and checks the version it reports. Each matrix cell names its
target in `ref`: the release, or the commit the catalog records for a
development build. To reproduce a build, install that tmux and select it
through `LIBTMUX_TEST_TMUX` when running a gate.
macOS, remaining runtime/host combinations and unfinished product gates stay
open in the [compatibility matrix](../docs/compatibility.md).

### Running CI against any tmux

A `plan` job runs [ci_plan.lua](../scripts/ci_plan/README.md) on
[the option catalog](../data/tmux-options.json) and
[ci-matrix.json](../data/ci-matrix.json) and decides the jobs, so the workflow
lists no version. The catalog's releases
are the table, and the first and last released entries are the edges. A
development build is never an edge. The `required` job passes when the plan and
the matrix succeeded, and is the one check to require.

Run the workflow on any branch, against any tmux version, tag, branch or full
commit of github.com/tmux/tmux. Put the comma-separated list in `tmux-ref`, with
`scope=custom`:

```console
$ gh workflow run ci.yml \
    --ref my-branch \
    -f scope=custom \
    -f tmux-ref=3.6b,master
```

A version that the table pins installs from its release. Any other ref is
resolved to a commit and built from source by `libtmux/setup-tmux`. Each ref
runs the integration suite, or the refusal check for a release below the
minimum.

Name other Lua runtimes or Neovim versions from `data/ci-matrix.json` with
`lua` and `nvim`; they apply to the tmux jobs and multiply with the refs. The
`os` input picks the Ubuntu image. The `tmate` input opens a
[tmate](https://github.com/mxschmitt/action-tmate) session on exactly one job,
before the tests or after a failure. The session admits only the GitHub account
that dispatched the run and ends after 30 minutes. The plan refuses it when the
run has more than one job:

```console
$ gh workflow run ci.yml \
    --ref my-branch \
    -f scope=custom \
    -f tmux-ref=3.6b \
    -f lua=luajit \
    -f tmate=on-failure
```

Run every job a release runs, without tagging:

```console
$ gh workflow run ci.yml \
    --ref my-branch \
    -f scope=full
```

Dispatch runs do not cancel one another or the push run of the same branch.

### Test loops

Measure the whole command, including startup and setup. Libraries should aim
for the target times below.

| Loop | Budget | Target | Scope |
| --- | --- | --- | --- |
| Inner | < 5 seconds | < 2 seconds | Tests for changed code, after each edit. |
| Mid | < 30 seconds | < 10 seconds | Unit tests, lint, generated-file checks. |
| Outer | < 5 minutes | < 60 seconds | Builds, type checks, and full matrices. |

Run the mid loop after each change and before handoff, and the outer loop
before a commit or pull request.

- Keep network access, installs, production builds, browser launches, sleeps,
  and broad corpus scans out of the inner and mid loops.
- Treat a timeout or wait over one second as a structural bug. Use events or
  subscriptions and fix the cause instead of adding sleeps.
- Tag slow tests with a one-line reason and run them in the outer loop.
- If a loop exceeds its budget, remove redundant setup and slow paths before
  adding more tests. Do not raise the budget.
- Keep benchmarks separate: under ten minutes per run and one hour per sweep.

## tmux isolation

Any test or probe that starts tmux must use an explicit socket in a unique
temporary directory named for `libtmux-lua`. Clear inherited `TMUX` and
`TMUX_PANE` values in the child environment. Never use the default server of
the developer's `TMUX_TMPDIR`; only a test of how a connection chooses its
server starts one, and only on the sandbox's own default socket, below.

Clean up only the server and files owned by that run, including on failure.
Do not stop servers or remove directories belonging to another port or to
the developer's sessions. Use real tmux to verify tmux behavior once the
library and its integration tests exist.

A tmux command that names no socket goes to the server an inherited `TMUX`
names, and otherwise to the default socket under `TMUX_TMPDIR`. The
[test sandbox](../tests/support/sandbox_host.lua) removes `TMUX`, `TMUX_PANE` and
every `LIBTMUX_SOCKET*` variable and sets both `TMUX_TMPDIR` and
`LIBTMUX_TEST_SANDBOX` to an owner-only `libtmux-lua-sb-` directory, so a test
that forgets `-S` finds nothing.

`scripts/check/check.lua`, `scripts/package/main.lua` and
`tests/run_integration.lua` enter the sandbox, and their children join it. The
[tmux fixture](../tests/support/fixture.lua) clears `TMUX` and `TMUX_PANE` from
its process and refuses to start a server outside the sandbox. A program that
calls `Runtime:start_server` makes its server's directory under `TMPDIR`, or
under `/tmp` when `TMPDIR` leaves no room for a socket path. A new entry point
that starts tmux must enter the sandbox or be started by one that did.

Plain Lua cannot change its environment, so `tests/run.lua` only checks: it
exits with status 2 unless a parent made the sandbox. Run unit suites through
`scripts/check/check.lua`.

The sandbox goes under `TMPDIR`, or under `/tmp` when `TMPDIR` is too long for
a socket path. The fixture creates its directory inside that sandbox. At exit,
the process that made the sandbox fails the run if a socket is
left anywhere in the sandbox, even when every test passed, whether tmux chose it
for a command that named none or a test named it with `-S`. It stops each server
with `tmux -S <socket> kill-server`, then connects to confirm nothing answers. A
server that still answers keeps the directory, which the failure names.
`OwnedServer:stop` does the same for its own directory. Refusals and failures
name variables, sockets and directories, never the values of environment
variables.

The [canary](../tests/integration/test_sandbox.lua) shows that a client naming no
socket looks only under the sandbox. Two more tests check the guard without
tmux, using a [recording stand-in](../tests/support/recorder.lua) that writes
arguments and variable names, never values: the
[sandbox host](../scripts/check/tests/test_sandbox_host.lua) test in the mid loop,
and the [canary runner](../tests/integration/test_canary_runner.lua) test with
the integration suite, to keep the mid loop small. Prove a change to the guard
that way before running a suite.

`Runtime:connect` with no `socket_path` reads `LIBTMUX_SOCKET_PATH`, then
`LIBTMUX_SOCKET`, and otherwise leaves the server to tmux, so a program run by
hand with neither set reaches the server you work in. The sandbox clears both
variables, and tests that connect name their own socket or set a variable in a
child process they start. tmux leaves its socket file behind when a server
exits, and the tree check counts it, so a test that starts a server on the
default socket stops it, waits for it to exit and removes the file, as
[the default-socket test](../tests/integration/test_socket_default.lua) does.

A program that needs a server of its own starts one with `Runtime:start_server`
and ends it with `OwnedServer:stop`. The [API examples](../examples/api/README.md)
do this by default. Run one by hand:

```console
$ lua examples/api/new_session.lua
```

## Pull requests

Keep one subject per pull request and one logical change per commit. Describe
the resulting behavior, why it matters, and the checks actually run. Include
elapsed time and any unverified compatibility claims. Update documentation
when observable behavior changes.

## Releases

Releases are numbered `0.1.N`: `0.1.0`, then `0.1.1`, `0.1.2` and so
on, with no alpha or other prerelease tag unless the maintainer asks for one.
The API is not settled, so a release may change or remove exported
identifiers; the changelog marks each break. The release covers the
implemented core, with the limits recorded in the
[compatibility matrix](../docs/compatibility.md).

### Prepare a version

Add user-visible changes under `Unreleased` in [CHANGES.md](../CHANGES.md).
Then run this from the repository root:

```console
$ luajit scripts/release/main.lua prepare 0.1.1-1
```

The command uses [LuaRocks new_version](https://github.com/luarocks/luarocks/blob/v3.13.0/src/luarocks/cmd/new_version.lua)
to generate a versioned rockspec from the development rockspec. It updates
`release.json`, `libtmux._VERSION` and the changelog heading. It does not commit,
tag, push or publish. Existing versioned rockspecs stay in the repository.
Date the prepared changelog heading when cutting the release; leave
`Unreleased` in place for later changes.

Check those files without changing them:

```console
$ luajit scripts/release/main.lua prepare --check
```

Check that the changelog opens with the name of its rock and holds an
`## Unreleased` section. The generated gate and the publication guards run
the same check:

```console
$ luajit scripts/release/main.lua changelogs
```

`0.1.N` is the source/runtime version; `-R` is the rockspec revision.
Source changes advance the source version, for example from `0.1.0-1` to
`0.1.1-1`. Packaging-only fixes advance the revision to `0.1.0-2`, keeping the
source tag `v0.1.0`. These follow the
[LuaRocks version rules](https://github.com/luarocks/luarocks/blob/main/docs/rockspec_format.md).

Run the timed mid and outer gates documented above. To retain the candidate
and its SHA256 checksums, choose an empty output directory:

```console
$ luajit scripts/package/main.lua \
    --release \
    --output dist
```

This checks the actual source rock and records the checkout commit, dirty
state and source method in `candidate.json`. Local candidates are explicitly
marked `local-fixture`. PR CI rehearses an untagged candidate and retains a
`release-candidate` artifact. It checks the exact release tag, including
`rocks/VERSION-REVISION` for a packaging revision. Tag pushes validate the
public source and retain the artifacts publication uses.

### Configure publishing

The publisher is [tony](https://luarocks.org/modules/tony). Before the first
publication, confirm that `libtmux` is available in the root manifest. The
initial public search found no matching module; that is not a reservation.
Set up a GitHub environment named `luarocks`, restrict it to the intended
release tags, require a
maintainer reviewer, and store that account's key as `LUAROCKS_API_KEY` there.
Do not put the key in files, command examples or PR jobs.

LuaRocks documents [API-key uploads](https://luarocks.org/docs/api), not an
OIDC exchange. The workflow uses a temporary CLI key only in the upload step.
If the account requires a two-factor token for uploads, resolve the supported
CLI/account configuration before releasing; the workflow does not store a
TOTP seed or bypass that requirement. Verify native OIDC support again before
changing this authentication model.

[GitHub attestations](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations)
record artifact provenance. Their OIDC permissions do not authenticate an
upload to LuaRocks. `Publish` uses pinned actions and separate job permissions.
A manual `Publish` run only validates; it never uploads.

### Publish after the preparation PR merges

Start from clean, updated `master`, with its CI passing. Each release
uses the lightweight source tag `v0.1.N`, such as `v0.1.1`; create it at the
reviewed release commit:

```console
$ git tag v0.1.1
```

Push that tag to the public repository to start [Publish](workflows/publish.yml):

```console
$ git push origin refs/tags/v0.1.1
```

The workflow reruns CI at that commit with `scope=full`, so every accepted
tmux release and each refusal lane passes first. It validates the public
source tag and packs its source rock. It checks the installed artifact, then
verifies its checksums again in the protected upload job. That job uploads the
same rockspec and source rock to LuaRocks, then creates a GitHub release with
generated notes, artifacts, checksums and provenance. A version with an
alpha, beta or rc suffix would be marked as a prerelease; `0.1.N` releases
are not. No package is rebuilt during upload.

For packaging revisions, use a separate release tag such as
`rocks/0.1.1-2` at the reviewed packaging commit. Keep the original source
tag unchanged and the Lua sources identical to it. The publishing guard
checks both tag identities. If Lua code changed, prepare a new source version.

### Verify and recover

After publication, install the exact version in a fresh tree:

```console
$ luarocks install \
    --tree .cache/release-install \
    libtmux 0.1.1-1
```

Download the release assets and verify their checksums:

```console
$ sha256sum --check SHA256SUMS
```

Verify the source rock's GitHub provenance:

```console
$ gh attestation verify libtmux-0.1.1-1.src.rock \
    --repo libtmux/libtmux-lua
```

With `unzip` and `rsync` available, copy the verified download and a local
rebuild of the same version to `published.src.rock` and `rebuilt.src.rock`
in one directory. Use a filesystem that preserves permissions and symlinks.

```console
$ (
    rock_compare=$(mktemp -d) || exit
    trap 'rm -rf -- "$rock_compare"' EXIT
    unset UNZIP UNZIPOPT
    unzip -q published.src.rock -d "$rock_compare/published" &&
        unzip -q rebuilt.src.rock -d "$rock_compare/rebuilt" &&
        rsync --recursive --links --perms --checksum --dry-run \
            --itemize-changes --delete \
            "$rock_compare/published/" "$rock_compare/rebuilt/"
  )
```

The dry run lists differences in file contents, permissions and symlink
targets. A `*deleting` line marks a path found only in the rebuild. A match
prints nothing. Exit status 0 means the dry run completed, even if it
listed differences. The command removes the temporary extracts on exit.

ZIP timestamps can change the archive checksum even when the extracted
files match. The checksum and provenance checks above verify the downloaded
archive.

LuaRocks rejects a duplicate package version. Never use `--force` or move a
published source tag. If the rockspec uploaded but its source rock did not,
inspect the registry state and the retained artifact before doing anything
else. Recover through LuaRocks' documented `upload_rock` endpoint using the
unchanged validated artifact and existing version ID, or publish a corrected
rockspec revision through review. Do not rerun the entire upload with force.

If LuaRocks succeeded but creating the GitHub release or attaching assets
failed, verify the registry files, create the release if needed, and attach
the retained assets; do not re-upload the package. The native uploader's
duplicate rejection is intentional.

## Repository metadata

[repository.json](repository.json) records the desired visibility, default
branch, description, topics, and issue labels for both GitHub repositories.
GitHub does not apply this file automatically; apply metadata changes through
the GitHub CLI or API and verify both repositories afterward.

- `origin`: [libtmux/libtmux-lua](https://github.com/libtmux/libtmux-lua).
- `tony`: [tony/libtmux-lua](https://github.com/tony/libtmux-lua).

The organization repository is public; the personal repository is private.
They are independent, with `master` as the default branch. The personal
repository is not a GitHub fork. Push only to `origin`.
