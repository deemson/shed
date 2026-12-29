# Porting shed from Rust to Zig

This branch rewrites shed in Zig. The Rust version on `main` is the reference: the Zig version keeps its general behavior, but small details may change where the Zig version improves them.

## Zig version

Pin Zig 0.17.1. Zig is not at 1.0, and its standard library changes between releases, so upgrade on purpose, not by accident.

## What was checked before starting

Each item below was built and run on Zig 0.17.1 in a throwaway prototype:

- **Concurrent work with events.** Tasks started with `std.Io.Group.async` send events into a `std.Io.Queue`, and the caller collects them after `Group.await`. This replaces `tokio` and `mpsc`.
- **Filesystem.** `std.Io.Dir.walk` and `std.Io.Dir.copyFile` work.
- **YAML.** libyaml 0.2.7, compiled from source in `build.zig` and linked statically, parses manifests into Zig structs. The error messages matched the ones serde gives (since reworded, see `manifest` below), and they report the line, the column, and the path in the document, such as `items[1]`.
- **JSON schema.** A function that walks the manifest types at compile time writes the schema. It matched the Rust schema except for the two differences listed under [Decided for the schema](#decided-for-the-schema).

Present in the standard library, not yet tried:

- `std.Io.Dir.realPath` to replace `canonicalize`.
- `follow_symlinks: false` on file metadata calls to replace `symlink_metadata`.
- `std.Io.Terminal` for colors. It has every style the report uses (red, cyan, blue, dim) and checks `NO_COLOR` and `CLICOLOR_FORCE`.

## Rust dependencies and their replacements

| Rust | Zig |
|---|---|
| `tokio`, `futures`, `async-walkdir` | `std.Io` (`Group`, `Queue`, `Dir`) |
| `yaml_serde`, `serde` | libyaml through `addTranslateC`, plus a decoder that follows the shape of the Zig types |
| `schemars` | a schema writer that walks the Zig types at compile time |
| `serde_json` | `std.json` |
| `clap` | a library, to be decided. Candidates: [yazap](https://github.com/prajwalch/yazap) and [zig-clap](https://github.com/Hejsil/zig-clap) |
| `colored` | `std.Io.Terminal` |
| `shellexpand` | written in shed: `~` at the start, `$VAR` and `${VAR}`, and an error that names an unset variable |
| `path-clean` | `std.fs.path.resolveAlloc`: resolves `.` and `..` without touching the filesystem, and joins the parts in the same call |
| `iradix` | `std.array_hash_map.String`, sorted at the end with its own `sort`, comparing keys one path part at a time (`order` in `src/path.zig`), so the order matches the Rust version |
| `thiserror` | Zig error sets, with details in tagged unions |
| `build.rs` (version from `git describe`) | `build.zig`, passed to the code with `b.addOptions` |
| `ratatui`, `ctrlc`, `tokio-util` | none: `main` lists them but does not use them |

## Order of work

1. **Build setup.** `build.zig` with libyaml and the version from `git describe`. Done.
2. **Phases, in the order a run goes through them.** Each phase takes plain data from the one before it, so each one can be ported and tested alone. Port the unit tests of each phase with it.
   1. `manifest`: reading manifests and their includes, the YAML decoder, the schema.
      - Done: the YAML decoder (`src/yaml.zig`) and `load`, which turns the text of one manifest into a `Manifest` (`src/manifest/yaml.zig`). Unlike the Rust version, it reports every error in the text, not only the first, gives the specific error for a bad item, rejects null in `include`, and accepts a number as an item path. `fromSlice` returns a `Result`, either the value or every diagnostic, instead of failing with an error.
      - Done: the types for resolved manifests, errors and events (`src/manifest/model.zig`). A YAML error holds every diagnostic, not only the first.
      - Done: the resolver (`src/manifest/Resolver.zig`), with includes (`.yaml`, then `.yml`) and cycle detection. It is reached through `resolve` (`src/manifest/resolve.zig`) and re-exported from `src/manifest.zig`. The Rust tests are ported, with helpers in `src/manifest/testing.zig`. Unlike the Rust version, the read-error test expects `not_found`.
      - Done: the decoder's error messages no longer copy serde's. They read "expected A, found B" and use YAML's nouns, sequence and mapping, so `invalid type: unit value, expected a sequence` is now `expected a sequence, found null`. The depth limit reads `nested too deeply`.
      - Decided for the resolver: keep the events. Use root paths as given, like the Rust version. Report a missing root manifest as `not_found`, where the Rust version gives an I/O error.
      - Found in the standard library source: `std.Io.Queue.put` blocks while the queue is full (`std/Io.zig:2389`), and the number of includes is not known in advance. So the caller must collect events while the resolver runs, not after `Group.await`. `std.Io.async` may run the task before it returns (`std/Io.zig:2523`), so start the resolver with `std.Io.concurrent`, which can fail with `error.ConcurrencyUnavailable`.
      - Done: the schema writer (`src/yaml/schema.zig`), which walks the types at compile time and writes the JSON at run time. `writeSchema` in `src/manifest/yaml.zig` writes the manifest schema, and a test checks the whole output. Unlike the Rust version, properties and `$defs` come in declaration order, not sorted. See also [Decided for the schema](#decided-for-the-schema).
      - Done: the tests of the YAML decoder moved from `src/yaml.zig` to `src/yaml/parse.zig`.
      - Left: the `manifest schema` command, which waits for the CLI library.
   2. `traversal`: turning manifests into a plan. No I/O, so the easiest phase to port.
      - Done: `expand` (`src/path.zig`), which replaces `shellexpand`. Unlike the Rust version, it has no `${VAR:-default}`, `$$` stays `$$`, variable names are ASCII only, a value that isn't valid UTF-8 is accepted, and HOME is the only source of the home directory.
      - Done: `src/base.zig` and `src/manifest/index.zig`, laid out like Rust's `index.rs` and `manifest/index.rs`.
      - Done: the planner (`src/traversal/Planner.zig`) and `plan` (`src/traversal/plan.zig`), with types in `src/traversal/model.zig`. Unlike the Rust version, `plan` takes the environment and can fail with `OutOfMemory`.
   3. `scanning`: reading source metadata.
      - Done: the types (`src/scanning/model.zig`, `src/scanning/index.zig`), the scanner (`src/scanning/Scanner.zig`) and `scan` (`src/scanning/scan.zig`), re-exported from `src/scanning.zig`. The Rust tests are ported, with helpers in `src/scanning/testing.zig`. Unlike the Rust version, `scan` can fail with `OutOfMemory` or `Canceled`, sends `done` even after `OutOfMemory`, and holds I/O errors as Zig errors. There is no `IndexRef`. `Entry.dst` waits for reporting, which uses it. The unreadable-entry test restores the permissions even when it fails.
   4. `execution`: creating directories and copying files.
      - Done: the types (`src/execution/model.zig`), the executor (`src/execution/Executor.zig`) and `execute` (`src/execution/execute.zig`), re-exported from `src/execution.zig`. `Entry.containsUnknown` is added to `src/scanning/model.zig`. The Rust tests are ported, with helpers in `src/execution/testing.zig`. Unlike the Rust version, `execute` can fail with `OutOfMemory` or `Canceled` and sends `done` even after `OutOfMemory`. It checks the source and then the destination one after the other, not at the same time. A path of the wrong type gives `error.NotDir` or `error.NotFile`, with no message. `affected` keeps its insertion order. A directory entry's source is its parent's source joined with the base name of its destination. `copyFile` writes a temporary file and renames it over the destination. The test helpers have one check for errors, not three.
   5. `orchestration` and `reporting`. A `switch` in Zig with no `else` arm must handle every error variant, which keeps the rule that a new variant needs a decision at compile time.
3. **Release.** Replace `cargo-dist` and the GitHub workflows. The targets stay the same: macOS and Linux (musl), on x86_64 and aarch64. Zig cross-compiles to all four from one machine. Port `flake.nix` here as well: pin Zig 0.17.1, and fetch the dependencies in `build.zig.zon` ahead of the build, since Nix builds have no network. Do this on a machine with Nix.
4. **Maybe: end-to-end tests.** Decide at the end whether these are worth having. If they are, port or replace `tests/put.rs`, which runs the binary on real files.

## Memory

The report takes ownership of the manifests and the events. In Zig, give each run an arena allocator and let everything that lives until the report is printed come from it. Memory needed only during one step, such as file text or the decoder's working lists, comes from the arena's parent, passed as `gpa`, and is freed when that step ends. This follows `std.zon.parse` (`std/zon/parse.zig:193-197`). `fromSlice` (`src/yaml/parse.zig`), `load`, `resolve` and `plan` take both. `gpa` must be thread-safe, because the resolver's tasks share it.

## Decided for the schema

- **Null is allowed for every optional field**, including `items` inside an item. The Rust schema forbids null there, but both parsers accept it.
- **A field with a default gets `"default"` in the schema**, including the manifest's `items`. The Rust schema leaves it out there only because `ItemKind` does not implement `Serialize`, and schemars writes a default only for types that do (`schemars-1.2.3/src/_private/mod.rs:169-171`).
