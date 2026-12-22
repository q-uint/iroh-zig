const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const c = @import("c");
const root = @import("root.zig");
const Error = root.Error;
const Diagnostics = root.Diagnostics;
const op = @import("op.zig");
const Runtime = op.Runtime;
const Connection = @import("connection.zig").Connection;
const key = @import("key.zig");
const PublicKey = key.PublicKey;
const SecretKey = key.SecretKey;

/// How to reach an endpoint.
pub const EndpointAddr = struct {
    id: PublicKey,
    /// `ip:port`
    ip_addrs: []const []const u8 = &.{},
    relay_urls: []const []const u8 = &.{},

    pub const max_addrs = 64;

    /// Only for addresses returned by `Endpoint.addr`.
    pub fn deinit(a: EndpointAddr, gpa: Allocator) void {
        freeStrings(gpa, a.ip_addrs);
        freeStrings(gpa, a.relay_urls);
    }
};

pub fn freeStrings(gpa: Allocator, list: []const []const u8) void {
    for (list) |s| gpa.free(s);
    gpa.free(list);
}

fn takeStrings(gpa: Allocator, s: *c.irohz_strings) Allocator.Error![]const []const u8 {
    defer c.irohz_strings_free(s);
    const list = try gpa.alloc([]const u8, c.irohz_strings_len(s));
    var n: usize = 0;
    errdefer {
        for (list[0..n]) |item| gpa.free(item);
        gpa.free(list);
    }
    while (n < list.len) : (n += 1) {
        list[n] = try gpa.dupe(u8, std.mem.span(c.irohz_strings_get(s, n)));
    }
    return list;
}

fn byteList(out: []c.irohz_bytes, list: []const []const u8, what: []const u8, diag: ?*Diagnostics) Error![]c.irohz_bytes {
    if (list.len > out.len) {
        if (diag) |d| {
            const msg = std.fmt.bufPrint(&d.buf, "too many {s}, at most {d}", .{ what, out.len }) catch &d.buf;
            d.len = msg.len;
        }
        return error.InvalidArgument;
    }
    for (list, 0..) |s, i| out[i] = op.bytes(s);
    return out[0..list.len];
}

