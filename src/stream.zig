const c = @import("c");
const util = @import("util.zig");
const endpoint = @import("endpoint.zig");
const Error = endpoint.Error;
const check = endpoint.check;

/// The sending half of a QUIC stream. End it with `finish` or `deinit`.
pub const SendStream = struct {
    handle: *c.SendStream_t,

    pub fn alloc() SendStream {
        return .{ .handle = c.send_stream_default().? };
    }

    /// Frees the stream. Like `finish`, this ends the stream gracefully, but
    /// errors are not reported. Free streams before the endpoint.
    pub fn deinit(s: SendStream) void {
        c.send_stream_free(s.handle);
    }

    pub fn id(s: SendStream) u64 {
        const h: ?*c.SendStream_t = s.handle;
        return c.send_stream_id(&h);
    }

    /// Writes all of `data`. Blocks the current thread.
    pub fn write(s: SendStream, data: []const u8) Error!void {
        var h: ?*c.SendStream_t = s.handle;
        try check(c.send_stream_write(&h, util.sliceRef(data)));
    }

    pub fn writeTimeout(s: SendStream, data: []const u8, timeout_ms: u64) Error!void {
        var h: ?*c.SendStream_t = s.handle;
        try check(c.send_stream_write_timeout(&h, util.sliceRef(data), timeout_ms));
    }

    /// Signals the end of the stream to the peer and frees the stream.
    pub fn finish(s: SendStream) Error!void {
        try check(c.send_stream_finish(s.handle));
    }
};

/// The receiving half of a QUIC stream. Release it with `deinit`.
pub const RecvStream = struct {
    handle: *c.RecvStream_t,

    pub fn alloc() RecvStream {
        return .{ .handle = c.recv_stream_default().? };
    }

    /// Frees the stream. If it was not read to the end, the peer is told to
    /// stop sending (code 0). Free streams before the endpoint.
    pub fn deinit(s: RecvStream) void {
        c.recv_stream_free(s.handle);
    }

    pub fn id(s: RecvStream) u64 {
        const h: ?*c.RecvStream_t = s.handle;
        return c.recv_stream_id(&h);
    }

    /// Reads into `buf` and returns the number of bytes read. 0 means the
    /// stream has ended or `buf` is empty. Blocks the current thread.
    pub fn read(s: RecvStream, buf: []u8) Error!usize {
        var h: ?*c.RecvStream_t = s.handle;
        const n = c.recv_stream_read(&h, util.sliceMut(buf));
        if (n < 0) return error.ReadFailed;
        return @intCast(n);
    }

    pub fn readTimeout(s: RecvStream, buf: []u8, timeout_ms: u64) Error!usize {
        var h: ?*c.RecvStream_t = s.handle;
        const n = c.recv_stream_read_timeout(&h, util.sliceMut(buf), timeout_ms);
        return switch (n) {
            -2 => error.Timeout,
            -1 => error.ReadFailed,
            else => @intCast(n),
        };
    }

    /// Reads until the peer finishes the stream, up to `size_limit` bytes.
    pub fn readToEnd(s: RecvStream, size_limit: usize, timeout_ms: u64) Error!util.RustBuffer {
        var h: ?*c.RecvStream_t = s.handle;
        var buf: util.RustBuffer = .empty();
        errdefer buf.deinit();
        try check(c.recv_stream_read_to_end_timeout(&h, &buf.raw, size_limit, timeout_ms));
        return buf;
    }
};

/// Both halves of a bidirectional stream.
pub const BiStream = struct {
    send: SendStream,
    recv: RecvStream,
};
