//! Zig bindings for iroh. Every call that waits takes an `Io` and can be
//! canceled, see docs/ffi.md.
const std = @import("std");
const Io = std.Io;

pub const Error = error{
    Closed,
    InvalidArgument,
    /// Also returned when reading an op's wake fd fails.
    Io,
    Bind,
    Connect,
    Accept,
    Connection,
    Read,
    Write,
} || Io.OperateTimeoutError;

/// Logs iroh to stderr, filtered by the `IROH_LOG` environment variable, e.g.
/// `IROH_LOG=iroh=debug`. Only the first call has an effect.
pub fn enableTracing() void {
    @import("c").irohz_enable_tracing();
}

/// Receives the message of the last error, truncated to the buffer.
pub const Diagnostics = struct {
    buf: [512]u8 = undefined,
    len: usize = 0,

    pub fn message(d: *const Diagnostics) []const u8 {
        return d.buf[0..d.len];
    }
};

pub const Runtime = @import("op.zig").Runtime;
const key = @import("key.zig");
pub const PublicKey = key.PublicKey;
pub const SecretKey = key.SecretKey;
const endpoint = @import("endpoint.zig");
pub const Endpoint = endpoint.Endpoint;
pub const EndpointAddr = endpoint.EndpointAddr;
pub const freeStrings = endpoint.freeStrings;
const connection = @import("connection.zig");
pub const Connection = connection.Connection;
pub const Close = connection.Close;
const stream = @import("stream.zig");
pub const SendStream = stream.SendStream;
pub const RecvStream = stream.RecvStream;
pub const BiStream = stream.BiStream;
pub const Buffer = stream.Buffer;

const testing = std.testing;
const test_alpn = "iroh-zig/test/0";
/// Loopback only, never touches the network.
const test_opts: Endpoint.Options = .{
    .alpns = &.{test_alpn},
    .bind_v4 = "127.0.0.1:0",
    .relay = .disabled,
    .address_lookup = .{ .n0_dns = false },
};

const Family = enum { v4, v6 };

/// `ep`'s address with only its loopback socket of `family`.
fn loopbackAddr(gpa: std.mem.Allocator, ep: Endpoint, family: Family) !EndpointAddr {
    const prefix = switch (family) {
        .v4 => "127.0.0.1:",
        .v6 => "[::1]:",
    };
    const bound = try ep.boundAddrs(gpa);
    defer freeStrings(gpa, bound);
    for (bound) |a| {
        if (!std.mem.startsWith(u8, a, prefix)) continue;
        const ips = try gpa.alloc([]const u8, 1);
        errdefer gpa.free(ips);
        ips[0] = try gpa.dupe(u8, a);
        return .{ .id = ep.id(), .ip_addrs = ips };
    }
    return error.NoLoopbackAddr;
}

/// Two endpoints on loopback with a connection between them.
const Pair = struct {
    rt: Runtime,
    server: Endpoint,
    client: Endpoint,
    server_conn: Connection,
    client_conn: Connection,

    fn init(io: Io) !Pair {
        return initFamily(io, .v4);
    }

    fn initFamily(io: Io, family: Family) !Pair {
        const opts: Endpoint.Options = switch (family) {
            .v4 => test_opts,
            .v6 => .{ .alpns = &.{test_alpn}, .bind_v6 = "[::1]:0", .relay = .disabled, .address_lookup = .{ .n0_dns = false } },
        };
        const rt: Runtime = try .init(null);
        errdefer rt.deinit();
        const server: Endpoint = try .bind(rt, io, opts, null);
        errdefer server.deinit();
        const client: Endpoint = try .bind(rt, io, opts, null);
        errdefer client.deinit();

        const addr = try loopbackAddr(testing.allocator, server, family);
        defer addr.deinit(testing.allocator);

        var accepting = try io.concurrent(Endpoint.accept, .{ server, io, .none, null });
        const client_conn = client.connect(io, addr, test_alpn, .none, null) catch |e| {
            if (accepting.cancel(io)) |sc| sc.deinit() else |_| {}
            return e;
        };
        errdefer client_conn.deinit();
        const server_conn = try accepting.await(io);
        return .{ .rt = rt, .server = server, .client = client, .server_conn = server_conn, .client_conn = client_conn };
    }

    fn deinit(p: Pair, io: Io) void {
        p.client_conn.deinit();
        p.server_conn.deinit();
        p.client.close(io, null) catch {};
        p.server.close(io, null) catch {};
        p.client.deinit();
        p.server.deinit();
        p.rt.deinit();
    }
};

