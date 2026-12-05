# Package check

The default builds the checkout's SCM rock and installs it into a temporary
tree. It checks the license, changelog, module inventory, dependency closure
and imports, then runs the pure query example outside the checkout.

With `luv` installed, the check runs the snapshot, quickstart and complete
API examples on private tmux servers. It checks the output, cleanup and
failure propagation. The calculator example also runs with workers that
answer incorrectly or stay silent. Network servers and ambient Lua paths
are disabled.

The development build copies every file under `lua/`. In a Git checkout, a
release rockspec must list the tracked and unignored Lua modules that go into
the source rock. Leave ignored scratch modules out of that list.

The `package` gate of [check.lua](../check/README.md) runs this check.

## Run it

`LIBTMUX_TEST_TMUX` selects the tmux the examples use (`TMUX_BIN` is accepted as
a fallback). The selected executable comes first on `PATH` for the
installed examples.

```console
$ luajit scripts/package/main.lua --lua lua
```

## Check a release candidate

Use `--release` to validate [release.json](../../release.json) and the
candidate rockspec. A local initial revision packs the prepared checkout. A
local packaging revision reads the existing source tag. Both use `zip`. The
check installs the source rock and runs the same examples. Add `--output` to
retain the validated artifacts in an empty directory. The
[CI workflow](../../.github/workflows/ci.yml) uses
`--release --public-tag` to pack the public source tag for publication.
`--output` and `--public-tag` require `--release`.

```console
$ luajit scripts/package/main.lua --release --output dist
```
