const std = @import("std");
const Io = std.Io;
const c = @import("c");
const root = @import("root.zig");
const Error = root.Error;
const Diagnostics = root.Diagnostics;
const op = @import("op.zig");
const Runtime = op.Runtime;

pub const SendStream = struct {
    rt: Runtime,
    handle: *c.irohz_send,

    pub fn deinit(s: SendStream) void {
        c.irohz_send_free(s.handle);
    }

    pub fn write(s: SendStream, io: Io, data: []const u8, timeout: Io.Timeout, diag: ?*Diagnostics) Error!void {
        _ = try op.call(io, timeout, diag, c.irohz_send_write, .{ s.rt.handle, s.handle, op.bytes(data) });
    }

    /// Ends the stream. Fails with `error.InvalidArgument` while a write is pending.
    pub fn finish(s: SendStream, diag: ?*Diagnostics) Error!void {
        var err: ?*c.irohz_error = null;
        try op.check(c.irohz_send_finish(s.handle, &err), err, diag);
    }

    pub fn id(s: SendStream) u64 {
        return c.irohz_send_id(s.handle);
    }
};

/// Bytes owned by the FFI.
pub const Buffer = struct {
    handle: *c.irohz_buffer,

    pub fn fromOp(out: ?*anyopaque) Buffer {
        return .{ .handle = @ptrCast(out.?) };
    }

    pub fn bytes(b: Buffer) []const u8 {
        var len: usize = 0;
        const data = c.irohz_buffer_data(b.handle, &len);
        return data[0..len];
    }

    pub fn deinit(b: Buffer) void {
        c.irohz_buffer_free(b.handle);
    }
};

pub const RecvStream = struct {
    rt: Runtime,
    handle: *c.irohz_recv,

    pub fn deinit(r: RecvStream) void {
        c.irohz_recv_free(r.handle);
    }

    /// Returns 0 at the end of the stream. `buf` must not be empty.
    pub fn read(r: RecvStream, io: Io, buf: []u8, timeout: Io.Timeout, diag: ?*Diagnostics) Error!usize {
        var n: usize = 0;
        _ = try op.call(io, timeout, diag, c.irohz_recv_read, .{ r.rt.handle, r.handle, buf.ptr, buf.len, &n });
        return n;
    }

    /// Fails with `error.Read` if the stream is longer than `limit`. A timeout
    /// or cancel loses whatever was read so far.
    pub fn readToEnd(r: RecvStream, io: Io, limit: usize, timeout: Io.Timeout, diag: ?*Diagnostics) Error!Buffer {
        return .fromOp(try op.call(io, timeout, diag, c.irohz_recv_read_to_end, .{ r.rt.handle, r.handle, limit }));
    }

    pub fn id(r: RecvStream) u64 {
        return c.irohz_recv_id(r.handle);
    }
};

pub const BiStream = struct {
    send: SendStream,
    recv: RecvStream,

    pub fn split(rt: Runtime, bi: ?*anyopaque) BiStream {
        var send: ?*c.irohz_send = null;
        var recv: ?*c.irohz_recv = null;
        c.irohz_bi_split(@ptrCast(bi), &send, &recv);
        return .{ .send = .{ .rt = rt, .handle = send.? }, .recv = .{ .rt = rt, .handle = recv.? } };
    }

    pub fn deinit(bi: BiStream) void {
        bi.send.deinit();
        bi.recv.deinit();
    }
};
