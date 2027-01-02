# Changelog

Notable changes to `libtmux`.

## Unreleased

- `Server:capabilities()` reports owned programs as `features["program-owned"]`, the ID the libtmux ports share. It replaces the `owned-program` key, which is now absent from the report and from `capabilities.json`; read the new key. (#107)
- `Server:capabilities()` has a new `features["program-argv"]` entry. It covers the literal argv that `Server:start_program` and `Server:run_program` take. (#107)
- `Server:start_program` and `Server:run_program` return `invalid_options` at once, before any tmux command, when the `pipe-pane` command that carries the program's output holds `%` and is longer than 8,191 bytes. A long `package.cpath`, or a long path to Lua or to the library, makes it that long. The error gives `bytes` and `limit`. Before, tmux ran an empty command instead, and the launch waited out its startup limit and returned `deadline_exceeded`. (#107)
- The `invalid_options` error for an unknown key names it, as in `unknown program option "colour"`. This covers the options of `Server:start_program` and `Server:run_program` and the timing table of `Program:wait`, `stop`, `screen`, `send_text` and `send_keys`. Before, the messages were `unknown program option` and `unknown program timing option`. If you compare `message` with either text, check `code` for `invalid_options` instead, or match the start of the message. (#107)
- A program result under standalone Lua reports `cleanup.pane_closed = true` on tmux 3.7 and later when a background child of the program writes without a pause. Before, tmux kept the pane until the child stopped, and the result had `cleanup_failed` or `deadline_exceeded` in `cleanup_error`. The exit status was right. (#107)
- A launch that ends before its application starts removes its pane when the tmux option `remain-on-exit` is on for every pane, also when the startup limit passes or the Server handle closes while a tmux hook still runs. Before, tmux kept the pane and its `libtmux-program-` session, and the error named the session in `program_name`. (#107)
- `Server:start_program` and `Server:run_program` check that tmux removed the pane when a tmux hook holds the launch past its startup limit. `deadline_exceeded` then arrives up to 1.25 s after the limit, without a `cleanup_error` if the pane is gone. Before, it arrived at the limit and always had `cleanup_failed`. (#107)
- A program that signals its own process group, as `trap 'kill 0' EXIT` does, or that gets Ctrl-\ reports the status it has without the library. Before, its supervisor got the signal too: it quit and the status was `unknown`, or it killed a program that had survived the signal. SIGTERM or SIGHUP to the process in `#{pane_pid}` alone no longer stops a program; call `Program:stop`. (#107)
- Under Neovim, a program that ignores SIGHUP is stopped when another client closes its pane, and its status is reported. Before, the supervisor quit first. (#107)
- A program call no longer ends tmux 3.5 to 3.7c beside a hook whose `run-shell` prints or fails. Before, a limit, a cancellation or Ctrl-C stopped the tmux client that waited for the hook, and tmux crashed with every session. A plain run could do it, because the library gives the final screen 750 ms. The clients now end by themselves. (#107)
- A launch waits for tmux hooks as long as `startup_timeout` allows. Before, it failed when they took more than 2 seconds. (#107)
- A refused launch ignores a `command-error` hook reply that prints another pane's `#{E:hook_flag_F}`, including when the hook exits 0. Before, it polled that pane and returned `program_replaced` on the exit-0 hook instead of `invalid_result` (`exit_failed` on exit 1). (#107)
- The `environment` option of `Server:start_program` and `Server:run_program` takes 128 entries, as session creation does. Before, the launcher's own variables counted too, and standalone Lua refused more than 126. (#107)
- The `environment` option refuses `LIBTMUX_LUA_PROGRAM_TMUX` with `invalid_options`. The launcher uses that name now. (#107)

## 0.2.0-1 (2026-12-28)

- `Runtime:start_server()` starts a private tmux server and returns an `OwnedServer` when you await it. Call `owned:stop():await()` to stop the daemon and remove its directory. The runtime cleans up remaining servers on return, error or cancellation. `Runtime:connect` still leaves existing servers running. (#103, #132)
- `Runtime:with_server(options, body)` stops the private server as soon as the callback finishes, including when it raises an error. (#103)
- The runtime now searches `PATH` for tmux when you omit `binary`. Await `Runtime:find_tmux()` to see the path or pass an absolute `binary` to select a specific build. (#109)
- Await `Server:capabilities()` to see which features the connected tmux release supports and which workarounds apply. (#104)
- Await `Server:run_program(argv)` to get a program's exit status or signal, terminal output and final screen. Use `Server:start_program(argv)` to send input or inspect the screen while it runs. (#107)
- `Observation:watch_pane_lines` reads complete lines on tmux 3.7 or newer. You can match a reply prefix and keep one deadline across unrelated output.
- `Watch:next` returns `deadline_exceeded` if dispatch or delivery reaches the deadline. The next read can still retrieve pending output. (#136)
- When a layout change closes a pane watch, the diagnostic explains how to open a fresh watch on the same observation. (#148)
- Requests validate both `timeout` and `deadline` when you supply both and use the earlier limit. (#134)
- Pane waits report `stale_generation` when another server takes over the endpoint. Interrupted command groups keep partial output and report an unknown effect. (#135)
- Pane waits, batches and format-watch cleanup can progress with one public completion callback slot. (#137)
- Snapshots use `query.NULL` for a retained pane with no PID, so you can still read a live sibling pane. (#133)
- `libtmux.option_names`, `libtmux.hook_names` and `libtmux.setting_descriptor` look up settings for an exact tmux release. They return `unsupported_version` for unknown releases. (#51, #100, #101)
- Reads of string-backed colour options such as `cursor-colour` return the native value without display quotes. (#138)
- On tmux 3.8, option arrays and built-in hooks support both named and numbered slots. When you iterate over entries, handle string and numeric values of `entry.index`. (#139)
- Run examples directly with `lua examples/api/connect.lua` in place of `examples/api/run.sh`. They start and stop their own servers by default. To use an existing server with `connect.lua`, replace `TMUX_SOCKET` with `LIBTMUX_SOCKET_PATH` and provide a `work` session in place of `bootstrap`. (#103, #109, #116)
- The quick start runs a calculator from standalone Lua or Neovim. The resize example shows how to change pane and window dimensions.
- The capture example waits for the command's reply even if the shell prints its first prompt after input begins. (#143)
- The API reference retains named types in fields and return values. Its exporter records source lines and SHA-256 digests and uses each checkout's version, types and example files. (#113)
- Rebuilding the reference no longer duplicates guides or examples. The exporter preserves directories that belong to another project.
- The package check installs the checkout's SCM rock by default. Run `luajit scripts/package/main.lua --release` to check the numbered rock.
- The Publish workflow can now read pull requests when it runs CI for a tag or a manual validation.
- Closing a pull request from this repository now triggers cleanup of its docs preview.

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
