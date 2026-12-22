use std::ffi::{c_char, CString};

use iroh::endpoint::{ConnectionError, VarInt};

use crate::op::{submit, Op, Runtime};
use crate::stream::{Bi, Buffer, RecvStream, SendStream};
use crate::{fail, Bytes, Error, Status};

pub struct Connection {
    conn: iroh::endpoint::Connection,
}

impl Connection {
    pub(crate) fn new(conn: iroh::endpoint::Connection) -> Self {
        Connection { conn }
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_free(conn: *mut Connection) {
    drop(Box::from_raw(conn));
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_remote_id(conn: *const Connection, out: *mut u8) {
    *out.cast::<[u8; 32]>() = *(*conn).conn.remote_id().as_bytes();
}

/// The ALPN the peers agreed on.
#[no_mangle]
pub unsafe extern "C" fn irohz_connection_alpn(conn: *const Connection, len: *mut usize) -> *const u8 {
    let alpn = (*conn).conn.alpn();
    *len = alpn.len();
    alpn.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_close(
    conn: *const Connection,
    code: u64,
    reason: Bytes,
    err: *mut *mut Error,
) -> Status {
    match VarInt::from_u64(code) {
        Ok(code) => {
            (*conn).conn.close(code, reason.slice());
            Status::Ok
        }
        Err(e) => fail(err, Error::new(Status::InvalidArgument, &e)),
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_closed(
    rt: *const Runtime,
    conn: *const Connection,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let conn = (*conn).conn.clone();
    submit(
        rt,
        async move {
            let err = conn.closed().await;
            let message = crate::cstring(err.to_string());
            Ok(Close { err, message })
        },
        out,
        err,
    )
}

pub struct Close {
    err: ConnectionError,
    message: CString,
}

#[no_mangle]
pub unsafe extern "C" fn irohz_close_message(close: *const Close) -> *const c_char {
    (*close).message.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn irohz_close_application(
    close: *const Close,
    code: *mut u64,
    reason: *mut Bytes,
) -> bool {
    let ConnectionError::ApplicationClosed(app) = &(*close).err else {
        return false;
    };
    *code = app.error_code.into_inner();
    *reason = Bytes {
        ptr: app.reason.as_ptr(),
        len: app.reason.len(),
    };
    true
}

#[no_mangle]
pub unsafe extern "C" fn irohz_close_free(close: *mut Close) {
    drop(Box::from_raw(close));
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_rtt_ns(conn: *const Connection) -> u64 {
    (*conn)
        .conn
        .paths()
        .into_iter()
        .find(|p| p.is_selected())
        .map(|p| p.rtt().as_nanos() as u64)
        .unwrap_or(0)
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_packet_loss(conn: *const Connection) -> f64 {
    let paths = (*conn).conn.paths();
    let Some(path) = paths.into_iter().find(|p| p.is_selected()) else {
        return 0.0;
    };
    let stats = path.stats();
    if stats.sent_packets == 0 {
        0.0
    } else {
        stats.lost_packets as f64 / stats.sent_packets as f64
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_max_datagram_size(conn: *const Connection) -> usize {
    (*conn).conn.max_datagram_size().unwrap_or(0)
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_send_datagram(
    conn: *const Connection,
    data: Bytes,
    err: *mut *mut Error,
) -> Status {
    match (*conn).conn.send_datagram(data.slice().to_vec().into()) {
        Ok(()) => Status::Ok,
        Err(e) => fail(err, Error::new(Status::Write, &e)),
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_read_datagram(
    rt: *const Runtime,
    conn: *const Connection,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let conn = (*conn).conn.clone();
    submit(
        rt,
        async move {
            let data = conn
                .read_datagram()
                .await
                .map_err(|e| Error::new(Status::Connection, &e))?;
            Ok(Buffer::new(data))
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_open_uni(
    rt: *const Runtime,
    conn: *const Connection,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let conn = (*conn).conn.clone();
    submit(
        rt,
        async move {
            let stream = conn
                .open_uni()
                .await
                .map_err(|e| Error::new(Status::Connection, &e))?;
            Ok(SendStream::new(stream))
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_accept_uni(
    rt: *const Runtime,
    conn: *const Connection,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let conn = (*conn).conn.clone();
    submit(
        rt,
        async move {
            let stream = conn
                .accept_uni()
                .await
                .map_err(|e| Error::new(Status::Connection, &e))?;
            Ok(RecvStream::new(stream))
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_open_bi(
    rt: *const Runtime,
    conn: *const Connection,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let conn = (*conn).conn.clone();
    submit(
        rt,
        async move {
            let streams = conn
                .open_bi()
                .await
                .map_err(|e| Error::new(Status::Connection, &e))?;
            Ok(Bi::new(streams))
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_connection_accept_bi(
    rt: *const Runtime,
    conn: *const Connection,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let conn = (*conn).conn.clone();
    submit(
        rt,
        async move {
            let streams = conn
                .accept_bi()
                .await
                .map_err(|e| Error::new(Status::Connection, &e))?;
            Ok(Bi::new(streams))
        },
        out,
        err,
    )
}
