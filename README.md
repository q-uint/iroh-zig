# iroh-zig

Zig bindings for [iroh](https://github.com/n0-computer/iroh), built on
[iroh-c-ffi](https://github.com/n0-computer/iroh-c-ffi). Early development.

Requires Zig 0.17.1. Supports macOS on aarch64, and Linux on aarch64 and
x86_64 with glibc 2.28+ or musl. These targets use a prebuilt iroh-c-ffi
from the `ffi-v*` releases. Pass `-Diroh-from-source` to build it with
`cargo` instead.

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

## Versioning

Independent [SemVer](https://semver.org). Below 1.0, a minor bump breaks the
Zig API and a patch bump does not. Releases only pin tagged iroh-c-ffi versions.

| iroh-zig | iroh-c-ffi | Zig |
| --- | --- | --- |
| unreleased | q-uint/iroh-c-ffi@30af2cc | 0.17.1 |
