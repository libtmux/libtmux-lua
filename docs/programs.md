# Run a terminal program

Use `Server:run_program(argv, options)` for an application's exit status and
final terminal output. Use `Server:start_program(argv, options)` when you also
need to send input or sample the screen while it runs. Both return Requests;
`start_program` resolves to a `Program` after launch.

```lua
local luv = require("libtmux.runtime.luv")
local result = assert(luv.run(function(runtime)
    return runtime:with_server({}, function(server)
        return server:run_program({ "/usr/bin/printf", "hello\n" }):await()
    end):await()
end))
assert(result.exit_code == 0 and result.output.bytes == "hello\r\n")
```

The [complete Program example](../examples/api/owned_program.lua) reads a
calculator's answer and exit status, stops a second interactive program, and
checks cleanup after a run deadline. Follow the
[quick start](../README.md#quick-start) to install libtmux `0.2.0-1` and `luv`,
then run it from the repository root:

```console
$ lua examples/api/owned_program.lua
```

The same example runs under the [`libtmux.runtime.nvim` adapter](runtime.md):

```console
$ nvim --headless -u NONE -i NONE --cmd 'set runtimepath^=.' \
    -l examples/api/owned_program.lua
```

It prints `received: [draft] (signal 15, pane closed)` and reads the saved
final screen with `program:screen()`.

## Options and methods

Pass a literal `argv` array. The executable may be a single element; empty
arguments, newlines, invalid UTF-8 bytes, and shell metacharacters are
preserved verbatim. To run shell syntax, pass the shell and source as `argv`.
Argv and environment limits match
[session creation](creation.md#errors-and-limits).

| Option | Default | Limit or rule |
| --- | --- | --- |
| `cwd` | caller cwd | Absolute, existing, NUL-free directory path. |
| `environment` | none | Overlay up to 128 entries; names match `[A-Za-z_][A-Za-z0-9_]*`. |
| `width`, `height` | `80`, `24` | Positive integers; `width * height` at most 1,048,576 cells. |
| `lua` | current host | Absolute path to a standalone Lua executable that loads `luv`. |
| `startup_timeout` | `1000` ms | Launch limit (`start_program` falls back to `timeout`). |
| `timeout` | none | Whole-run limit for `run_program`; without it, wait is unbounded. |
| `max_output_bytes` | `1048576` | Integer from 1 through 16,777,216 bytes per representation. |
| `require_tree` | `false` | Fail with `unsupported` unless Linux tree cleanup is verified. |

`LIBTMUX_LUA_PROGRAM_TOKEN`, `LIBTMUX_LUA_PROGRAM_CPATH`, and
`LIBTMUX_LUA_PROGRAM_TMUX` are reserved names in `environment`. Variables that
tmux passes to the pane arrive regardless of name. Under Neovim, the program
also inherits the supervisor's `VIMRUNTIME` and `NVIM_LOG_FILE` unless tmux
passes its own; override `VIMRUNTIME` in `environment` to run another Neovim.

| Method | Default timing | Returns |
| --- | --- | --- |
| `program:wait(timing)` | none | `ProgramResult` (cancelling detaches only that wait). |
| `program:stop(timing)` | `3200` ms | `ProgramResult` after SIGTERM, then SIGKILL 100 ms later. |
| `program:send_text(text, timing)` | `750` ms | `true` after sending literal text to the owned pane. |
| `program:send_keys(keys, timing)` | `750` ms | `true` after sending named tmux keys to the owned pane. |
| `program:screen(timing)` | `750` ms | `ProgramScreen` (live sample, or saved final screen). |
| `program:reference()` | synchronous | Copy of `session_id`, `window_id`, `pane_id`, `cleanup_scope`. |

Each timing table accepts `timeout` (milliseconds from submission) and
`deadline` (monotonic milliseconds). When both are set, the earlier applies.
Requests follow the [runtime's settlement and retirement
rules](runtime.md#cancellation-and-limits).

## Capability IDs and hosts

The launch is pinned to the connected tmux generation. Two entries in
[`capabilities.json`](../capabilities.json) declare the floor and commands:

- `program-argv`: starts the executable with literal arguments; no shell reads
  them. Lists `Server:start_program` and `Server:run_program`.
- `program-owned`: waits for exit, reports status or signal, returns bounded
  output, stops on request, and removes what the call created.

Release `0.2.0-1` reports one ID for both, `owned-program`; the two IDs above
ship in the next release. Below tmux 3.3a, connection or launch refuses before
the application starts.

The tmux server and Lua host must run as the same user and share the same
installation and local socket directory. Standalone Lua resolves relative
native-module templates from the runtime's starting directory even when `cwd`
differs. Program launches are tested on Linux only (Ubuntu 24.04 in CI and
WSL2 locally). macOS is untested, and native Windows is not supported
([compatibility](compatibility.md)).

## Wait, stop and recover

`program:wait({ timeout = 25 })` can return `deadline_exceeded` while the
program keeps running; another `wait()` collects the result. Cancelling an
owning `run_program` Request requests termination and can settle with
`cancelled` while cleanup finishes; after retirement, the error can carry
`partial.result`, `cleanup_error`, and a recoverable `program` handle or
`program_name`. A run that hits `timeout` joins cleanup before returning
`deadline_exceeded`.

A launch that reaches `startup_timeout` stops there and settles after cleanup:
up to 1.25 s later while checking that tmux removed the pane, or up to 2 s
later if the program was already told to start. If tmux never named the pane,
the error carries `cleanup_error.code = "cleanup_failed"`.

Closing a Server handle stops its Programs. Closing the runtime closes the
supervisor connection, which terminates and reaps the direct application. On
Linux with a verified subreaper and pidfds, it also terminates and reaps
adopted descendants (`cleanup.scope = "tree"`; otherwise `"direct"`, where
descendants can outlive the application). On Linux, PUC Lua can request tree
cleanup with `{ lua = "/path/to/luajit", require_tree = true }`.

If the runtime closes mid-start, check the retired Request's error for
`cleanup_error` and `program_name`. If the application never started, its
supervisor removes its own pane (including with `remain-on-exit` on). On tmux
3.8 and later, that pane can stay if tmux does not answer the supervisor within
750 ms.

`cleanup.pane_closed` confirms the original pane disappeared from the pinned
daemon. The library runs `kill-pane` on its own pane only when tmux kept an
ended program's pane, or when a launch ended before its application started
with `remain-on-exit` on. It waits up to 750 ms for the pane to go, plus up
to 500 ms after asking tmux to remove it.

- **Respawned or emptied pane:** input is refused and the library leaves the
  pane alone; tmux closes it when the replacement ends because the launch
  turned `remain-on-exit` off for that pane. Exception: if another client
  turns `remain-on-exit` back on and respawns with no command, tmux 3.8 and
  later look identical to the ended program. The same holds on tmux 3.8 (not
  3.8b) for `respawn-pane -E`. The library then removes the pane and reports
  `cleanup.pane_closed = true`.
- **Replaced `pipe-pane`:** tmux allows one pipe per pane. If another client
  starts its own `pipe-pane`, `output.complete` is `false`. The library leaves
  the pane open while that pipe drains so the other client's log is not cut;
  a slow reader yields `cleanup.pane_closed = false` and `cleanup_error` while
  keeping the exact exit status.
- **Extra panes in the session:** the library removes only its own pane. If a
  hook or another client adds a pane or window to the `libtmux-program-`
  session, that session stays open.
- **Pre-3.6 `libutempter`:** tmux before 3.6 can miss a child's exit
  ([compatibility](compatibility.md)). Status, signal, and output are
  unaffected because the supervisor reports them directly. With
  `cleanup.scope = "direct"` and a SIGHUP-ignoring descendant holding the
  terminal, `cleanup.pane_closed` can be `false` with `cleanup_failed` until
  tmux next collects a child; `tree` avoids this case.

### tmux hooks

A tmux client waits for the hooks of the command it sent. tmux 3.5 to 3.7c
crash, with every session, when a hook's `run-shell` prints or fails after
that client was stopped. The library therefore never stops a client it starts
for a program. A limit, a cancellation, Ctrl-C, or process exit ends only the
wait; the client exits after tmux answers.

Every other call, such as `Server:command` or `Server:snapshot`, does stop its
client at a limit, a cancellation, or Ctrl-C. On tmux 3.5 to 3.7c, hooks on
any command that can outlast those limits should print nothing and exit 0.

Hooks consume time limits: `new-session`, `set-option`, `pipe-pane`, and
`set-environment` count toward `startup_timeout`. A hook on `capture-pane` or
`display-message` longer than 750 ms keeps the status but omits the screen
with `screen_error.code = "deadline_exceeded"` (and `cleanup_error` can be
too). A launch fails with `exit_failed` when one of its hooks fails, and with
`invalid_result` when `after-new-session` prints. A `command-error` hook that
expands `#{E:hook_flag_F}` on another pane is rejected before any pane action:
it returns `exit_failed` when tmux exits non-zero, or `invalid_result` when
the hook masks the exit status with 0 (observed on tmux 3.5 and later).
Before tmux 3.5, hook output can open a view over the program's pane and
capture keys until closed.

### Signals and the terminal's foreground

The program shares a process group with its supervisor, and `#{pane_pid}` is
the supervisor's PID. The supervisor ignores signals sent to the group so
`kill 0`, Ctrl-C, and Ctrl-\ match direct tmux behavior. SIGKILL, real-time
signals, and fault signals such as SIGSEGV and SIGBUS still end the
supervisor, leaving `result.kind = "unknown"`.

Use `program:stop()` to terminate a program, or `kill -s TERM -- -PID` from a
shell. SIGTERM or SIGHUP to `#{pane_pid}` alone has no effect. `timeout` moves
itself to a new process group when it can, which stops a terminal-reading
child under the library; pass `timeout --foreground`.

## Read the status and output

`result.kind` is `"exit"` (with `exit_code`), `"signal"` (with numeric
`signal`), or `"unknown"` (with optional `error`). A non-zero exit code still
returns a `ProgramResult`. If another client closes the session or stops the
server mid-run, a confirmed status can arrive with `output.complete = false`,
a `screen_error`, and (when the server stops)
`cleanup_error.code = "stale_generation"`.

- **Raw PTY bytes (`output.bytes`):** retained prefix from `tmux_pipe_pane`
  with merged stdout, stderr, and input echo. Preserves CR, NUL, escape
  sequences, invalid UTF-8 bytes, wide CJK/emoji, and combining marks
  verbatim. Printed LF arrives as CR LF because the terminal adds CR unless
  the program disables `onlcr`.
- **Output completeness:** `output.complete` requires the supervisor's end
  marker and zero dropped bytes. After status arrives, the library waits up to
  750 ms for the marker; if the stream ends or times out first,
  `output.complete` is `false`, `output.error.code` is `"output_gap"`, and
  `dropped_bytes` counts discarded bytes received before the marker. If a
  respawn happens mid-run, `output.bytes` can end with the replacement's text
  and `output.complete` is `false`. Because the marker token appears in the
  supervisor's arguments, an untrusted program can emit it early and set
  `output.complete = true`
  ([issue 283](https://github.com/libtmux/libtmux-lua/issues/283)).
- **Rendered screen (`screen.bytes`):** viewport from `tmux_capture_pane`
  with `rows`, `columns`, and newline-separated rows (no scrollback). Wide
  CJK/emoji and combining marks are preserved. Invalid UTF-8 bytes are dropped
  by tmux 3.3a through 3.5a; from tmux 3.6, each malformed or incomplete
  sequence becomes one U+FFFD (`\xef\xbf\xbd`, for example `\xE0\x80` becomes
  one U+FFFD). `screen.final` records capture after the end marker;
  `program:screen()` returns that saved sample after exit.
- **Byte-level truncation:** both representations obey `max_output_bytes`
  (default 1 MiB, max 16 MiB) and set `truncated`. Truncation cuts by byte
  count and can split a multibyte UTF-8 sequence in either representation.

## Errors

Each error is a `libtmux.Error` with `code` and `message`. The table lists
codes a launch or `Program` most often returns; Requests can also fail with
`deadline_exceeded`, `cancelled`, `closed`, `stale_generation`, or
`queue_full` ([tasks and results](runtime.md#tasks-and-results),
[cancellation and limits](runtime.md#cancellation-and-limits)). An unreadable
tmux reply returns `invalid_result`.

| Code | Where | Meaning |
| --- | --- | --- |
| `invalid_argv` | Launch | `argv` is not a list of NUL-free strings starting with an executable. Nothing was sent. |
| `invalid_options` | Launch, Program methods | Unknown or out-of-range option, or an output command containing `%` longer than 8,191 bytes. Nothing was sent. |
| `invalid_directory` | Launch | `cwd` is not an existing directory. Nothing was sent. |
| `exit_failed` | Launch, `send_text`, `send_keys`, `screen` | tmux exited non-zero (`partial.stderr` holds its message). Includes `command too long` when paths exceed the 16 KiB client limit ([issue 284](https://github.com/libtmux/libtmux-lua/issues/284)). |
| `unsupported` | Launch | tmux is below `required`, the host or chosen `lua` cannot run the supervisor, or `require_tree` cannot be met. |
| `spawn_failed` | Launch | Supervisor failed to exec the program. `message` is the errno name (such as `ENOENT`). |
| `program_start_failed` | Launch | Supervisor identity did not match the new pane, or status/output closed during startup. |
| `host_error` | Launch | Host could not generate random IDs, create the private directory, or open its sockets. |
| `program_unknown` | `result.error` | Supervisor disconnected before reporting status (for example SIGKILL to the process group). `result.kind` is `"unknown"`. |
| `output_gap` | `result.output.error` | Output stream ended, or 750 ms elapsed, without the end marker. |
| `program_replaced` | `send_text`, `send_keys`, `screen`, `result.screen_error`, `cleanup_error` | The pane closed or now runs a different process. |
| `program_closed` | `send_text`, `send_keys`, `screen` | Program ended or is stopping, or no final screen was saved. |
| `cleanup_failed` | `cleanup_error` | Pane removal was unconfirmed, a failed launch returned no verified pane, or supervisor cleanup did not finish. |
