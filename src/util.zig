const std = @import("std");
const c = @import("c");

/// A NUL-terminated string allocated by Rust. Release it with `deinit`.
pub const RustString = struct {
    ptr: [*:0]u8,

    pub fn fromC(p: [*c]u8) RustString {
        return .{ .ptr = @ptrCast(p orelse @panic("iroh-c-ffi returned a null string")) };
    }

    pub fn slice(s: RustString) [:0]const u8 {
        return std.mem.span(s.ptr);
    }

    pub fn deinit(s: RustString) void {
        c.rust_free_string(s.ptr);
    }
};

/// A byte buffer allocated by Rust. Release it with `deinit`.
pub const RustBuffer = struct {
    raw: c.Vec_uint8_t,

    pub fn empty() RustBuffer {
        return .{ .raw = c.rust_buffer_alloc(0) };
    }

    pub fn bytes(b: RustBuffer) []const u8 {
        if (b.raw.len == 0) return &.{};
        return b.raw.ptr[0..b.raw.len];
    }

    pub fn deinit(b: RustBuffer) void {
        c.rust_buffer_free(b.raw);
    }
};

pub fn sliceRef(data: []const u8) c.slice_ref_uint8_t {
    return .{ .ptr = data.ptr, .len = data.len };
}

pub fn sliceMut(data: []u8) c.slice_mut_uint8_t {
    return .{ .ptr = data.ptr, .len = data.len };
}

/// Enables iroh's tracing output. The level is read from `IROH_C_LOG`.
pub fn enableTracing() void {
    c.iroh_enable_tracing();
}
