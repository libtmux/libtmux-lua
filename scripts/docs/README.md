# Documentation tooling

`docs.lua` exports the public model for the documentation site and checks that
the READMEs quote what the gates run.

| Command | Does |
| --- | --- |
| `export` | Runs the pinned LuaLS over a copy of `lua/`, adds the public declarations, the guides, the examples and the validated complete API examples, and writes `api.json` and the bundles. `--check` validates without writing. |
| `readmes` | Checks each README's logo block, that every Lua block is an example or excerpt of a file the gates run, console output against the examples manifest, prose length and links. |
| `delete-preview --bucket NAME --pr NUMBER` | Removes one closed pull request's preview, `en/lua/pr-NUMBER/`, from the site bucket with `aws s3 rm`. It refuses a number that is not all digits before it runs anything. |

Declaration ranges refer to the original Lua files. `api.json` records the
staged Lua files' repository-relative paths and original SHA-256 digests in
`source.files`, sorted by path.

## Who runs it

- The `types` gate runs `export --check`; the `docs` gate runs `readmes`.
- The `docs` workflow runs `export` for the documentation build.
- The `docs-preview-cleanup` workflow runs `delete-preview` when a pull request closes.

The Python `export-docs` this replaced is `git show 8dc4642~1:scripts/export-docs`. The comparison and its result (the exports differ only in exporter.name) are in
[libtmux-lua#106](https://github.com/libtmux/libtmux-lua/issues/106#issuecomment-6907114327).

## Run it

Install LuaLS, then export into the default directory:

```console
$ luajit scripts/docs/docs.lua export
```

Use `--source /path/to/checkout` to export another revision. For releases
whose examples start tmux with `examples/api/run.sh`, the export includes
that script alongside the Lua programs.

Use `--output DIR` to choose another directory. Rebuilding replaces the
export's `api.json`, `guides/` and `examples/`. If you added a guide or
edited an exported example, the command names the path and leaves it in place.

Check the READMEs:

```console
$ luajit scripts/docs/docs.lua readmes
```

Run the tests:

```console
$ luajit scripts/support/run_tests.lua \
    scripts/docs/tests/test_api_examples.lua \
    scripts/docs/tests/test_export.lua \
    scripts/docs/tests/test_preview.lua \
    scripts/docs/tests/test_readme_examples.lua
```
