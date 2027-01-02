# Run a terminal program

Use `Server:run_program(argv, options)` when you want the application's exit
status and final terminal output. Use `Server:start_program(argv, options)`
when you also need to send input or sample the screen while the program runs.
Both calls return Requests. The start Request resolves to a Program after
the executable launches in its own tmux session.

The [complete Program example](../examples/api/owned_program.lua) reads a
calculator's answer and exit status, stops a second interactive program,
and checks cleanup after a run deadline.

Follow the [quick start](../README.md#quick-start) to install libtmux
`0.2.0-1` and `luv`. Run the example from the repository root.

```console
$ lua examples/api/owned_program.lua
```

The same example uses the
[`libtmux.runtime.nvim` adapter](runtime.md) in Neovim.

```console
$ nvim --headless -u NONE -i NONE --cmd 'set runtimepath^=.' \
    -l examples/api/owned_program.lua
```

The example waits for the application's reply, then awaits `program:stop()`
for its signal, terminal output and cleanup result. It prints
`received: [draft] (signal 15, pane closed)` and reads the saved final screen
with `program:screen()`.

## Launch and input

- Pass a literal argv array. The executable may be a single item, and empty
  later arguments and shell metacharacters are preserved. To interpret
  shell source, pass that shell and its source explicitly as argv.
- `cwd` must be an absolute directory. `environment` adds literal strings
  to the launched application's inherited terminal environment.
  The launcher receives its own configuration. The internal names
  `LIBTMUX_LUA_PROGRAM_TOKEN`, `LIBTMUX_LUA_PROGRAM_CPATH` and
  `LIBTMUX_LUA_PROGRAM_TMUX` are reserved.
  Names must match `[A-Za-z_][A-Za-z0-9_]*`. Variables that tmux passes to
  the pane arrive whatever their names are. When the library runs in Neovim,
  the program also inherits the supervisor's `VIMRUNTIME` and
  `NVIM_LOG_FILE`, unless tmux passes its own. Set `VIMRUNTIME` in
  `environment` if the program is another Neovim release.
- `width` and `height` default to 80 by 24. The requested area may contain
  up to 1,048,576 terminal cells. The argv and environment limits are the
  same as for [session creation](creation.md#errors-and-limits).
- `startup_timeout` defaults to 1,000 ms. With `start_program`, `timeout`
  also selects the startup limit when `startup_timeout` is omitted. With
  `run_program`, `timeout` bounds the entire run, including startup.
  Without `timeout`, `run_program` waits for the program with no time limit.
- A launch that reaches its startup limit stops there, and the Request
  settles after the cleanup: up to 1.25 s later while the library checks
  that tmux removed the pane, or up to 2 seconds later if the program had
  already been told to start. If tmux never named the pane, there is
  nothing to check, and the error has `cleanup_error.code =
  "cleanup_failed"`.
- `program:send_text(text)` sends literal text and
  `program:send_keys({ "Enter" })` sends named keys. Both take optional timing
  as the last argument. `program:reference()` copies the three tmux IDs and
  exposes the launch's `cleanup_scope` while it runs.

The launch is pinned to the connected tmux generation. Two entries of
[`capabilities.json`](../capabilities.json) give the minimum daemon release
and native commands:

- `program-argv`: the executable starts with the literal arguments you
  passed, and no shell reads them.
- `program-owned`: the library waits for the exit, reports the status or
  signal, returns a bounded amount of output, stops the program on request
  and removes what the call created.

Release `0.2.0-1` reports one entry for both, `owned-program`. The two IDs
are in the next release. Below tmux 3.3a or with an unsupported daemon
version, connection or launch refuses before the application starts.

The tmux server and Lua host must run as the same user and see the same
installation and local socket directory. Standalone Lua launches the
supervisor with its own Lua executable and `luv`. Neovim launches a dedicated
headless Neovim using its embedded libuv. If needed, pass `lua` with an
absolute path to a standalone Lua executable that can load `luv`.
The supervisor path stays tied to the loaded library. Standalone Lua
resolves relative native-module templates from the runtime's starting
directory, including when the application uses a different `cwd`.

Program launches are tested on Linux only: Ubuntu 24.04 in CI and WSL2
locally. macOS is untested ([compatibility](compatibility.md)).

## Wait, stop and recover

`program:wait({ timeout = 25 })` can return `deadline_exceeded` with the
program still running. Cancelling that Request detaches that wait. Another
wait can collect the result. Use `deadline` for an absolute monotonic time
in milliseconds. When both bounds are present, the earlier one applies.
Requests follow the [runtime's settlement and retirement
rules](runtime.md#cancellation-and-limits).

`program:stop()` requests termination and returns the same ProgramResult as
`wait()`. The supervisor sends SIGTERM, then SIGKILL 100 ms later if the
program is still running. The default wait is 3,200 ms. Cancelling an owning
`run_program` Request also requests termination. The Request can settle with
`cancelled` while cleanup proceeds. After it retires, the error can carry
`partial.result`, `cleanup_error` and a recoverable `program` handle or
`program_name`. A run that reaches its timeout joins the bounded cleanup
before returning `deadline_exceeded`.

If the runtime closes while `start_program` or `run_program` is starting
an application, check the Request's error after it retires.
`cleanup_error` and `program_name` identify a tmux session whose removal
the runtime could not confirm. The session may already have closed. If the
application never started, its supervisor removes its own pane, also with
`remain-on-exit` on, and the session closes once tmux answers. On tmux 3.8
and later, the pane can stay if tmux does not answer the supervisor within
750 ms.

Closing a Server handle stops its Programs. The runtime also owns the
native supervisor connection and closes it at scope exit. The supervisor
then terminates and reaps the directly spawned application. A verified
Linux subreaper with pidfds also terminates and reaps adopted descendants.
`cleanup.scope` reports `direct` or `tree` for the launch. Descendants on a
`direct` host can outlive the application. Loss of the supervisor can leave
status or process cleanup unconfirmed.

Pass `require_tree = true` to either launch call when you depend on orphan
cleanup. The application starts only after the supervisor verifies that
scope. Otherwise the call returns `unsupported` and closes any temporary
pane it used for qualification.

On Linux, a PUC Lua application can request tree cleanup by passing
`{ lua = "/path/to/luajit", require_tree = true }`. Use the absolute path to
a LuaJIT executable that can load its own `luv`.

`cleanup.pane_closed` confirms that the original pane disappeared from the
pinned daemon. If another client respawns the pane, input is refused and
the library does not remove the pane. tmux closes it when the replacement
ends, even with `remain-on-exit` on globally, because the launch turned
that option off for the pane. There is one exception. When the other client
turns `remain-on-exit` on again for the pane and respawns it with no
command, tmux 3.8 and later show the pane exactly like the ended program.
The same holds on tmux 3.8, but not on 3.8b, for a pane emptied with
`respawn-pane -E`. The library then removes the pane and reports
`cleanup.pane_closed = true`. A cleanup failure can include a
`program_name` to inspect on the same daemon. Confirm the ownership of a
remaining session before removing it.

The library runs `kill-pane` on its own pane in two cases: tmux kept the pane
of an ended program, or a launch ended before its application started while
`remain-on-exit` was on. Your `after-kill-pane` hook runs then. The library
waits up to 750 ms for the pane to go, and up to 500 ms more after it has
asked tmux to remove the pane.

tmux gives each pane one pipe, and the library uses it for the output. If
another client starts its own `pipe-pane` on the program's pane, it takes that
pipe over and `output.complete` is `false`. The library does not remove the
pane while that pipe is open, because this would cut the other client's log.
The result still has the exact status. If the pipe's command reads slowly, it
arrives with `cleanup.pane_closed = false` and a `cleanup_error`, and tmux
removes the pane once the command has read everything.

The library leaves every other pane alone. If a tmux hook or another client
adds a pane or window to the program's session, that session stays open
after the program ends, under its `libtmux-program-` name.

tmux before 3.6 built with `libutempter` can miss a child's exit
([compatibility](compatibility.md)). A Program's exit status, signal and
output do not depend on that, because the supervisor reports them itself.
One case reaches the check that the pane is gone: the launch has
`cleanup.scope = "direct"`, a descendant that ignores SIGHUP still holds
the terminal, and the supervisor exits while tmux removes another pane.
The result then has `cleanup.pane_closed = false` and a `cleanup_error`,
most often `cleanup_failed`, and the session is still listed. tmux removes
the pane when it next collects a child process. A launch with
`cleanup.scope = "tree"` does not have this case.

### tmux hooks

A tmux client waits for the hooks of the command it sent. tmux 3.5 to 3.7c
crash, with every session, when a hook's `run-shell` prints or fails after
that client was stopped. The library therefore never stops a client it starts
for a program. A limit, a cancellation, Ctrl-C or the end of your process ends
only the wait, and the client ends when tmux has answered it.

Every other call, such as `Server:command` or `Server:snapshot`, does stop its
client at a limit, a cancellation or Ctrl-C. On tmux 3.5 to 3.7c, let hooks
that can take longer than these limits print nothing and exit 0.

Hooks use up the time limits. Those on `new-session`, `set-option`,
`pipe-pane` and `set-environment` count toward `startup_timeout`. With a hook
on `capture-pane` or `display-message` that takes longer than 750 ms, the
result has the status but no screen, and `screen_error` is
`deadline_exceeded`; `cleanup_error` can be too. A launch fails with
`exit_failed` when one of its hooks fails, and with `invalid_result` when an
`after-new-session` hook prints. Before tmux 3.5, what a hook prints can open
a view over the program's pane, and keys you send go there until it closes.

### Signals and the terminal's foreground

The program shares a process group with its supervisor, and `#{pane_pid}` is
the supervisor's process ID. The supervisor ignores signals to the group. A
program that runs `kill 0`, or that gets Ctrl-C or Ctrl-\, therefore ends as
it does when tmux starts it directly. SIGKILL, the real-time signals and those
for a fault, such as SIGSEGV and SIGBUS, are the exceptions. Sent to the group,
they end the supervisor too, and `result.kind` is `unknown`.

Use `program:stop()` to end a program. From a shell, signal the group with
`kill -s TERM -- -PID`, where `PID` is the value of `#{pane_pid}`. SIGTERM or
SIGHUP to that process alone has no effect.

`timeout` moves itself to a new process group if it can. It can when the
library starts it, but not when tmux starts it directly. The program it runs
is then in the background of the terminal and stops when it reads input. Use
`timeout --foreground`.

## Read the status and output

The result's `kind` is `exit`, `signal` or `unknown`. An exit has
`exit_code`, a signal has a numeric `signal`, and an unconfirmed status can
carry an `error`. A nonzero exit code still returns a ProgramResult.

If someone closes the program's session or stops its server while it is
running, a confirmed status can arrive with `output.complete = false` and
a `screen_error`. When the server stops, `cleanup.pane_closed` can be
`false` with `cleanup_error.code = "stale_generation"`. The saved exit
status or signal is still valid. The cleanup error describes pane
verification against the old daemon.

- `output.bytes` is the retained PTY byte prefix from `tmux_pipe_pane`.
  It preserves CR, NUL and escape sequences. It includes merged stdout,
  stderr and terminal input echo. `output.complete` requires the supervisor's
  end marker and zero dropped bytes. `dropped_bytes` counts discarded bytes
  received before the marker. An interrupted stream can report `output.error`
  with no count for the bytes it never received.
- The end of the output can be missing. After the status arrives, the
  library waits up to 750 ms for the end marker to come back through the
  pipe. If it does not, or the stream breaks first, `output.complete` is
  `false`, `output.error.code` is `output_gap` and `output.bytes` stops
  short of the end. The exit status or signal is still exact. Check
  `output.complete` before you rely on the last bytes.
- If another client respawns the pane, tmux keeps sending the pane's output
  to the library. `output.bytes` can then end with what the replacement
  printed, and the last bytes of your program can be missing. Nothing in the
  stream shows where one ends and the other begins. `output.complete` is
  `false` in this case. When it is `true`, `output.bytes` holds only what
  arrived before the supervisor's end marker.
- The marker is no secret from the program: its token is in the arguments
  of the supervisor that started it. A program that writes the marker
  itself ends `output.bytes` there with `output.complete = true`, so do not
  take `output.complete` as proof about a program you do not trust
  ([issue 283](https://github.com/libtmux/libtmux-lua/issues/283)).
- A line feed the program prints arrives as CR LF in `output.bytes`,
  because the terminal adds the carriage return. A program that changes its
  terminal settings can turn that off.
- `screen.bytes` is the rendered viewport from `tmux_capture_pane` with
  `rows` and `columns`. It excludes scrollback and uses newline-separated
  visible rows. `screen.final` records capture after the end marker.
  `program:screen()` uses that saved sample after completion. Capture failure
  is reported in `screen_error`.
- Both representations use the `max_output_bytes` cap, which defaults to
  1 MiB and accepts integers through 16 MiB. Each has a `truncated` flag.
  A byte prefix can end in the middle of UTF-8 text. Runtime byte limits
  also apply to buffered output and delivery.

## Errors

Each error is a `libtmux.Error` with a `code` and a `message`. The table
lists the codes a launch or a Program most often returns. It is not the
full list. A Request can also fail with `deadline_exceeded`, `cancelled`,
`closed`, `stale_generation` or `queue_full`
([tasks and results](runtime.md#tasks-and-results),
[cancellation and limits](runtime.md#cancellation-and-limits)), and a tmux
reply the library cannot read reports `invalid_result`.

| Code | Where | Meaning |
| --- | --- | --- |
| `invalid_argv` | Launch | `argv` is not a list of NUL-free strings that starts with an executable. Nothing was sent. |
| `invalid_options` | Launch, Program methods | An option is unknown or out of range, or the output command holds `%` and is too long for tmux to expand. Nothing was sent. |
| `invalid_directory` | Launch | `cwd` is not an existing directory. Nothing was sent. |
| `exit_failed` | Launch, `send_text`, `send_keys`, `screen` | tmux exited with an error for a command the library sent, and `partial.stderr` has its message. A launch returns it with `command too long` when a long `package.cpath`, or a long path to Lua or to the library, makes its tmux commands larger than the 16 KiB a tmux client accepts. That error can carry a `cleanup_error` and a `program_name` for a session tmux never created ([issue 284](https://github.com/libtmux/libtmux-lua/issues/284)). |
| `unsupported` | Launch | tmux is below the release in `required`, the runtime or the chosen `lua` cannot host the supervisor, or `require_tree` cannot be met. |
| `spawn_failed` | Launch | The supervisor could not start the executable. The message is the system error name, such as `ENOENT`. |
| `program_start_failed` | Launch | The supervisor did not match the new pane, or its status or output connection ended during startup. |
| `host_error` | Launch | The host could not create the random IDs, the private directory or its sockets. |
| `program_unknown` | `result.error` | The supervisor's connection ended before it reported a status, for example after SIGKILL to the program's process group. `result.kind` is `unknown`. |
| `output_gap` | `result.output.error` | The output stream ended, or 750 ms passed, without the end marker. |
| `program_replaced` | `send_text`, `send_keys`, `screen`, `result.screen_error`, `cleanup_error` | The pane closed or now runs something else. |
| `program_closed` | `send_text`, `send_keys`, `screen` | The program ended or a stop was requested, or no final screen was saved. |
| `cleanup_failed` | `cleanup_error` | tmux did not remove the pane in time or never named the pane of a failed launch, or the supervisor did not confirm that it stopped and reaped the program. |
