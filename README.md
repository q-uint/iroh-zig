# iroh-zig

Zig bindings for [iroh](https://github.com/n0-computer/iroh), through a small Rust FFI in `ffi/`. Calls that wait take a `std.Io` and can time out or be canceled. Early development.

Requires Zig 0.17.1. Supports macOS on aarch64, and Linux on aarch64 and x86_64 with glibc 2.28+ or musl. These targets use a prebuilt `libirohz` from the `ffi-v*` releases. Pass `-Dirohz-from-source` to build `ffi/` with `cargo` instead. Only tested on `std.Io.Threaded`.

## Usage

```sh
zig fetch --save git+https://github.com/q-uint/iroh-zig
```

```zig
const iroh = b.dependency("iroh_zig", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("iroh", iroh.module("iroh"));
```

## Development

```sh
nix develop
zig build test -Dirohz-from-source
```

The FFI design is in [docs/ffi.md](docs/ffi.md). After changing `ffi/`, run the `ffi-release` workflow with a new `ffi-v*` tag and update the archives in `build.zig.zon`, otherwise the prebuilt library no longer matches `src/`.

## Versioning

Independent [SemVer](https://semver.org). Below 1.0, a minor bump breaks the Zig API and a patch bump does not. `ffi-v*` tags version the prebuilt `libirohz` separately.

| iroh-zig | ffi | iroh | Zig |
| --- | --- | --- | --- |
| unreleased | ffi-v0.2.0 | 1.7.0 | 0.17.1 |

Commits before 309cd68 use iroh-c-ffi, from cb66747 on through `ffi-v0.1.0`.
