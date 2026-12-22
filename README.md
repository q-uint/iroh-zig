# iroh-zig

Zig bindings for [iroh](https://github.com/n0-computer/iroh), through a small Rust FFI in `ffi/`. Calls that wait take a `std.Io` and can time out or be canceled. Early development.

Requires Zig 0.17.1 and a Rust toolchain, `cargo` builds `ffi/` as part of `zig build`. Supports macOS on aarch64, and Linux on aarch64 and x86_64 with glibc or musl. Only tested on `std.Io.Threaded`.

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
zig build test
```

The FFI design is in [docs/ffi.md](docs/ffi.md).

## Versioning

Independent [SemVer](https://semver.org). Below 1.0, a minor bump breaks the Zig API and a patch bump does not.

| iroh-zig | iroh | Zig |
| --- | --- | --- |
| unreleased | 1.7 | 0.17.1 |
