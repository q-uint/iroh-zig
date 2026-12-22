// Every export's contract is in irohz.h.
#![allow(clippy::missing_safety_doc)]

use std::ffi::{c_char, CString};

mod connection;
mod endpoint;
mod key;
mod op;
mod stream;
mod wake;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Status {
    Ok = 0,
    Pending,
    Closed,
    InvalidArgument,
    Io,
    Bind,
    Connect,
    Accept,
    Connection,
    Read,
    Write,
    Canceled,
}

pub struct Error {
    status: Status,
    message: CString,
}

impl Error {
    fn new(status: Status, err: &(dyn std::error::Error + 'static)) -> Self {
        let mut msg = err.to_string();
        let mut source = err.source();
        while let Some(s) = source {
            msg.push_str(": ");
            msg.push_str(&s.to_string());
            source = s.source();
        }
        Self::msg(status, msg)
    }

    fn msg(status: Status, msg: impl Into<Vec<u8>>) -> Self {
        Error {
            status,
            message: cstring(msg),
        }
    }
}

/// Drops interior NUL bytes instead of failing.
fn cstring(s: impl Into<Vec<u8>>) -> CString {
    let mut bytes = s.into();
    bytes.retain(|&b| b != 0);
    CString::new(bytes).unwrap()
}

fn parse_utf8<T: std::str::FromStr>(bytes: &[u8]) -> Option<T> {
    std::str::from_utf8(bytes).ok()?.parse().ok()
}

unsafe fn fail(err: *mut *mut Error, e: Error) -> Status {
    let status = e.status;
    if !err.is_null() {
        *err = Box::into_raw(Box::new(e));
    }
    status
}

/// Logs to stderr, filtered by `IROH_LOG` (e.g. `IROH_LOG=iroh=debug`).
/// Only the first call has an effect.
#[no_mangle]
pub extern "C" fn irohz_enable_tracing() {
    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_env("IROH_LOG"))
        .with_writer(std::io::stderr)
        .try_init();
}

#[no_mangle]
pub unsafe extern "C" fn irohz_error_message(err: *const Error) -> *const c_char {
    (*err).message.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn irohz_error_free(err: *mut Error) {
    drop(Box::from_raw(err));
}

#[repr(C)]
pub struct Bytes {
    pub(crate) ptr: *const u8,
    pub(crate) len: usize,
}

impl Bytes {
    unsafe fn slice(&self) -> &[u8] {
        if self.len == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(self.ptr, self.len)
        }
    }

    unsafe fn list<'a>(ptr: *const Bytes, len: usize) -> &'a [Bytes] {
        if len == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(ptr, len)
        }
    }

    unsafe fn parse<T: std::str::FromStr>(&self, what: &str) -> Result<T, Error> {
        parse_utf8(self.slice()).ok_or_else(|| {
                let input = String::from_utf8_lossy(self.slice());
                Error::msg(Status::InvalidArgument, format!("invalid {what}: {input}"))
            })
    }
}

/// Caller memory lent to an op, valid until the op's fd has become readable.
#[derive(Clone, Copy)]
struct Lent<T> {
    ptr: *mut T,
    len: usize,
}

unsafe impl<T> Send for Lent<T> {}

impl<T> Lent<T> {
    fn new(ptr: *mut T, len: usize) -> Self {
        Lent { ptr, len }
    }

    unsafe fn slice(&self) -> &[T] {
        std::slice::from_raw_parts(self.ptr, self.len)
    }

    #[allow(clippy::mut_from_ref)]
    unsafe fn slice_mut(&self) -> &mut [T] {
        std::slice::from_raw_parts_mut(self.ptr, self.len)
    }
}

pub struct Strings(Vec<CString>);

impl Strings {
    fn new(items: impl IntoIterator<Item = String>) -> *mut Strings {
        let items = items.into_iter().map(cstring).collect();
        Box::into_raw(Box::new(Strings(items)))
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_strings_len(s: *const Strings) -> usize {
    (*s).0.len()
}

#[no_mangle]
pub unsafe extern "C" fn irohz_strings_get(s: *const Strings, i: usize) -> *const c_char {
    (&(*s).0)[i].as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn irohz_strings_free(s: *mut Strings) {
    drop(Box::from_raw(s));
}
