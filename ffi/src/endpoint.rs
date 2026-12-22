use std::ffi::{c_char, CStr};
use std::net::SocketAddr;

use iroh::address_lookup::{DnsAddressLookup, PkarrPublisher, PkarrResolver};
use iroh::endpoint::presets;
use iroh::{EndpointAddr, EndpointId, RelayMap, RelayMode, RelayUrl, SecretKey, TransportAddr};
use iroh_mdns_address_lookup::MdnsAddressLookup;

use crate::connection::Connection;
use crate::op::{submit, Op, Runtime};
use crate::{fail, Bytes, Error, Status, Strings};

#[repr(C)]
pub struct BindOptions {
    alpns: *const Bytes,
    alpns_len: usize,
    bind_v4: *const c_char,
    bind_v6: *const c_char,
    secret_key: *const u8,
    relay_mode: i32,
    relay_urls: *const Bytes,
    relay_urls_len: usize,
    n0_dns: bool,
    mdns: bool,
}

unsafe fn relay_mode(opts: &BindOptions) -> Result<RelayMode, Error> {
    Ok(match opts.relay_mode {
        0 => RelayMode::Disabled,
        1 => RelayMode::Default,
        2 => RelayMode::Staging,
        3 => {
            let mut urls = Vec::new();
            for url in Bytes::list(opts.relay_urls, opts.relay_urls_len) {
                urls.push(url.parse::<RelayUrl>("relay url")?);
            }
            RelayMode::Custom(RelayMap::from_iter(urls))
        }
        _ => return Err(Error::msg(Status::InvalidArgument, "invalid relay mode")),
    })
}

#[repr(C)]
pub struct Addr {
    id: *const u8,
    ip_addrs: *const Bytes,
    ip_addrs_len: usize,
    relay_urls: *const Bytes,
    relay_urls_len: usize,
}

unsafe fn parse_bind_addr(s: *const c_char, v4: bool) -> Result<Option<SocketAddr>, Error> {
    if s.is_null() {
        return Ok(None);
    }
    CStr::from_ptr(s)
        .to_str()
        .ok()
        .and_then(|s| s.parse::<SocketAddr>().ok())
        .filter(|a| a.is_ipv4() == v4)
        .map(Some)
        .ok_or_else(|| {
            let family = if v4 { "IPv4" } else { "IPv6" };
            Error::msg(Status::InvalidArgument, format!("invalid {family} socket address"))
        })
}

pub struct Endpoint {
    ep: iroh::Endpoint,
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_bind(
    rt: *const Runtime,
    opts: *const BindOptions,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let opts = &*opts;
    let alpns: Vec<Vec<u8>> = Bytes::list(opts.alpns, opts.alpns_len)
        .iter()
        .map(|b| b.slice().to_vec())
        .collect();
    let bind_addrs = match (parse_bind_addr(opts.bind_v4, true), parse_bind_addr(opts.bind_v6, false)) {
        (Ok(v4), Ok(v6)) => [v4, v6],
        (Err(e), _) | (_, Err(e)) => return fail(err, e),
    };
    let secret_key = if opts.secret_key.is_null() {
        None
    } else {
        Some(SecretKey::from_bytes(&*opts.secret_key.cast::<[u8; 32]>()))
    };
    let relay = match relay_mode(opts) {
        Ok(r) => r,
        Err(e) => return fail(err, e),
    };
    let (n0_dns, mdns) = (opts.n0_dns, opts.mdns);
    submit(
        rt,
        async move {
            // presets::N0 is Minimal plus these lookups plus the default relay.
            let mut builder = iroh::Endpoint::builder(presets::Minimal).relay_mode(relay);
            if n0_dns {
                builder = builder
                    .address_lookup(PkarrPublisher::n0_dns())
                    .address_lookup(PkarrResolver::n0_dns())
                    .address_lookup(DnsAddressLookup::n0_dns());
            }
            if mdns {
                builder = builder.address_lookup(MdnsAddressLookup::builder());
            }
            builder = builder.alpns(alpns);
            if let Some(key) = secret_key {
                builder = builder.secret_key(key);
            }
            for addr in bind_addrs.into_iter().flatten() {
                builder = builder
                    .bind_addr(addr)
                    .map_err(|e| Error::new(Status::InvalidArgument, &e))?;
            }
            let ep = builder.bind().await.map_err(|e| Error::new(Status::Bind, &e))?;
            Ok(Endpoint { ep })
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_free(ep: *mut Endpoint) {
    drop(Box::from_raw(ep));
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_id(ep: *const Endpoint, out: *mut u8) {
    *out.cast::<[u8; 32]>() = *(*ep).ep.id().as_bytes();
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_bound_addrs(ep: *const Endpoint) -> *mut Strings {
    Strings::new((*ep).ep.bound_sockets().iter().map(|a| a.to_string()))
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_addr(
    ep: *const Endpoint,
    ip_addrs: *mut *mut Strings,
    relay_urls: *mut *mut Strings,
) {
    let addr = (*ep).ep.addr();
    *ip_addrs = Strings::new(addr.ip_addrs().map(|a| a.to_string()));
    *relay_urls = Strings::new(addr.relay_urls().map(|u| u.to_string()));
}

unsafe fn endpoint_addr(addr: &Addr) -> Result<EndpointAddr, Error> {
    let id = EndpointId::from_bytes(&*addr.id.cast::<[u8; 32]>())
        .map_err(|e| Error::new(Status::InvalidArgument, &e))?;
    let mut addrs = Vec::new();
    for ip in Bytes::list(addr.ip_addrs, addr.ip_addrs_len) {
        addrs.push(TransportAddr::Ip(ip.parse::<SocketAddr>("socket address")?));
    }
    for url in Bytes::list(addr.relay_urls, addr.relay_urls_len) {
        addrs.push(TransportAddr::Relay(url.parse::<RelayUrl>("relay url")?));
    }
    Ok(EndpointAddr::from_parts(id, addrs))
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_connect(
    rt: *const Runtime,
    ep: *const Endpoint,
    addr: *const Addr,
    alpn: Bytes,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let target = match endpoint_addr(&*addr) {
        Ok(t) => t,
        Err(e) => return fail(err, e),
    };
    let alpn = alpn.slice().to_vec();
    let iep = (*ep).ep.clone();
    submit(
        rt,
        async move {
            let conn = iep
                .connect(target, &alpn)
                .await
                .map_err(|e| Error::new(Status::Connect, &e))?;
            Ok(Connection::new(conn))
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_accept(
    rt: *const Runtime,
    ep: *const Endpoint,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let iep = (*ep).ep.clone();
    submit(
        rt,
        async move {
            let incoming = iep
                .accept()
                .await
                .ok_or_else(|| Error::msg(Status::Closed, "endpoint closed"))?;
            let conn = incoming.await.map_err(|e| Error::new(Status::Accept, &e))?;
            Ok(Connection::new(conn))
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_online(
    rt: *const Runtime,
    ep: *const Endpoint,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let iep = (*ep).ep.clone();
    submit(
        rt,
        async move {
            iep.online().await;
            Ok(())
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_network_change(
    rt: *const Runtime,
    ep: *const Endpoint,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let iep = (*ep).ep.clone();
    submit(
        rt,
        async move {
            iep.network_change().await;
            Ok(())
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_endpoint_close(
    rt: *const Runtime,
    ep: *const Endpoint,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let iep = (*ep).ep.clone();
    submit(
        rt,
        async move {
            iep.close().await;
            Ok(())
        },
        out,
        err,
    )
}
