# Ask how a pane job ended

Use the [owned Program API](../../../docs/programs.md) in an application.
This checkout experiment shows the earlier status receipt on its own.

A build runner can use the exit of the command it launched to decide whether
to publish an artifact. This checkout experiment gets that exit even after
tmux removes the pane.

## Run a syntax check

Run from this checkout with standalone Lua, `luv` on its module path, and
tmux on `PATH`. Set `TMUX_BIN` to an absolute path to select a different build.
The launcher starts and cleans up a private server.

```console
$ export LUA_PATH='./lua/?.lua;./lua/?/init.lua;;'
```

```console
$ lua examples/concepts/program_exit/run.lua -- \
    lua examples/concepts/program_exit/check.lua lua/libtmux/init.lua
```

```console
$ lua examples/concepts/program_exit/run.lua -- \
    lua examples/concepts/program_exit/check.lua README.md
```

Both checks print `done` in their pane. The first file parses as Lua and
the second fails to parse. After the pane closes, the runner reports
`job exited 0` or `job exited 23`, with `screen unavailable` in both runs.

The runner treats arguments after `--` as literal executable and arguments.
The shell receives the job's numeric exit, 128 plus the signal number,
or 125 when the runner has no exit. The printed outcome distinguishes
collisions. For example, `exit 143` and SIGTERM both return 143 to the
shell and give different reports.

## Send a line and sample the screen

```console
$ lua examples/concepts/program_exit/run.lua --screen --input 'build next' \
    -- /bin/sh -c 'test -t 0 && test -t 1 && test -t 2 && read -r line &&
    test "$line" = "build next" && printf "reply: [%s]\n" "$line"'
```

`--input` types one line and Enter. If the pane closes during the send, the
runner reports the input error on stderr and still returns the job's exit.
All three standard descriptors use the pane's terminal.

`--screen` retains exited panes in the private server long enough
to request the first four visible rows, at most 1,024 bytes. The sample may
omit a last write that tmux had yet to render. PTY output and screen cells
cannot separate stdout from stderr.

## What the receipt means

The app prepares a private Unix socket for each launch. It grants permission
only to the supervisor that presents the identity passed in the initial
pane's environment. tmux can replay the argv on respawn. The environment
identity belongs to the initial launch and is removed before the child runs.

Inside [`adapter.run`](run.lua), call `adapter.launch(runtime, session, argv)`
with a dense list of strings. It checks the list before opening a channel
and returns a job after the supervisor acknowledges that the child started.

Call `job:wait(deadline):await()` to read the receipt. A build runner can
publish when `receipt.kind == "exit"` and `receipt.number == 0`.
The deadline is in absolute monotonic milliseconds.

The adapter closes the channel and attempts to remove the unpublished pane
after a failed launch. Startup without an acknowledgement within 750 ms
returns an unknown result.

The supervisor reports the direct child's exit or signal from its process
exit callback. Losing the connection before a complete receipt gives an
unknown outcome. A received receipt stays available to this Lua process
even after the pane or daemon is gone.

The runner waits up to 30 seconds for a receipt after launch and input.
Use `--timeout-ms N` to change this budget. Checking the closed pane or
sampling the screen has a separate 750 ms budget.

A timed-out or cancelled wait detaches that wait. Completing a job retires
its socket and lease. A long-lived caller can call `job:close():await()`
to join channel cleanup before starting another job. The saved receipt stays
readable. A still-running child can outlive channel cleanup.

When the app leaves its scope, it closes the connection and stops its
server. On connection close or terminal hangup, the supervisor sends
SIGKILL to a direct child that still runs and tries to reap it.

## Check the experiment

```console
$ luajit scripts/check/check.lua integration program_exit_concept
```

The checks cover immediate exit, identical rendered lines with different
results after pane removal, stdin on a tty, literal argv, lookup after
daemon shutdown, cancellation and a supervisor lost before or after
startup acknowledgement. The replacement cannot fill the original result.
A cooked-terminal Ctrl-C reached the child and the supervisor reported
signal 2 in these checks.

The checkout-only adapter uses standalone Lua for the launcher and its
supervisor. It uses the same executable for both. Neovim would need a way
to select a separate Lua executable and use its own host loop.

The receipt stays in memory for the lifetime of this app. Recovery after
app restart, portable PTY and job control behavior, complete terminal
output and descendant cleanup need separate ownership rules. An abruptly
killed supervisor can leave children outside its control. Run trusted
commands under the same user as the private server.
