# Changelog

Notable changes to `libtmux`.

## Unreleased

- CI: run the docs preview cleanup when a same-repository pull request closes,
  on `pull_request`, so the closed pull request's preview is deleted. GitHub
  does not start the job on `pull_request_target`.

## 0.2.0alpha2-1

- CI: grant pull-requests: read when Publish calls ci.yml so tag pushes and release validation dispatches start cleanly.

## 0.2.0alpha1-1

- Docs: the README starts with a calculator in a private tmux pane. Run it
  from standalone Lua or Neovim and read the reply over control mode.

- Docs: The API export includes `examples/api/run.sh` for releases that use
  it to start tmux. Readers can run those releases’ examples with the
  supplied script.
- Docs: The API export identifies the numbered rock named by the selected
  checkout’s `release.json`, even when older rockspecs are present.
- Docs: The API reference for `v0.1.0alpha1` can be built from its own Lua
  types. Each release must export the classes and aliases its source declares.
- Docs: Guides and Lua examples appear once when you rebuild the API reference
  or change its output directory. The exporter preserves an existing guide or
  example directory that belongs to another project.
- `libtmux.option_names`, `libtmux.hook_names` and
  `libtmux.setting_descriptor` describe the settings of an exact tmux release.
  Lookups for an unlisted release return `unsupported_version` and name the
  release whose settings are unknown. (#51, #100, #101)
- Runtime: `Runtime:start_server` starts a private tmux server and resolves to
  an `OwnedServer` with its `server` handle, its `socket_path` and `stop()`.
  The server lives in a new directory under `root` (the system temporary
  directory by default), with no configuration, none of the `TMUX`,
  `TMUX_PANE` or `LIBTMUX_SOCKET*` variables, and `exit-empty off`, so it stays
  up until stopped. `stop()` kills the server, waits until nothing answers and
  removes the directory; it fails with `stop_failed` or `leaked_server` rather
  than hide a server that survived. The runtime stops every owned server when
  its body returns, fails or is cancelled. (#103)
- Runtime: `Runtime:with_server(options, body)` runs the body on a private
  server and stops it however the body ends. (#103)
- Runtime requests find tmux on the caller's `PATH` when `binary` is omitted.
  Pass an absolute `binary` to select another build. `Runtime:find_tmux`
  returns the discovered path as a Request. (#109)
- Examples: each program starts and stops its own server, so
  `examples/api/run.sh`, which needed `sh` and `perl`, is removed. Run a program
  with `lua examples/api/connect.lua`. The programs find tmux on `PATH`
  and no longer read `TMUX_SOCKET`. (#103, #109)
- Examples: by default each program starts and stops its own server, so
  `examples/api/run.sh`, which needed `sh` and `perl`, is removed. Run a program
  with `lua examples/api/connect.lua`; `TMUX_BIN` still selects another tmux,
  and `TMUX_SOCKET` is no longer read. (#103)
- Examples: set `LIBTMUX_SOCKET_PATH` to an existing server's socket to have
  `connect.lua` find and print the `work` session there. The example leaves
  that server running. (#116)
- Docs: the README shows `Pane:resize` and `Window:resize` with a new tested
  program, `examples/api/resize.lua`, and links the kill, option and hook
  methods.
- `luajit scripts/check/check.lua package` and `luajit scripts/package/main.lua`
  now build and install the checkout's SCM rock and run its examples. Use
  `luajit scripts/package/main.lua --release` to check the numbered rock.
- Control: `Watch:next` returns `deadline_exceeded` when dispatch or output
  delivery reaches its deadline. Pending output stays available to the next
  read. (#136)
- Examples: The capture example reads its command's reply when the shell
  prints its first prompt after input begins. (#143)
- Runtime: A version refusal during `start_server` or `with_server` stops the
  newly started private daemon when it can be reached. (#132)
- Runtime: Pending pane waits, batches and format-watch teardown can
  continue with one public completion callback slot. (#137)
- Runtime: Requests reject invalid `timeout` or `deadline` values even when
  the other value is valid. When both are valid, the earlier limit applies.
  (#134)
- Runtime: Pane waits distinguish `stale_generation` after an endpoint
  change from a confirmed daemon exit. An interrupted command group keeps
  its partial output and reports an unknown effect. (#135)
- Snapshots: A retained pane with an empty native PID has `pid = query.NULL`
  in pane rows. It no longer prevents reading a live sibling. (#133)
- Settings: Reads of string-backed colour options such as `cursor-colour`
  return the native value without tmux's display quotes. (#138)
- Settings: Option arrays can contain both numeric indexes and named slots.
  A named slot no longer blocks reads of numeric entries. (#139)
- Control: When a layout change closes a pane watch, the diagnostic tells
  callers to open a fresh watch on the live observation. (#148)
- `Observation:watch_pane_lines` reads complete lines with an optional reply
  prefix and a single deadline across intervening output.
- Await `Server:run_program(argv)` for a program’s exit code or signal, terminal
  output and final tmux screen. Await `Server:start_program(argv)` to send text
  or keys to its pane before waiting for it to finish. (#107)
- The Lua API reference keeps names such as `libtmux.NamedLayout` in field
  and return types.
- Docs: the Lua API export uses original source lines and records SHA-256
  digests for its Lua inputs. (#113)
- Runtime: `Server:capabilities()` reports feature support and workarounds
  for the daemon release checked when connecting. (#104)

## 0.1.1-1 (2026-11-01)

- Connect: `socket_path` is optional. Without it, `Runtime:connect` reads
  `LIBTMUX_SOCKET_PATH` (tmux `-S`), then `LIBTMUX_SOCKET` (`-L`), and with
  neither set passes tmux no socket, so tmux picks the server: the one in
  `TMUX` inside tmux, otherwise its default socket. A `socket_path` option
  comes first and leaves both unread, and a blank variable counts as unset.
  `LIBTMUX_SOCKET_PATH` must be an absolute path, as the option must. A call
  that used to fail for lacking `socket_path` now reaches the server tmux
  picks, so a program that must not reach your server passes `socket_path` or
  runs with a sandboxed `TMUX_TMPDIR`. (#75)
- Connect: a connection that names no socket, or names one with
  `LIBTMUX_SOCKET`, reports `invalid_endpoint` when tmux finds no server. A
  socket path whose file outlived its server reports `uncertain_generation`.
  The library still never starts a server. (#75)
- Control: observation attaches to the server the connection reached. (#75)
- Tests: `scripts/check.py`, `scripts/package.py` and the integration runner
  run in a private `TMUX_TMPDIR` with `TMUX`, `TMUX_PANE` and every
  `LIBTMUX_SOCKET*` variable cleared, refuse to run outside it, and fail a run
  that leaves a tmux socket anywhere in it. A test that names no socket finds
  no server. (#74)
- Examples: `examples/api/run.sh` clears the same variables for the program it
  runs, fails when the program leaves a tmux socket in the launcher's
  directory, and needs `perl` to confirm that its server stopped. (#74)
- Docs: describe the field helper's ranked development and release-candidate
  reports, and the environment decoder's exact release table.
- Docs: distinguish connection probes from refused caller operations, and
  describe implemented APIs and Linux CI coverage through the owning guides.
- Docs: the `Server` doc comment lists what is on a server as a capability
  directory. (#82)
- Docs: each rock keeps its own changelog, `libtmux-mcp` and
  `libtmux-workspace` in `packages/*/CHANGELOG.md`. (#79)
- Layouts: a JSON layout needs tmux 3.8 or newer, the first release that
  accepts one. Below 3.8, `Window:layout` refuses it with `invalid_layout`,
  and a literal `select-layout` with a JSON layout is now refused as
  `unsupported` where tmux used to reject it; neither sends a command.
  `Window:layout` otherwise behaves as before on installed releases. (#64)

## 0.1.0-1 (2026-10-25)

- Versions: releases are numbered `0.1.N` from here on, starting with
  `0.1.0`, and carry no alpha or other prerelease tag. The API is still not
  settled, so pin an exact version; the changelog marks each break. The
  contributor guide describes cutting a `0.1.N` release.

## 0.1.0alpha4-1 (2026-10-25)

- Wait: add `Pane:wait_for_text`, which polls the visible screen on every
  supported tmux release and ends with `pane_died`, carrying the text seen so
  far, when the pane or server goes first. (#53)
- Support: `capabilities.json` marks the raw `break-pane` command as refused
  on exactly 3.7 and keeps `repair` for `Pane:break_out` only. (#53)
- Docs: state the released support promise in the compatibility page, name
  the tmux 3.7 requirement for pane-output watches and control observation in
  the README, and link the optional-feature table and `capabilities.json`
  there. (#49)
- Docs: document the limit on commands nested in another command, with
  the releases and failures it affects and the advice for `break-pane` on
  tmux 3.7, and link it from the README Support list. (#52)
- Docs: name 0.1.0alpha1-1 as the last release that supports tmux 3.2a.
  (#52)
- Docs: list the `luv` build prerequisites per platform in the README quick
  start. (#52)

## 0.1.0alpha3-1 (2026-10-24)

- Commands: refuse literal commands that are unsafe on the connected release
  before dispatch, with `unsupported` and effect `not_sent`: named buffer
  deletion and rename below 3.4, custom layouts without a checksum below 3.4,
  `refresh-client -l` below 3.6a (tmux 3.3a can stop when it asks an attached
  terminal for its clipboard, and 3.4 through 3.6 when that client leaves
  before answering), `split-window -p` on 3.4, `break-pane` on exactly 3.7,
  and names containing `:` or `.` on exactly 3.7. Typed operations keep
  working; a typed name containing `:` or `.` on exactly 3.7 now returns
  `unsupported` before dispatch.
  See the [proposal](https://github.com/libtmux/libtmux-lua/issues/32).
  (#36)
- Control: observation needs tmux 3.7 or newer and returns `unsupported`
  before any attachment, process or client on an older daemon. (#36)
- Support: add the `libtmux._internal.support.capabilities` registry, which
  holds the release each optional feature needs and which `Commands`,
  `Control`, named buffer deletion and mirrored layout refusals read, and
  publish it as `capabilities.json` for the documentation site. The registry
  also lists JSON layouts and the capture `trim_empty_cells` and `line_flags`
  options, and their release floors are read from it. (#36)
- Docs: list the packages in the README under linked headings, each with
  reference links and a tested example, and add READMEs for the core package
  and the unpublished MCP and workspace scaffolds.
- Docs: check that README Lua blocks match the example programs they quote,
  that README commands and source links name files that exist, and that each
  README opens with the centered logo of its own package.
- Docs: rebuild the READMEs by task. Each opens with a Quick start, gives
  every API its own linked heading and an example quoted from a program CI
  runs, and ends with what the package leaves out and its support and status.
  The install command names `libtmux` 0.1.0alpha3-1.
- Docs: check that each README opens with Quick start, closes with the
  leaves-out and support sections, keeps paragraphs and list items short and
  defines the link references it uses, and that a Lua block marked `excerpt`
  is a run of consecutive lines from its example program.
- Examples: add `examples/nvim_snapshot.lua`, which the integration suite runs
  in headless Neovim.

## 0.1.0alpha2-1 (2026-10-18)

- Core: require tmux 3.3a, checked against the running tmux server rather
  than the `tmux` executable. Connecting to an older server, including 3.3
  without its patch letter, fails with `unsupported_version` before any
  command runs; upgrade tmux and restart the server after saving its
  sessions. A development build or release candidate is accepted when it
  ranks at or above 3.3a. See the
  [proposal](https://github.com/libtmux/libtmux-lua/issues/31). (#35)
- Core: a server older than tmux 3.2, which cannot answer the version
  probe, and a version report that names no release now fail with
  `unsupported_version` and a message that says to upgrade tmux and restart
  the server, or install the previous release; neither reads as a probe
  failure or as "too old". (#35)
- Core: reading the server's version no longer runs the user's tmux hooks,
  and a control attachment no longer runs `display-message`. (#35)
- Core: commands no longer start a version probe each. The version is read
  once when the endpoint connects, and a server replaced afterwards fails
  with `stale_generation` before any command runs. (#35)
- Releases: support tmux 3.7d, 3.8 and the pinned next-3.9 development
  build in option, buffer, topology and layout operations, including 3.8's
  JSON layouts and the metadata escapes it adds. (#35)
- Types: declare `libtmux.Session`, `Window`, `WindowLink`, `Pane`, `Client`
  and `Buffer` handle classes. Each lists only the methods tmux accepts for
  that kind; `Server:handle` returns the class that matches the record.
- Types: give each option, hook and environment operation its own options
  class, listing only the fields that operation accepts. `run_hook` takes
  `process` alone; `hidden` belongs to `set_environment`.
- Docs: add complete common API examples with private tmux setup and cleanup.
- Docs: show the `Server:handle` description on `handle`, not on `command`.
- Docs: describe `libtmux.Server` in the API reference, with its methods grouped
  by task.

## 0.1.0alpha1-1 (2026-09-20)

- Core: add explicit async requests, snapshots and queries for tmux objects.
- Core: add session, window, pane, buffer and client operations, with
  capability checks for tmux versions.
- Runtime: support explicit standalone luv and Neovim event-loop adapters.
- Packaging: prepare the first MIT-licensed core alpha. MCP and workspace
  packages remain development scaffolds and are not published.
