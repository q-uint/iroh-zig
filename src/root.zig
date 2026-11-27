//! Zig bindings for iroh, built on top of iroh-c-ffi.
const std = @import("std");

/// The raw translated `irohnet.h`, for anything not wrapped yet.
pub const c = @import("c");

const util = @import("util.zig");
const key = @import("key.zig");
const addr = @import("addr.zig");
const endpoint = @import("endpoint.zig");
const stream = @import("stream.zig");

pub const RustString = util.RustString;
pub const RustBuffer = util.RustBuffer;
pub const enableTracing = util.enableTracing;

pub const KeyError = key.KeyError;
pub const PublicKey = key.PublicKey;
pub const SecretKey = key.SecretKey;

pub const AddrError = addr.AddrError;
pub const EndpointAddr = addr.EndpointAddr;

pub const Error = endpoint.Error;
pub const RelayMode = endpoint.RelayMode;
pub const Discovery = endpoint.Discovery;
pub const Endpoint = endpoint.Endpoint;
pub const Connection = endpoint.Connection;

pub const SendStream = stream.SendStream;
pub const RecvStream = stream.RecvStream;
pub const BiStream = stream.BiStream;

test {
    _ = key;
    _ = addr;
}

const test_alpn = "iroh-zig/test/0";

fn serveEcho(ep: Endpoint, result: *?anyerror) void {
    serveEchoInner(ep) catch |err| {
        result.* = err;
    };
}

fn serveEchoInner(ep: Endpoint) !void {
    const conn = try ep.accept(test_alpn);
    {
        errdefer conn.deinit();
        const bi = try conn.acceptBi();
        defer bi.recv.deinit();
        {
            errdefer bi.send.deinit();
            const msg = try bi.recv.readToEnd(1024, 5000);
            defer msg.deinit();
            try bi.send.write(msg.bytes());
        }
        try bi.send.finish();
    }
    try conn.closed();
}

fn loopbackAddr(ep: Endpoint) !EndpointAddr {
    const full = try ep.addr();
    defer full.deinit();
    var loopback: EndpointAddr = .init(full.id());
    errdefer loopback.deinit();
    for (0..full.ipAddrCount()) |i| {
        const ip = full.ipAddr(i).?;
        defer ip.deinit();
        if (std.mem.startsWith(u8, ip.slice(), "127.0.0.1:")) {
            try loopback.addIpAddr(ip.slice());
            return loopback;
        }
    }
    return error.NoLoopbackAddr;
}

test "echo over a bidirectional stream" {
    const opts: Endpoint.Options = .{
        .relay_mode = .disabled,
        .alpns = &.{test_alpn},
        .bind_v4 = "127.0.0.1:0",
    };

    // A failure leaves the server thread blocked in `accept`, which holds the
    // endpoint's lock. Closing the server endpoint then would deadlock, so it
    // is only closed after the thread has finished.
    const server = try Endpoint.bind(opts);
    const client = try Endpoint.bind(opts);
    defer client.deinit();

    const server_addr = try loopbackAddr(server);
    defer server_addr.deinit();

    var server_result: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, serveEcho, .{ server, &server_result });

    const conn = try client.connect(test_alpn, &server_addr);
    {
        errdefer conn.deinit();
        const bi = try conn.openBi();
        defer bi.recv.deinit();
        {
            errdefer bi.send.deinit();
            try bi.send.write("hello iroh");
        }
        try bi.send.finish();

        const reply = try bi.recv.readToEnd(1024, 5000);
        defer reply.deinit();
        try std.testing.expectEqualStrings("hello iroh", reply.bytes());
    }
    conn.close();

    thread.join();
    server.deinit();
    if (server_result) |err| return err;
}
