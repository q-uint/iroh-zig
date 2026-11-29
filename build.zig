const std = @import("std");
const Translator = @import("translate_c").Translator;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const from_source = b.option(
        bool,
        "iroh-from-source",
        "Build libiroh_c_ffi from source with cargo instead of using a prebuilt archive",
    ) orelse (prebuiltName(target.result) == null);

    // `null` means a lazy dependency still has to be fetched. The build runner
    // fetches it and re-runs this function.
    const ffi = (if (from_source)
        ffiFromSource(b, target)
    else
        ffiPrebuilt(b, target.result)) orelse return;

    const ffi_step = b.step("ffi", "Install libiroh_c_ffi.a and irohnet.h");
    ffi_step.dependOn(&b.addInstallFile(ffi.lib, "lib/libiroh_c_ffi.a").step);
    ffi_step.dependOn(&b.addInstallFile(ffi.header, "include/irohnet.h").step);

    // Raw bindings: irohnet.h translated to Zig, with libiroh_c_ffi linked in.
    const c: Translator = .init(b.dependency("translate_c", .{}), .{
        .name = "irohnet",
        .c_source_file = ffi.header,
        .target = target,
        .optimize = optimize,
    });
    c.mod.addObjectFile(ffi.lib);
    linkSystemDeps(c.mod, target.result);

    // Idiomatic wrapper on top of the raw bindings.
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
    const translate_step = b.step("translate", "Install the translated irohnet.zig");
    translate_step.dependOn(&b.addInstallFile(c.output_file, "irohnet.zig").step);
}

const Ffi = struct {
    /// The static library (`libiroh_c_ffi.a`).
    lib: std.Build.LazyPath,
    /// The matching `irohnet.h`.
    header: std.Build.LazyPath,
};

/// Runs `cargo build` on the iroh-c-ffi source package. C code in its
/// dependencies is compiled with `zig cc` for the same target, so a glibc
/// version in `-Dtarget` (e.g. `x86_64-linux-gnu.2.28`) applies to it too.
fn ffiFromSource(b: *std.Build, target: std.Build.ResolvedTarget) ?Ffi {
    const t = target.result;
    const dep = b.lazyDependency("iroh_c_ffi", .{}) orelse return null;
    const triple = rustTriple(t) orelse std.debug.panic(
        "building libiroh_c_ffi from source is not supported for {t}-{t}-{t}",
        .{ t.cpu.arch, t.os.tag, t.abi },
    );

    const cargo = b.addSystemCommand(&.{ "cargo", "rustc", "--quiet", "--release", "--locked", "--lib", "--crate-type", "staticlib" });
    cargo.setName("cargo build iroh-c-ffi");
    cargo.addArg("--manifest-path");
    cargo.addFileArg(dep.path("Cargo.toml"));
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

    return .{
        .lib = target_dir.path(b, b.fmt("{s}/release/libiroh_c_ffi.a", .{triple})),
        .header = dep.path("irohnet.h"),
    };
}

/// Uses the archive from the ffi-v* GitHub release that matches the target.
fn ffiPrebuilt(b: *std.Build, t: std.Target) ?Ffi {
    const name = prebuiltName(t) orelse std.debug.panic(
        "no prebuilt libiroh_c_ffi for {t}-{t}-{t}; pass -Diroh-from-source=true",
        .{ t.cpu.arch, t.os.tag, t.abi },
    );
    const dep = b.lazyDependency(name, .{}) orelse return null;
    return .{
        .lib = dep.path("libiroh_c_ffi.a"),
        .header = dep.path("irohnet.h"),
    };
}

/// The gnu archives link against glibc 2.28, so older glibc targets have to
/// build from source.
fn prebuiltName(t: std.Target) ?[]const u8 {
    return switch (t.os.tag) {
        .macos => switch (t.cpu.arch) {
            .aarch64 => "iroh_c_ffi_aarch64_macos",
            else => null,
        },
        .linux => if (t.abi.isMusl()) switch (t.cpu.arch) {
            .aarch64 => "iroh_c_ffi_aarch64_linux_musl",
            .x86_64 => "iroh_c_ffi_x86_64_linux_musl",
            else => null,
        } else if (t.abi.isGnu() and t.os.version_range.linux.glibc.order(.{ .major = 2, .minor = 28, .patch = 0 }) != .lt) switch (t.cpu.arch) {
            .aarch64 => "iroh_c_ffi_aarch64_linux_gnu",
            .x86_64 => "iroh_c_ffi_x86_64_linux_gnu",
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
