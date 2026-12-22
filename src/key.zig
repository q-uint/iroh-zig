const std = @import("std");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;
const c = @import("c");
const root = @import("root.zig");
const Error = root.Error;
const Diagnostics = root.Diagnostics;
const op = @import("op.zig");

/// An endpoint id.
pub const PublicKey = struct {
    bytes: [32]u8,

    /// Accepts hex or base32, and checks the key is a valid curve point.
    pub fn parse(s: [:0]const u8, diag: ?*Diagnostics) Error!PublicKey {
        var key: PublicKey = undefined;
        var err: ?*c.irohz_error = null;
        try op.check(c.irohz_public_key_parse(s.ptr, &key.bytes, &err), err, diag);
        return key;
    }

    /// Lowercase hex, as iroh prints it.
    pub fn format(k: PublicKey, w: *Io.Writer) Io.Writer.Error!void {
        try w.writeAll(&std.fmt.bytesToHex(k.bytes, .lower));
    }

    pub fn eql(a: PublicKey, b: PublicKey) bool {
        return std.mem.eql(u8, &a.bytes, &b.bytes);
    }
};

/// An Ed25519 seed, the same as iroh's `SecretKey`. Pass it by pointer and
/// wipe it with `deinit`.
pub const SecretKey = struct {
    bytes: [32]u8,

    pub fn generate(io: Io) SecretKey {
        var pair = Ed25519.KeyPair.generate(io);
        defer std.crypto.secureZero(u8, &pair.secret_key.bytes);
        return .{ .bytes = pair.secret_key.seed() };
    }

    pub fn deinit(k: *SecretKey) void {
        std.crypto.secureZero(u8, &k.bytes);
    }

    /// Accepts hex or base32.
    pub fn parse(s: [:0]const u8, diag: ?*Diagnostics) Error!SecretKey {
        var key: SecretKey = undefined;
        var err: ?*c.irohz_error = null;
        try op.check(c.irohz_secret_key_parse(s.ptr, &key.bytes, &err), err, diag);
        return key;
    }

    pub fn public(k: *const SecretKey) PublicKey {
        // A clamped scalar times the base point is never the identity.
        var pair = Ed25519.KeyPair.generateDeterministic(k.bytes) catch unreachable;
        defer std.crypto.secureZero(u8, &pair.secret_key.bytes);
        return .{ .bytes = pair.public_key.bytes };
    }
};
