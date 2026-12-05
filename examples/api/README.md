# Complete API examples

The programs run on private tmux servers and clean them up on exit. To try
`connect.lua` with an existing server, set `LIBTMUX_SOCKET_PATH` to its
absolute socket path. The example looks for a session named `work` and leaves
the server running.

Needs Lua, LuaRocks, Git, tmux 3.3a or newer on `PATH`, a C compiler and
CMake on Linux. From the repository root, install the library and its
standalone runtime dependency into a local tree:

```console
$ luarocks --tree ./rocks install luv 1.52.1-0 && \
  luarocks --tree ./rocks make rockspecs/libtmux-scm-1.rockspec && \
  eval "$(luarocks --tree ./rocks path)"
```

Run one complete program:

```console
$ lua examples/api/connect.lua
work
```

The window examples find tmux on `PATH`. Set `TMUX_BIN` to an absolute path
to select a different build.

| Program | Task | Expected output |
| --- | --- | --- |
| [start_server.lua](start_server.lua) | Start a private server, use it and stop it | `sessions: 0, then 1` |
| [with_server.lua](with_server.lua) | Run a body on a server that stops when the body ends | `sessions: 1` |
| [connect.lua](connect.lua) | Find the `work` session on a tmux server | `work` |
| [capabilities.lua](capabilities.lua) | Check a feature on the connected daemon | `named deletion requires: 3.4`, then `daemon decision checked` |
| [snapshot.lua](snapshot.lua) | List sessions, windows, and panes | Two of each |
| [new_session.lua](new_session.lua) | Create a session | `session: demo` |
| [new_window.lua](new_window.lua) | Create a window in that session | `window: logs` |
| [navigate.lua](navigate.lua) | Follow a session's window link to a pane | `work / editor / pane 0` |
| [move_window.lua](move_window.lua) | Move a window to another session | `logs moved to ops:5` |
| [set_layout.lua](set_layout.lua) | Stack two panes vertically | `panes stacked vertically` |
| [resize.lua](resize.lua) | Resize a window and a pane | `window 100x30, pane 30 wide` |
| [refresh.lua](refresh.lua) | Read a window again after renaming it | `editor build` |
| [query.lua](query.lua) | Select sessions by name | `matched: demo` |
| [explain.lua](explain.lua) | Show what a pane query runs in tmux and what stays local | Two plans, `never` and `auto` |
| [group.lua](group.lua) | Create a session and two windows in one tmux call | `windows: main, build, test` |
| [read_pane_line.lua](read_pane_line.lua) | Wait for a complete `result=` line (tmux 3.7 or newer) | `result=42` |
| [send_keys.lua](send_keys.lua) | Send text and press Enter | `lua input ready` |
| [capture.lua](capture.lua) | Read a completed command's output | `lua capture ready` |
| [owned_program.lua](owned_program.lua) | Read an exit status, stop an interactive program, and inspect its final screen | `answer=42 (exit 7)`, `received: [draft] (signal 15, pane closed)`, `deadline_exceeded, pane closed` |
| [wait_for_text.lua](wait_for_text.lua) | Wait for text on the visible screen | `lua wait ready` |
| [watch_pane.lua](watch_pane.lua) | Send a sum to `awk` and read its reply over control mode (tmux 3.7 or newer) | `19 + 23 = 42` |
| [vote_counter.lua](vote_counter.lua) | Send votes and read each tally over control mode (tmux 3.7 or newer) | Three tallies ending at `yes=2 no=1` |
| [unsupported_version.lua](unsupported_version.lua) | Handle a tmux below the minimum | `unsupported_version` and its message |

The [manifest](manifest.json) ties each program to the API symbols it shows
and its exact output.

Pass your own votes to the counter. An `awk` program in the pane keeps the tally.
Lua types each vote, presses Enter and prints the reply from the pane watch.

The counter needs tmux 3.7 or newer on `PATH`. To select a particular
build, set `TMUX_BIN` to its absolute path.

```console
$ lua examples/api/vote_counter.lua no yes no
no -> yes=0 no=1
yes -> yes=1 no=1
no -> yes=1 no=2
```
