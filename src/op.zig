const std = @import("std");
const Io = std.Io;
const c = @import("c");
const root = @import("root.zig");
const Error = root.Error;
const Diagnostics = root.Diagnostics;

pub fn check(status: c.irohz_status, err: ?*c.irohz_error, diag: ?*Diagnostics) Error!void {
    if (diag) |d| d.len = 0;
    if (err) |e| {
        defer c.irohz_error_free(e);
        if (diag) |d| {
            const msg = std.mem.span(c.irohz_error_message(e));
            d.len = @min(msg.len, d.buf.len);
            @memcpy(d.buf[0..d.len], msg[0..d.len]);
        }
    }
    return switch (status) {
        c.IROHZ_OK => {},
        c.IROHZ_CLOSED => error.Closed,
        c.IROHZ_INVALID_ARGUMENT => error.InvalidArgument,
        c.IROHZ_IO => error.Io,
        c.IROHZ_BIND => error.Bind,
        c.IROHZ_CONNECT => error.Connect,
        c.IROHZ_ACCEPT => error.Accept,
        c.IROHZ_CONNECTION => error.Connection,
        c.IROHZ_READ => error.Read,
        c.IROHZ_WRITE => error.Write,
        c.IROHZ_CANCELED => error.Canceled,
        else => unreachable,
    };
}

fn readResult(result: Io.Operation.Result) Error!void {
    _ = result.file_read_streaming catch return error.Io;
}

fn readFd(io: Io, op: ?*c.irohz_op, timeout: Io.Timeout) Error!void {
    var buf: [8]u8 = undefined;
    const data: [1][]u8 = .{&buf};
    const read: Io.Operation = .{ .file_read_streaming = .{
        .file = .{ .handle = c.irohz_op_fd(op), .flags = .{ .nonblocking = false } },
        .data = &data,
    } };
    if (timeout == .none) return readResult(try io.operate(read));
    var storage: [1]Io.Operation.Storage = undefined;
    var batch: Io.Batch = .init(&storage);
    batch.addAt(0, read);
    const awaited = batch.awaitConcurrent(io, timeout);
    if (awaited) |_| {} else |_| batch.cancel(io);
    // A read that completes while being canceled has taken the wakeup.
    if (batch.next()) |done| return readResult(done.result);
    awaited catch |e| switch (e) {
        error.ConcurrencyUnavailable => return readResult(try io.operate(read)),
        else => return e,
    };
    unreachable;
}

/// Checks the submit, then waits for the op and frees it. Never returns
/// before the op has ended, so memory lent to it is free again.
fn wait(
    io: Io,
    submitted: c.irohz_status,
    op: ?*c.irohz_op,
    err: ?*c.irohz_error,
    timeout: Io.Timeout,
    diag: ?*Diagnostics,
) Error!?*anyopaque {
    try check(submitted, err, diag);
    defer c.irohz_op_free(op);
    var out: ?*anyopaque = null;
    var result_err: ?*c.irohz_error = null;
    readFd(io, op, timeout) catch |e| {
        // The op may have completed just before. Stop it and wait for it to
        // end, so a result that arrived is returned instead of dropped.
        c.irohz_op_cancel(op);
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        readFd(io, op, .none) catch {
            while (!c.irohz_op_done(op)) io.sleep(.fromMilliseconds(1), .awake) catch {};
        };
        const status = c.irohz_op_result(op, &out, &result_err);
        if (status == c.IROHZ_CANCELED) {
            if (result_err) |re| c.irohz_error_free(re);
            return e;
        }
        if (e == error.Canceled) io.recancel();
        try check(status, result_err, diag);
        return out;
    };
    try check(c.irohz_op_result(op, &out, &result_err), result_err, diag);
    return out;
}

/// Calls `f`, an FFI function that submits an op, with `args` followed by the
/// op and error out pointers, then waits for the op.
pub fn call(io: Io, timeout: Io.Timeout, diag: ?*Diagnostics, f: anytype, args: anytype) Error!?*anyopaque {
    var o: ?*c.irohz_op = null;
    var err: ?*c.irohz_error = null;
    const status = @call(.auto, f, args ++ .{ &o, &err });
    return wait(io, status, o, err, timeout, diag);
}

pub fn bytes(s: []const u8) c.irohz_bytes {
    return .{ .ptr = s.ptr, .len = s.len };
}

pub const Runtime = struct {
    handle: *c.irohz_runtime,

    pub fn init(diag: ?*Diagnostics) Error!Runtime {
        var rt: ?*c.irohz_runtime = null;
        var err: ?*c.irohz_error = null;
        try check(c.irohz_runtime_new(&rt, &err), err, diag);
        return .{ .handle = rt.? };
    }

    /// Call last, after all endpoints, connections and streams are freed.
    pub fn deinit(rt: Runtime) void {
        c.irohz_runtime_free(rt.handle);
    }
};
