const c = @import("c");
const util = @import("util.zig");
const SecretKey = @import("key.zig").SecretKey;
const addr_mod = @import("addr.zig");
const AddrError = addr_mod.AddrError;
const EndpointAddr = addr_mod.EndpointAddr;
const stream = @import("stream.zig");
const SendStream = stream.SendStream;
const RecvStream = stream.RecvStream;
const BiStream = stream.BiStream;

pub const Error = error{
    BindFailed,
    AcceptFailed,
    AcceptUniFailed,
    AcceptBiFailed,
    OpenUniFailed,
    OpenBiFailed,
    ConnectFailed,
    AddrFailed,
    SendFailed,
    ReadFailed,
    Timeout,
    CloseFailed,
    /// An incoming connection failed before the handshake. Usually safe to log and ignore.
    IncomingFailed,
    ConnectionTypeFailed,
};

pub fn check(r: c.EndpointResult_t) Error!void {
    return switch (r) {
        c.ENDPOINT_RESULT_OK => {},
        c.ENDPOINT_RESULT_BIND_ERROR => error.BindFailed,
        c.ENDPOINT_RESULT_ACCEPT_FAILED => error.AcceptFailed,
        c.ENDPOINT_RESULT_ACCEPT_UNI_FAILED => error.AcceptUniFailed,
        c.ENDPOINT_RESULT_ACCEPT_BI_FAILED => error.AcceptBiFailed,
        c.ENDPOINT_RESULT_CONNECT_UNI_ERROR => error.OpenUniFailed,
        c.ENDPOINT_RESULT_CONNECT_BI_ERROR => error.OpenBiFailed,
        c.ENDPOINT_RESULT_CONNECT_ERROR => error.ConnectFailed,
        c.ENDPOINT_RESULT_ADDR_ERROR => error.AddrFailed,
        c.ENDPOINT_RESULT_SEND_ERROR => error.SendFailed,
        c.ENDPOINT_RESULT_READ_ERROR => error.ReadFailed,
        c.ENDPOINT_RESULT_TIMEOUT => error.Timeout,
        c.ENDPOINT_RESULT_CLOSE_ERROR => error.CloseFailed,
        c.ENDPOINT_RESULT_INCOMING_ERROR => error.IncomingFailed,
        c.ENDPOINT_RESULT_CONNECTION_TYPE_ERROR => error.ConnectionTypeFailed,
        else => unreachable,
    };
}

pub const RelayMode = enum(u8) {
    disabled = c.RELAY_MODE_DISABLED,
    default = c.RELAY_MODE_DEFAULT,
};

pub const Discovery = enum(u8) {
    none = c.DISCOVERY_CONFIG_NONE,
    dns = c.DISCOVERY_CONFIG_D_N_S,
    mdns = c.DISCOVERY_CONFIG_MDNS,
    all = c.DISCOVERY_CONFIG_ALL,
};

