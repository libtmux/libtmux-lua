# Release preparation

`main.lua` prepares an explicit LuaRocks version, guards publication and, in
the Publish workflow only, publishes the verified artifacts. The other
commands check or prepare local release data.

| Command | Does |
| --- | --- |
| `prepare VERSION` | Writes `release.json`, `libtmux._VERSION`, the versioned rockspec (from `luarocks new_version`, formatted by StyLua) and the changelog heading. |
| `prepare --check` | Checks the version in `release.json`. When its release tag exists locally, the versioned rockspec must match the file at that tag byte for byte. An untagged candidate takes its module list from the development rockspec. |
| `changelogs` | Requires CHANGES.md to open with the rock's name and hold an `## Unreleased` section. |
| `candidate-pending --github-output FILE` | Records whether the candidate's exact publication tag is absent from the local refs. |
| `verify --event FILE --commit SHA` | The publication guard: a canonical tag push, a clean checkout of the tested commit on `origin/master`, and, with `--artifacts DIR`, the retained artifacts' checksums. |
| `upload --artifacts DIR` | Runs `luarocks upload` for the candidate's rockspec and source rock, with the temporary key in `LUAROCKS_API_KEY`. It stops before `luarocks` runs when the key is empty. |
| `github-release --tag TAG --artifacts DIR --bundle FILE` | Copies the attestation bundle beside the artifacts and runs `gh release create TAG --verify-tag` with the artifacts, `SHA256SUMS`, `candidate.json` and the bundle. A version whose source ends in `alphaN`, `betaN` or `rcN` is marked a pre-release. It refuses a missing asset. |

## Who runs it

- The `generated` gate runs `prepare --check` and `changelogs`.
- [CI](../../.github/workflows/ci.yml) uses `candidate-pending` before
  rehearsing a candidate. A packaging revision checks its `rocks/` tag.
  This step needs Git with `show-ref --exists`, available in Git 2.43.
- CI validates tag pushes with `verify`. The upload job in
  [publish.yml](../../.github/workflows/publish.yml) verifies the artifacts
  before running `upload` and `github-release`.
- A maintainer runs `prepare`, as
  [CONTRIBUTING.md](../../.github/CONTRIBUTING.md#prepare-a-version) describes.

## Run it

Run from the repository root, with `luarocks` and `stylua` on `PATH`:

```console
$ luajit scripts/release/main.lua prepare --check
```

If a shallow or `--no-tags` clone lacks a published version's tag, fetch
it from the project remote before checking the rockspec. For `0.1.1-1`
with the project remote named `origin`, fetch `v0.1.1`.

```console
$ git fetch --no-tags origin tag v0.1.1
```

Run the tests:

```console
$ luajit scripts/support/run_tests.lua \
    scripts/release/tests/test_release.lua
```
