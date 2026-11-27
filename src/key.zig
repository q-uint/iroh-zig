const std = @import("std");
const c = @import("c");
const RustString = @import("util.zig").RustString;

pub const KeyError = error{ InvalidPublicKey, InvalidSecretKey };

fn check(r: c.KeyResult_t) KeyError!void {
    return switch (r) {
        c.KEY_RESULT_OK => {},
        c.KEY_RESULT_INVALID_PUBLIC_KEY => error.InvalidPublicKey,
        c.KEY_RESULT_INVALID_SECRET_KEY => error.InvalidSecretKey,
        else => unreachable,
    };
}

/// An ed25519 public key. It identifies an endpoint. Plain value, nothing to free.
pub const PublicKey = struct {
    bytes: [32]u8,

    pub fn fromC(k: c.PublicKey_t) PublicKey {
        return .{ .bytes = k.key.idx };
    }

    pub fn toC(k: PublicKey) c.PublicKey_t {
        return .{ .key = .{ .idx = k.bytes } };
    }

    /// Parses lowercase hex or unpadded base32.
    pub fn parse(s: [:0]const u8) KeyError!PublicKey {
        var out = c.public_key_default();
        try check(c.public_key_from_string(s.ptr, &out));
        return fromC(out);
    }

    /// Lowercase hex.
    pub fn toString(k: PublicKey) RustString {
        const ck = k.toC();
        return .fromC(c.public_key_as_str(&ck));
    }
};

/// An ed25519 secret key. Owns a Rust allocation. Release it with `deinit`.
pub const SecretKey = struct {
    handle: *c.SecretKey_t,

    /// Generates a new key from OS randomness.
    pub fn generate() SecretKey {
        return .{ .handle = c.secret_key_generate().? };
    }

    /// Parses lowercase hex or unpadded base32.
    pub fn parse(s: [:0]const u8) KeyError!SecretKey {
        var handle: ?*c.SecretKey_t = c.secret_key_default();
        errdefer c.secret_key_free(handle);
        try check(c.secret_key_from_string(s.ptr, &handle));
        return .{ .handle = handle.? };
    }

    pub fn deinit(k: SecretKey) void {
        c.secret_key_free(k.handle);
    }

    pub fn public(k: SecretKey) PublicKey {
        return .fromC(c.secret_key_public(k.handle));
    }

    /// Lowercase hex.
    pub fn toString(k: SecretKey) RustString {
        return .fromC(c.secret_key_as_str(k.handle));
    }
};

test "secret key round trip" {
    const sk = SecretKey.generate();
    defer sk.deinit();

    const str = sk.toString();
    defer str.deinit();

    const parsed = try SecretKey.parse(str.slice());
    defer parsed.deinit();

    try std.testing.expectEqual(sk.public(), parsed.public());
}

test "public key round trip" {
    const sk = SecretKey.generate();
    defer sk.deinit();
    const pk = sk.public();

    const str = pk.toString();
    defer str.deinit();

    try std.testing.expectEqual(pk, try PublicKey.parse(str.slice()));
}

test "invalid keys" {
    try std.testing.expectError(error.InvalidPublicKey, PublicKey.parse("not a key"));
    try std.testing.expectError(error.InvalidSecretKey, SecretKey.parse("not a key"));
}