/// A bound iroh endpoint. Release it with `deinit`.
pub const Endpoint = struct {
    handle: *c.Endpoint_t,

    pub const Options = struct {
        relay_mode: RelayMode = .default,
        discovery: Discovery = .none,
        alpns: []const []const u8 = &.{},
        /// Taken over by `bind`, also when it fails. A new key is generated when null.
        secret_key: ?SecretKey = null,
        /// `ip:port`, e.g. `0.0.0.0:0`. Port 0 picks a free port. Binding
        /// fails if the port is taken.
        bind_v4: ?[:0]const u8 = null,
        /// `[ip]:port`, e.g. `[::]:0`.
        bind_v6: ?[:0]const u8 = null,
    };

    /// Binds a new endpoint. Blocks the current thread.
    pub fn bind(opts: Options) (Error || AddrError)!Endpoint {
        var cfg = c.endpoint_config_default();
        defer c.endpoint_config_free(cfg);
        cfg.relay_mode = @intFromEnum(opts.relay_mode);
        cfg.discovery_cfg = @intFromEnum(opts.discovery);
        if (opts.secret_key) |sk| c.endpoint_config_add_secret_key(&cfg, sk.handle);
        for (opts.alpns) |alpn| c.endpoint_config_add_alpn(&cfg, util.sliceRef(alpn));

        // endpoint_bind takes over both addresses.
        const v4 = if (opts.bind_v4) |s| try parseV4(s) else null;
        const v6 = if (opts.bind_v6) |s| parseV6(s) catch |err| {
            if (v4) |p| c.socket_addr_v4_free(p);
            return err;
        } else null;

        const h: ?*c.Endpoint_t = c.endpoint_default();
        errdefer c.endpoint_free(h);
        try check(c.endpoint_bind(&cfg, v4, v6, &h));
        return .{ .handle = h.? };
    }

    fn parseV4(s: [:0]const u8) AddrError!*c.SocketAddrV4_t {
        var p: ?*c.SocketAddrV4_t = c.socket_addr_v4_default();
        errdefer c.socket_addr_v4_free(p);
        try addr_mod.check(c.socket_addr_v4_from_string(s.ptr, &p));
        return p.?;
    }

    fn parseV6(s: [:0]const u8) AddrError!*c.SocketAddrV6_t {
        var p: ?*c.SocketAddrV6_t = c.socket_addr_v6_default();
        errdefer c.socket_addr_v6_free(p);
        try addr_mod.check(c.socket_addr_v6_from_string(s.ptr, &p));
        return p.?;
    }

    /// Closes all connections gracefully, then frees the endpoint. Can block
    /// for a few seconds if peers are unreachable. Free all streams first.
    pub fn deinit(ep: Endpoint) void {
        c.endpoint_close(ep.handle);
    }

    /// This endpoint's id and the addresses it can currently be reached at.
    pub fn addr(ep: Endpoint) Error!EndpointAddr {
        const h: ?*c.Endpoint_t = ep.handle;
        var raw = c.endpoint_addr_default();
        errdefer c.endpoint_addr_free(raw);
        try check(c.endpoint_addr(&h, &raw));
        return .{ .raw = raw };
    }

    /// Waits until a relay server has accepted the endpoint. Always times out
    /// with `relay_mode = .disabled`.
    pub fn online(ep: Endpoint, timeout_ms: u64) Error!void {
        const h: ?*c.Endpoint_t = ep.handle;
        try check(c.endpoint_online(&h, timeout_ms));
    }

    /// Tells the endpoint the network may have changed. Mostly needed on Android.
    pub fn networkChange(ep: Endpoint) void {
        const h: ?*c.Endpoint_t = ep.handle;
        c.endpoint_network_change(&h);
    }

    /// Connects to `remote` using `alpn`. Blocks the current thread.
    pub fn connect(ep: Endpoint, alpn: []const u8, remote: *const EndpointAddr) Error!Connection {
        const h: ?*c.Endpoint_t = ep.handle;
        const conn: Connection = .alloc();
        errdefer conn.deinit();
        const ch: ?*c.Connection_t = conn.handle;
        // endpoint_connect takes over the addr, so hand it a copy.
        try check(c.endpoint_connect(&h, util.sliceRef(alpn), remote.clone().raw, &ch));
        return conn;
    }

    /// Accepts the next incoming connection, which must use `alpn`. Blocks the current thread.
    pub fn accept(ep: Endpoint, alpn: []const u8) Error!Connection {
        const h: ?*c.Endpoint_t = ep.handle;
        const conn: Connection = .alloc();
        errdefer conn.deinit();
        const ch: ?*c.Connection_t = conn.handle;
        try check(c.endpoint_accept(&h, util.sliceRef(alpn), &ch));
        return conn;
    }

    pub const Accepted = struct {
        conn: Connection,
        /// Free with `deinit`.
        alpn: util.RustBuffer,
    };

    /// Accepts the next incoming connection with any of the configured ALPNs.
    /// Blocks the current thread.
    pub fn acceptAny(ep: Endpoint) Error!Accepted {
        const h: ?*c.Endpoint_t = ep.handle;
        const conn: Connection = .alloc();
        errdefer conn.deinit();
        const ch: ?*c.Connection_t = conn.handle;
        var alpn: util.RustBuffer = .empty();
        errdefer alpn.deinit();
        try check(c.endpoint_accept_any(&h, &alpn.raw, &ch));
        return .{ .conn = conn, .alpn = alpn };
    }
};

