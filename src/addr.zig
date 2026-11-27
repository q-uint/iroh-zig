const std = @import("std");
const c = @import("c");
const RustString = @import("util.zig").RustString;
const PublicKey = @import("key.zig").PublicKey;
const SecretKey = @import("key.zig").SecretKey;

pub const AddrError = error{ InvalidUrl, InvalidSocketAddr, InvalidEndpointAddr };

pub fn check(r: c.AddrResult_t) AddrError!void {
    return switch (r) {
        c.ADDR_RESULT_OK => {},
        c.ADDR_RESULT_INVALID_URL => error.InvalidUrl,
        c.ADDR_RESULT_INVALID_SOCKET_ADDR => error.InvalidSocketAddr,
        c.ADDR_RESULT_INVALID_ENDPOINT_ADDR => error.InvalidEndpointAddr,
        else => unreachable,
    };
}

/// An endpoint id plus the relay URLs and IP addresses it can be reached at.
/// Owns Rust allocations. Release it with `deinit`.
pub const EndpointAddr = struct {
    raw: c.EndpointAddr_t,

    /// An address with only an id. Add relay URLs or IP addresses to it.
    pub fn init(endpoint_id: PublicKey) EndpointAddr {
        return .{ .raw = c.endpoint_addr_new(endpoint_id.toC()) };
    }

    /// Parses an endpoint ticket, as produced by `toString`.
    pub fn parse(s: [:0]const u8) AddrError!EndpointAddr {
        var raw = c.endpoint_addr_default();
        errdefer c.endpoint_addr_free(raw);
        try check(c.endpoint_addr_from_string(s.ptr, &raw));
        return .{ .raw = raw };
    }

    pub fn deinit(a: EndpointAddr) void {
        c.endpoint_addr_free(a.raw);
    }

    /// Endpoint ticket representation.
    pub fn toString(a: *const EndpointAddr) RustString {
        return .fromC(c.endpoint_addr_as_str(&a.raw));
    }

    pub fn clone(a: *const EndpointAddr) EndpointAddr {
        const s = a.toString();
        defer s.deinit();
        return parse(s.slice()) catch unreachable;
    }

    pub fn id(a: *const EndpointAddr) PublicKey {
        return .fromC(a.raw.id);
    }

    pub fn relayUrlCount(a: *const EndpointAddr) usize {
        return a.raw.relay_urls.len;
    }

    pub fn relayUrl(a: *const EndpointAddr, i: usize) ?RustString {
        const url = c.endpoint_addr_relay_urls_nth(&a.raw, i) orelse return null;
        return .fromC(c.url_as_str(url.*));
    }

    pub fn ipAddrCount(a: *const EndpointAddr) usize {
        return a.raw.ip_addrs.len;
    }

    pub fn ipAddr(a: *const EndpointAddr, i: usize) ?RustString {
        const addr = c.endpoint_addr_ip_addrs_nth(&a.raw, i) orelse return null;
        return .fromC(c.socket_addr_as_str(addr));
    }

    pub fn addRelayUrl(a: *EndpointAddr, url: [:0]const u8) AddrError!void {
        var handle: ?*c.Url_t = c.url_default();
        errdefer c.url_free(handle);
        try check(c.url_from_string(url.ptr, &handle));
        c.endpoint_addr_add_relay_url(&a.raw, handle);
    }

    /// `addr` is `ip:port`, e.g. `127.0.0.1:1234` or `[::1]:1234`.
    pub fn addIpAddr(a: *EndpointAddr, addr: [:0]const u8) AddrError!void {
        var handle: ?*c.SocketAddr_t = c.socket_addr_default();
        errdefer c.socket_addr_free(handle);
        try check(c.socket_addr_from_string(addr.ptr, &handle));
        c.endpoint_addr_add_ip_addrs(&a.raw, handle);
    }
};

test "endpoint addr round trip" {
    const sk = SecretKey.generate();
    defer sk.deinit();

    var addr: EndpointAddr = .init(sk.public());
    defer addr.deinit();
    try addr.addRelayUrl("https://relay.example.com");
    try addr.addIpAddr("127.0.0.1:1234");

    const ticket = addr.toString();
    defer ticket.deinit();

    const parsed = try EndpointAddr.parse(ticket.slice());
    defer parsed.deinit();

    try std.testing.expectEqual(sk.public(), parsed.id());
    try std.testing.expectEqual(1, parsed.relayUrlCount());
    try std.testing.expectEqual(1, parsed.ipAddrCount());

    const url = parsed.relayUrl(0).?;
    defer url.deinit();
    try std.testing.expectEqualStrings("https://relay.example.com/", url.slice());

    const ip = parsed.ipAddr(0).?;
    defer ip.deinit();
    try std.testing.expectEqualStrings("127.0.0.1:1234", ip.slice());

    try std.testing.expectEqual(null, parsed.ipAddr(1));
}

test "invalid addrs" {
    try std.testing.expectError(error.InvalidEndpointAddr, EndpointAddr.parse("nope"));

    const sk = SecretKey.generate();
    defer sk.deinit();
    var addr: EndpointAddr = .init(sk.public());
    defer addr.deinit();
    try std.testing.expectError(error.InvalidUrl, addr.addRelayUrl("not a url"));
    try std.testing.expectError(error.InvalidSocketAddr, addr.addIpAddr("127.0.0.1"));
}
