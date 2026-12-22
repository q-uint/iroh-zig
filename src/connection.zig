const std = @import("std");
const Io = std.Io;
const c = @import("c");
const root = @import("root.zig");
const Error = root.Error;
const Diagnostics = root.Diagnostics;
const op = @import("op.zig");
const Runtime = op.Runtime;
const stream = @import("stream.zig");
const BiStream = stream.BiStream;
const SendStream = stream.SendStream;
const RecvStream = stream.RecvStream;
const Buffer = stream.Buffer;
const PublicKey = @import("key.zig").PublicKey;

/// How a connection ended.
pub const Close = struct {
    handle: *c.irohz_close,

    pub const Application = struct {
        code: u64,
        /// Valid until `deinit`.
        reason: []const u8,
    };

    pub fn deinit(cl: Close) void {
        c.irohz_close_free(cl.handle);
    }

    /// Set when the peer closed with an application code.
    pub fn application(cl: Close) ?Application {
        var code: u64 = 0;
        var reason: c.irohz_bytes = undefined;
        if (!c.irohz_close_application(cl.handle, &code, &reason)) return null;
        return .{ .code = code, .reason = if (reason.len == 0) "" else reason.ptr[0..reason.len] };
    }

    pub fn message(cl: Close) [:0]const u8 {
        return std.mem.span(c.irohz_close_message(cl.handle));
    }
};

pub const Connection = struct {
    rt: Runtime,
    handle: *c.irohz_connection,

    /// Frees the connection. It stays open while streams on it are alive.
    pub fn deinit(conn: Connection) void {
        c.irohz_connection_free(conn.handle);
    }

    pub fn remoteId(conn: Connection) PublicKey {
        var out: PublicKey = undefined;
        c.irohz_connection_remote_id(conn.handle, &out.bytes);
        return out;
    }

    /// The ALPN the peers agreed on, valid while the connection is.
    pub fn alpn(conn: Connection) []const u8 {
        var len: usize = 0;
        const ptr = c.irohz_connection_alpn(conn.handle, &len);
        return if (len == 0) "" else ptr[0..len];
    }

    /// Closes immediately with an application error code and reason.
    pub fn close(conn: Connection, code: u64, reason: []const u8, diag: ?*Diagnostics) Error!void {
        var err: ?*c.irohz_error = null;
        try op.check(c.irohz_connection_close(conn.handle, code, op.bytes(reason), &err), err, diag);
    }

    /// Waits until the connection is closed by either side.
    pub fn closed(conn: Connection, io: Io, timeout: Io.Timeout, diag: ?*Diagnostics) Error!Close {
        const out = try op.call(io, timeout, diag, c.irohz_connection_closed, .{ conn.rt.handle, conn.handle });
        return .{ .handle = @ptrCast(out.?) };
    }

    /// Round trip time of the selected path, null while none is selected.
    pub fn rtt(conn: Connection) ?Io.Duration {
        const ns = c.irohz_connection_rtt_ns(conn.handle);
        return if (ns == 0) null else .fromNanoseconds(ns);
    }

    /// Ratio of lost to sent packets on the selected path.
    pub fn packetLoss(conn: Connection) f64 {
        return c.irohz_connection_packet_loss(conn.handle);
    }

    /// Null if datagrams are unsupported by the peer or disabled.
    pub fn maxDatagramSize(conn: Connection) ?usize {
        const n = c.irohz_connection_max_datagram_size(conn.handle);
        return if (n == 0) null else n;
    }

    /// Sends an unreliable datagram of at most `maxDatagramSize` bytes.
    pub fn sendDatagram(conn: Connection, data: []const u8, diag: ?*Diagnostics) Error!void {
        var err: ?*c.irohz_error = null;
        try op.check(c.irohz_connection_send_datagram(conn.handle, op.bytes(data), &err), err, diag);
    }

    pub fn readDatagram(conn: Connection, io: Io, timeout: Io.Timeout, diag: ?*Diagnostics) Error!Buffer {
        return .fromOp(try op.call(io, timeout, diag, c.irohz_connection_read_datagram, .{ conn.rt.handle, conn.handle }));
    }

    pub fn openUni(conn: Connection, io: Io, timeout: Io.Timeout, diag: ?*Diagnostics) Error!SendStream {
        const out = try op.call(io, timeout, diag, c.irohz_connection_open_uni, .{ conn.rt.handle, conn.handle });
        return .{ .rt = conn.rt, .handle = @ptrCast(out.?) };
    }

    /// Only completes once the peer has sent data on the stream.
    pub fn acceptUni(conn: Connection, io: Io, timeout: Io.Timeout, diag: ?*Diagnostics) Error!RecvStream {
        const out = try op.call(io, timeout, diag, c.irohz_connection_accept_uni, .{ conn.rt.handle, conn.handle });
        return .{ .rt = conn.rt, .handle = @ptrCast(out.?) };
    }

    pub fn openBi(conn: Connection, io: Io, timeout: Io.Timeout, diag: ?*Diagnostics) Error!BiStream {
        return .split(conn.rt, try op.call(io, timeout, diag, c.irohz_connection_open_bi, .{ conn.rt.handle, conn.handle }));
    }

    /// Only completes once the peer has sent data on the stream.
    pub fn acceptBi(conn: Connection, io: Io, timeout: Io.Timeout, diag: ?*Diagnostics) Error!BiStream {
        return .split(conn.rt, try op.call(io, timeout, diag, c.irohz_connection_accept_bi, .{ conn.rt.handle, conn.handle }));
    }
};