test "connect and accept" {
    const io = testing.io;
    const p: Pair = try .init(io);
    defer p.deinit(io);
    try testing.expectEqual(p.client.id(), p.server_conn.remoteId());
    try testing.expectEqual(p.server.id(), p.client_conn.remoteId());
    try testing.expect(p.client_conn.rtt() != null);
    try testing.expectEqualStrings(test_alpn, p.server_conn.alpn());
    try testing.expectEqualStrings(test_alpn, p.client_conn.alpn());
}

test "online times out without a relay, network change completes" {
    const io = testing.io;
    const rt: Runtime = try .init(null);
    defer rt.deinit();
    const ep: Endpoint = try .bind(rt, io, test_opts, null);
    defer ep.deinit();
    defer ep.close(io, null) catch {};

    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(100), .clock = .awake } };
    try testing.expectError(error.Timeout, ep.online(io, timeout, null));
    try ep.networkChange(io, null);
}

test "connect over IPv6" {
    const io = testing.io;
    const p: Pair = try .initFamily(io, .v6);
    defer p.deinit(io);
    try testing.expectEqual(p.client.id(), p.server_conn.remoteId());
}

test "endpoint addr" {
    const io = testing.io;
    const p: Pair = try .init(io);
    defer p.deinit(io);
    const addr = try p.server.addr(testing.allocator);
    defer addr.deinit(testing.allocator);
    try testing.expectEqual(p.server.id(), addr.id);
    try testing.expectEqual(0, addr.relay_urls.len);
}

test "secret key generated in Zig matches iroh" {
    const io = testing.io;
    var sk: SecretKey = .generate(io);
    defer sk.deinit();
    const rt: Runtime = try .init(null);
    defer rt.deinit();
    var opts = test_opts;
    opts.secret_key = &sk;
    const ep: Endpoint = try .bind(rt, io, opts, null);
    defer ep.deinit();
    defer ep.close(io, null) catch {};
    try testing.expectEqual(sk.public(), ep.id());
}

test "key strings" {
    const io = testing.io;
    var sk: SecretKey = .generate(io);
    defer sk.deinit();
    var sk_hex = std.fmt.bytesToHex(sk.bytes, .lower) ++ [1]u8{0};
    defer std.crypto.secureZero(u8, &sk_hex);
    var parsed = try SecretKey.parse(sk_hex[0..64 :0], null);
    defer parsed.deinit();
    try testing.expectEqual(sk, parsed);

    const pk = sk.public();
    var buf: [65]u8 = undefined;
    const pk_hex = try std.fmt.bufPrint(&buf, "{f}\x00", .{pk});
    try testing.expectEqual(pk, try PublicKey.parse(pk_hex[0..64 :0], null));

    var wiped = sk;
    wiped.deinit();
    try testing.expectEqual(@as([32]u8, @splat(0)), wiped.bytes);

    var diag: Diagnostics = .{};
    try testing.expectError(error.InvalidArgument, PublicKey.parse("nope", &diag));
    try testing.expectEqualStrings("invalid public key", diag.message());
}

test "uni stream read to end" {
    const io = testing.io;
    const p: Pair = try .init(io);
    defer p.deinit(io);

    const send = try p.client_conn.openUni(io, .none, null);
    defer send.deinit();
    try send.write(io, "hello", .none, null);
    try send.finish(null);

    const recv = try p.server_conn.acceptUni(io, .none, null);
    defer recv.deinit();
    try testing.expectEqual(send.id(), recv.id());
    const data = try recv.readToEnd(io, 1024, .none, null);
    defer data.deinit();
    try testing.expectEqualStrings("hello", data.bytes());

    const long = try p.client_conn.openUni(io, .none, null);
    defer long.deinit();
    try long.write(io, "hello", .none, null);
    try long.finish(null);
    const long_recv = try p.server_conn.acceptUni(io, .none, null);
    defer long_recv.deinit();
    try testing.expectError(error.Read, long_recv.readToEnd(io, 2, .none, null));
}

test "datagram" {
    const io = testing.io;
    const p: Pair = try .init(io);
    defer p.deinit(io);

    try testing.expect(p.client_conn.maxDatagramSize() != null);
    try p.client_conn.sendDatagram("ping", null);
    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } };
    const data = try p.server_conn.readDatagram(io, timeout, null);
    defer data.deinit();
    try testing.expectEqualStrings("ping", data.bytes());
}

