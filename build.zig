const std = @import("std");
const Translator = @import("translate_c").Translator;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const from_source = b.option(
        bool,
        "irohz-from-source",
        "Build libirohz from ffi/ with cargo instead of using the prebuilt archive",
    ) orelse (prebuiltName(target.result) == null);

    const ffi: struct { lib: std.Build.LazyPath, header: std.Build.LazyPath } = if (from_source) .{
        .lib = cargoStaticLib(b, target, b.path("ffi/Cargo.toml"), "irohz"),
        .header = b.path("ffi/irohz.h"),
    } else prebuilt: {
        // `null` means the lazy dependency still has to be fetched. The build
        // runner fetches it and runs this function again.
        const dep = b.lazyDependency(prebuiltName(target.result).?, .{}) orelse return;
        break :prebuilt .{ .lib = dep.path("libirohz.a"), .header = dep.path("irohz.h") };
    };
    const lib = ffi.lib;
    const header = ffi.header;

    const ffi_step = b.step("ffi", "Install libirohz.a and irohz.h");
    ffi_step.dependOn(&b.addInstallFile(lib, "lib/libirohz.a").step);
    ffi_step.dependOn(&b.addInstallFile(header, "include/irohz.h").step);

    const c: Translator = .init(b.dependency("translate_c", .{}), .{
        .name = "irohz",
        .c_source_file = header,
        .target = target,
        .optimize = optimize,
    });
    c.mod.addObjectFile(lib);
    linkSystemDeps(c.mod, target.result);

    const mod = b.addModule("iroh", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "c", .module = c.mod }},
    });

    const tests = b.addTest(.{ .root_module = mod });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    // `zig build translate` installs the generated bindings for inspection.
    const translate_step = b.step("translate", "Install the translated irohz.zig");
    translate_step.dependOn(&b.addInstallFile(c.output_file, "irohz.zig").step);
}

/// Runs `cargo build` on a Rust package and returns its static library. C
/// code in its dependencies is compiled with `zig cc` for the same target, so
/// a glibc version in `-Dtarget` (e.g. `x86_64-linux-gnu.2.28`) applies to it too.
fn cargoStaticLib(b: *std.Build, target: std.Build.ResolvedTarget, manifest: std.Build.LazyPath, name: []const u8) std.Build.LazyPath {
    const t = target.result;
    const triple = rustTriple(t) orelse std.debug.panic(
        "building lib{s} is not supported for {t}-{t}-{t}",
        .{ name, t.cpu.arch, t.os.tag, t.abi },
    );

    const cargo = b.addSystemCommand(&.{ "cargo", "rustc", "--quiet", "--release", "--locked", "--lib", "--crate-type", "staticlib" });
    cargo.setName(b.fmt("cargo build {s}", .{name}));
    cargo.has_side_effects = true;
    cargo.addArg("--manifest-path");
    cargo.addFileArg(manifest);
    cargo.addArgs(&.{ "--target", triple });
    const target_dir = cargo.addPrefixedOutputDirectoryArg("--target-dir=", "cargo-target");

    const zig_cc = b.addExecutable(.{
        .name = "zig-cc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zig-cc.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
        }),
    });
    const cc_var = b.fmt("CC_{s}", .{triple});
    std.mem.replaceScalar(u8, cc_var, '-', '_');
    cargo.addDecoratedDirectoryArg(
        b.fmt("--config=env.{s}.value=\"", .{cc_var}),
        zig_cc.getEmittedBinDirectory(),
        b.fmt("/{s}\"", .{zig_cc.out_filename}),
    );
    cargo.addArg(b.fmt("--config=env.{s}.relative=true", .{cc_var}));
    cargo.setEnvironmentVariable("IROH_RUSTC_VERSION", b.run(&.{ "rustc", "-vV" }));
    cargo.setEnvironmentVariable("IROH_ZIG_EXE", b.graph.zig_exe);
    cargo.setEnvironmentVariable(
        "IROH_ZIG_CC_TARGET",
        target.query.zigTriple(b.allocator) catch @panic("OOM"),
    );

    return target_dir.path(b, b.fmt("{s}/release/lib{s}.a", .{ triple, name }));
}

/// The archive from the ffi-v* release for `t`. The gnu archives link against
/// glibc 2.28, so older glibc targets build from source.
fn prebuiltName(t: std.Target) ?[]const u8 {
    return switch (t.os.tag) {
        .macos => switch (t.cpu.arch) {
            .aarch64 => "irohz_aarch64_macos",
            else => null,
        },
        .linux => if (t.abi.isMusl()) switch (t.cpu.arch) {
            .aarch64 => "irohz_aarch64_linux_musl",
            .x86_64 => "irohz_x86_64_linux_musl",
            else => null,
        } else if (t.abi.isGnu() and t.os.version_range.linux.glibc.order(.{ .major = 2, .minor = 28, .patch = 0 }) != .lt) switch (t.cpu.arch) {
            .aarch64 => "irohz_aarch64_linux_gnu",
            .x86_64 => "irohz_x86_64_linux_gnu",
            else => null,
        } else null,
        else => null,
    };
}

fn rustTriple(t: std.Target) ?[]const u8 {
    return switch (t.os.tag) {
        .macos => switch (t.cpu.arch) {
            .aarch64 => "aarch64-apple-darwin",
            else => null,
        },
        .linux => switch (t.cpu.arch) {
            .aarch64 => if (t.abi.isMusl()) "aarch64-unknown-linux-musl" else "aarch64-unknown-linux-gnu",
            .x86_64 => if (t.abi.isMusl()) "x86_64-unknown-linux-musl" else "x86_64-unknown-linux-gnu",
            else => null,
        },
        else => null,
    };
}

/// System libraries the Rust static archive depends on. Verify against
/// `cargo rustc --release --lib --crate-type staticlib -- --print native-static-libs`.
fn linkSystemDeps(mod: *std.Build.Module, t: std.Target) void {
    switch (t.os.tag) {
        .macos => {
            mod.linkFramework("CoreFoundation", .{});
            mod.linkFramework("CoreWLAN", .{});
            mod.linkFramework("Foundation", .{});
            mod.linkFramework("Security", .{});
            mod.linkFramework("SecurityFoundation", .{});
            mod.linkFramework("SystemConfiguration", .{});
            mod.linkSystemLibrary("objc", .{});
        },
        .linux => mod.linkSystemLibrary("unwind", .{}),
        else => {},
    }
}
