# Support modules

Helpers the scripts share. Each script finds them with a three-line preamble
that puts `scripts/` on `package.path`, so `require("support.json")` works from
any directory.

| Module | Does |
| --- | --- |
| `repo` | The repository root, and the rock tree of the running LuaJIT on the search path. |
| `files` | Read, write and append whole files. |
| `json` | Decode keeping key order; encode ASCII-only JSON, compact or indented. |
| `fs` | List, walk, create, copy and remove directories on luv. |
| `proc` | Run a program on luv with an explicit environment and a timeout. |
| `process_group` | Hold a process group’s identity through a child’s exit and pipe drain. |
| `uv` | `require("luv")`, typed so LuaLS does not resolve it to the library's adapter. |
| `shell` | Run a program with quoted arguments before luv exists: the bootstrap. |
| `runtime` | Identify an interpreter's ABI and name its rock tree. |
| `run_tests.lua` | Run luaunit suites: `luajit scripts/support/run_tests.lua scripts/*/tests/test_*.lua`. |

A timed-out `proc.run` returns the direct child's status and captured bytes.
Descendants that leave the group stay with the caller. If a group may remain
after its leader exits and the runner lacks a safe way to signal it, the runner
closes the pipes and reports `cleanup_error`. The caller owns the remaining
processes.

A script's tests live in `scripts/<name>/tests/` and return a table of luaunit
test functions, as `tests/unit` does.