test "peer close code and reason" {
    const io = testing.io;
    const p: Pair = try .init(io);
    defer p.deinit(io);

    try p.client_conn.close(42, "bye", null);
    const close = try p.server_conn.closed(io, .none, null);
    defer close.deinit();
    const app = close.application() orelse return error.TestUnexpectedResult;
    try testing.expectEqual(42, app.code);
    try testing.expectEqualStrings("bye", app.reason);

    const local = try p.client_conn.closed(io, .none, null);
    defer local.deinit();
    try testing.expect(local.application() == null);
    try testing.expect(local.message().len > 0);
}

test "accept times out or is canceled, the endpoint still closes" {
    const io = testing.io;
    const rt: Runtime = try .init(null);
    defer rt.deinit();
    const server: Endpoint = try .bind(rt, io, test_opts, null);
    defer server.deinit();

    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(100), .clock = .awake } };
    try testing.expectError(error.Timeout, server.accept(io, timeout, null));

    var accepting = try io.concurrent(Endpoint.accept, .{ server, io, .none, null });
    try io.sleep(.fromMilliseconds(50), .awake);
    if (accepting.cancel(io)) |conn| {
        conn.deinit();
        return error.TestUnexpectedResult;
    } else |e| try testing.expectEqual(error.Canceled, e);

    try server.close(io, null);
}

test "bind errors carry a message" {
    const io = testing.io;
    const gpa = testing.allocator;
    const rt: Runtime = try .init(null);
    defer rt.deinit();
    var diag: Diagnostics = .{};

    var opts = test_opts;
    opts.bind_v4 = "[::1]:0";
    try testing.expectError(error.InvalidArgument, Endpoint.bind(rt, io, opts, &diag));
    try testing.expectEqualStrings("invalid IPv4 socket address", diag.message());

    opts = test_opts;
    opts.relay = .{ .custom = &.{"nope"} };
    try testing.expectError(error.InvalidArgument, Endpoint.bind(rt, io, opts, &diag));
    try testing.expectEqualStrings("invalid relay url: nope", diag.message());

    const many: [EndpointAddr.max_addrs + 1][]const u8 = @splat("https://relay.example");
    opts.relay = .{ .custom = &many };
    try testing.expectError(error.InvalidArgument, Endpoint.bind(rt, io, opts, &diag));
    try testing.expectEqualStrings("too many relay urls, at most 64", diag.message());

    const first: Endpoint = try .bind(rt, io, test_opts, &diag);
    defer first.deinit();
    defer first.close(io, null) catch {};
    try testing.expectEqualStrings("", diag.message());

    const taken = try loopbackAddr(gpa, first, .v4);
    defer taken.deinit(gpa);
    const taken_z = try gpa.dupeSentinel(u8, taken.ip_addrs[0], 0);
    defer gpa.free(taken_z);
    opts = test_opts;
    opts.bind_v4 = taken_z;
    try testing.expectError(error.Bind, Endpoint.bind(rt, io, opts, &diag));
    try testing.expect(std.mem.indexOf(u8, diag.message(), "os error") != null);
}

fn readAll(r: RecvStream, io: Io, buf: []u8) ![]u8 {
    var len: usize = 0;
    while (len < buf.len) {
        const n = try r.read(io, buf[len..], .none, null);
        if (n == 0) return buf[0..len];
        len += n;
    }
    return error.StreamTooLong;
}

fn serveEcho(conn: Connection, io: Io) !void {
    const bi = try conn.acceptBi(io, .none, null);
    defer bi.deinit();
    var buf: [64]u8 = undefined;
    try bi.send.write(io, try readAll(bi.recv, io, &buf), .none, null);
    try bi.send.finish(null);
    (try conn.closed(io, .none, null)).deinit();
}

fn echo(conn: Connection, io: Io) !void {
    const bi = try conn.openBi(io, .none, null);
    defer bi.deinit();
    try bi.send.write(io, "hello", .none, null);
    try bi.send.finish(null);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("hello", try readAll(bi.recv, io, &buf));
    try conn.close(0, "done", null);
}

test "echo over a bidirectional stream" {
    const io = testing.io;
    const p: Pair = try .init(io);
    defer p.deinit(io);

    var serving = try io.concurrent(serveEcho, .{ p.server_conn, io });
    const client_result = echo(p.client_conn, io);
    const server_result = if (client_result) |_| serving.await(io) else |_| serving.cancel(io);
    try client_result;
    try server_result;
}