pub const Endpoint = struct {
    rt: Runtime,
    handle: *c.irohz_endpoint,

    pub const max_alpns = 16;

    pub const Relay = union(enum) {
        disabled,
        /// n0's production relays.
        default,
        /// n0's staging relays.
        staging,
        custom: []const []const u8,
    };

    /// The defaults match iroh's `N0` preset.
    pub const AddressLookup = struct {
        /// Publish and resolve addresses through n0's DNS.
        n0_dns: bool = true,
        /// Find endpoints on the local network.
        mdns: bool = false,
    };

    pub const Options = struct {
        alpns: []const []const u8 = &.{},
        /// `ip:port`. Binds the unspecified address of the family when null.
        bind_v4: ?[:0]const u8 = null,
        bind_v6: ?[:0]const u8 = null,
        /// A new key is generated when null. iroh keeps its own copy, which it
        /// wipes when the endpoint is freed.
        secret_key: ?*const SecretKey = null,
        relay: Relay = .default,
        address_lookup: AddressLookup = .{},
    };

    pub fn bind(rt: Runtime, io: Io, opts: Options, diag: ?*Diagnostics) Error!Endpoint {
        var alpns: [max_alpns]c.irohz_bytes = undefined;
        const alpn_list = try byteList(&alpns, opts.alpns, "alpns", diag);
        var relays: [EndpointAddr.max_addrs]c.irohz_bytes = undefined;
        const relay_list = try byteList(&relays, switch (opts.relay) {
            .custom => |urls| urls,
            else => &.{},
        }, "relay urls", diag);
        const copts: c.irohz_bind_options = .{
            .alpns = alpn_list.ptr,
            .alpns_len = alpn_list.len,
            .bind_v4 = if (opts.bind_v4) |a| a.ptr else null,
            .bind_v6 = if (opts.bind_v6) |a| a.ptr else null,
            .secret_key = if (opts.secret_key) |k| &k.bytes else null,
            .relay_mode = switch (opts.relay) {
                .disabled => c.IROHZ_RELAY_DISABLED,
                .default => c.IROHZ_RELAY_DEFAULT,
                .staging => c.IROHZ_RELAY_STAGING,
                .custom => c.IROHZ_RELAY_CUSTOM,
            },
            .relay_urls = relay_list.ptr,
            .relay_urls_len = relay_list.len,
            .n0_dns = opts.address_lookup.n0_dns,
            .mdns = opts.address_lookup.mdns,
        };
        const out = try op.call(io, .none, diag, c.irohz_endpoint_bind, .{ rt.handle, &copts });
        return .{ .rt = rt, .handle = @ptrCast(out.?) };
    }

    /// Frees the endpoint without closing it. Call `close` first, it waits
    /// for peers and so needs an `Io`.
    pub fn deinit(ep: Endpoint) void {
        c.irohz_endpoint_free(ep.handle);
    }

    /// Closes gracefully. Pending accepts complete with `error.Closed`.
    pub fn close(ep: Endpoint, io: Io, diag: ?*Diagnostics) Error!void {
        _ = try op.call(io, .none, diag, c.irohz_endpoint_close, .{ ep.rt.handle, ep.handle });
    }

    /// Waits until a relay server has accepted the endpoint. Never completes
    /// with `relay = .disabled`, so pass a timeout.
    pub fn online(ep: Endpoint, io: Io, timeout: Io.Timeout, diag: ?*Diagnostics) Error!void {
        _ = try op.call(io, timeout, diag, c.irohz_endpoint_online, .{ ep.rt.handle, ep.handle });
    }

    /// Tells the endpoint the network may have changed. Mostly needed on Android.
    pub fn networkChange(ep: Endpoint, io: Io, diag: ?*Diagnostics) Error!void {
        _ = try op.call(io, .none, diag, c.irohz_endpoint_network_change, .{ ep.rt.handle, ep.handle });
    }

    pub fn id(ep: Endpoint) PublicKey {
        var out: PublicKey = undefined;
        c.irohz_endpoint_id(ep.handle, &out.bytes);
        return out;
    }

    /// Every bound socket as `ip:port`. Free with `freeStrings`.
    pub fn boundAddrs(ep: Endpoint, gpa: Allocator) Allocator.Error![]const []const u8 {
        return takeStrings(gpa, c.irohz_endpoint_bound_addrs(ep.handle).?);
    }

    /// The addresses this endpoint can currently be reached at. Free with `EndpointAddr.deinit`.
    pub fn addr(ep: Endpoint, gpa: Allocator) Allocator.Error!EndpointAddr {
        var ips: ?*c.irohz_strings = null;
        var relays: ?*c.irohz_strings = null;
        c.irohz_endpoint_addr(ep.handle, &ips, &relays);
        const ip_addrs = takeStrings(gpa, ips.?) catch |e| {
            c.irohz_strings_free(relays);
            return e;
        };
        errdefer freeStrings(gpa, ip_addrs);
        return .{ .id = ep.id(), .ip_addrs = ip_addrs, .relay_urls = try takeStrings(gpa, relays.?) };
    }

    pub fn connect(
        ep: Endpoint,
        io: Io,
        remote: EndpointAddr,
        alpn: []const u8,
        timeout: Io.Timeout,
        diag: ?*Diagnostics,
    ) Error!Connection {
        var ips: [EndpointAddr.max_addrs]c.irohz_bytes = undefined;
        var relays: [EndpointAddr.max_addrs]c.irohz_bytes = undefined;
        const ip_list = try byteList(&ips, remote.ip_addrs, "ip addrs", diag);
        const relay_list = try byteList(&relays, remote.relay_urls, "relay urls", diag);
        const caddr: c.irohz_addr = .{
            .id = &remote.id.bytes,
            .ip_addrs = ip_list.ptr,
            .ip_addrs_len = ip_list.len,
            .relay_urls = relay_list.ptr,
            .relay_urls_len = relay_list.len,
        };
        const out = try op.call(io, timeout, diag, c.irohz_endpoint_connect, .{ ep.rt.handle, ep.handle, &caddr, op.bytes(alpn) });
        return .{ .rt = ep.rt, .handle = @ptrCast(out.?) };
    }

    pub fn accept(ep: Endpoint, io: Io, timeout: Io.Timeout, diag: ?*Diagnostics) Error!Connection {
        const out = try op.call(io, timeout, diag, c.irohz_endpoint_accept, .{ ep.rt.handle, ep.handle });
        return .{ .rt = ep.rt, .handle = @ptrCast(out.?) };
    }
};