/// An established connection. End it with exactly one of `close`, `closed` or `deinit`.
pub const Connection = struct {
    handle: *c.Connection_t,

    fn alloc() Connection {
        return .{ .handle = c.connection_default().? };
    }

    /// Frees the connection without closing it.
    pub fn deinit(conn: Connection) void {
        c.connection_free(conn.handle);
    }

    /// Closes the connection with code 0 and frees it.
    pub fn close(conn: Connection) void {
        c.connection_close(conn.handle);
    }

    /// Waits for the connection to be closed, then frees it, also on error.
    /// Blocks the current thread.
    pub fn closed(conn: Connection) Error!void {
        try check(c.connection_closed(conn.handle));
    }

    pub fn openUni(conn: Connection) Error!SendStream {
        const h: ?*c.Connection_t = conn.handle;
        const send: SendStream = .alloc();
        errdefer send.deinit();
        var sh: ?*c.SendStream_t = send.handle;
        try check(c.connection_open_uni(&h, &sh));
        return send;
    }

    pub fn openBi(conn: Connection) Error!BiStream {
        const h: ?*c.Connection_t = conn.handle;
        const bi: BiStream = .{ .send = .alloc(), .recv = .alloc() };
        errdefer bi.send.deinit();
        errdefer bi.recv.deinit();
        var sh: ?*c.SendStream_t = bi.send.handle;
        var rh: ?*c.RecvStream_t = bi.recv.handle;
        try check(c.connection_open_bi(&h, &sh, &rh));
        return bi;
    }

    pub fn acceptUni(conn: Connection) Error!RecvStream {
        const h: ?*c.Connection_t = conn.handle;
        const recv: RecvStream = .alloc();
        errdefer recv.deinit();
        var rh: ?*c.RecvStream_t = recv.handle;
        try check(c.connection_accept_uni(&h, &rh));
        return recv;
    }

    /// Accepts a stream the peer opened with `openBi`. The peer has to send
    /// data before the stream shows up here.
    pub fn acceptBi(conn: Connection) Error!BiStream {
        const h: ?*c.Connection_t = conn.handle;
        const bi: BiStream = .{ .send = .alloc(), .recv = .alloc() };
        errdefer bi.send.deinit();
        errdefer bi.recv.deinit();
        var sh: ?*c.SendStream_t = bi.send.handle;
        var rh: ?*c.RecvStream_t = bi.recv.handle;
        try check(c.connection_accept_bi(&h, &sh, &rh));
        return bi;
    }

    /// Round trip time of the selected path in milliseconds. 0 if no path is selected.
    pub fn rttMs(conn: Connection) u64 {
        const h: ?*c.Connection_t = conn.handle;
        return c.connection_rtt(&h);
    }

    /// Ratio of lost to sent packets on the selected path.
    pub fn packetLoss(conn: Connection) f64 {
        const h: ?*c.Connection_t = conn.handle;
        return c.connection_packet_loss(&h);
    }

    /// null if datagrams are unsupported by the peer or disabled locally.
    pub fn maxDatagramSize(conn: Connection) ?usize {
        const h: ?*c.Connection_t = conn.handle;
        const n = c.connection_max_datagram_size(&h);
        return if (n == 0) null else n;
    }

    /// Sends an unreliable datagram of at most `maxDatagramSize` bytes.
    pub fn sendDatagram(conn: Connection, data: []const u8) Error!void {
        const h: ?*c.Connection_t = conn.handle;
        try check(c.connection_write_datagram(&h, util.sliceRef(data)));
    }

    /// Blocks the current thread until a datagram arrives.
    pub fn readDatagram(conn: Connection) Error!util.RustBuffer {
        const h: ?*c.Connection_t = conn.handle;
        var buf: util.RustBuffer = .empty();
        errdefer buf.deinit();
        try check(c.connection_read_datagram(&h, &buf.raw));
        return buf;
    }

    pub fn readDatagramTimeout(conn: Connection, timeout_ms: u64) Error!util.RustBuffer {
        const h: ?*c.Connection_t = conn.handle;
        var buf: util.RustBuffer = .empty();
        errdefer buf.deinit();
        try check(c.connection_read_datagram_timeout(&h, &buf.raw, timeout_ms));
        return buf;
    }
};
