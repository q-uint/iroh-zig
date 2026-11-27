//! C compiler for cargo builds. Runs `zig cc` for the target in
//! `IROH_ZIG_CC_TARGET` and drops the `--target=` flag cc-rs adds, which uses
//! LLVM names Zig does not accept (e.g. `arm64-apple-macosx`).
const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const zig = init.environ_map.get("IROH_ZIG_EXE") orelse return error.MissingZigExe;
    const target = init.environ_map.get("IROH_ZIG_CC_TARGET") orelse return error.MissingTarget;

    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ zig, "cc", "-target", target });
    for (args[1..]) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) continue;
        try argv.append(arena, arg);
    }
    return std.process.replace(init.io, .{ .argv = argv.items });
}
