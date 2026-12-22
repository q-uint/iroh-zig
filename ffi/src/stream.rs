use std::sync::Arc;

use tokio::sync::Mutex;

use crate::op::{submit, Op, Runtime};
use crate::{fail, Bytes, Error, Lent, Status};

pub struct SendStream {
    id: u64,
    stream: Arc<Mutex<iroh::endpoint::SendStream>>,
}

impl SendStream {
    pub(crate) fn new(stream: iroh::endpoint::SendStream) -> Self {
        SendStream {
            id: stream.id().into(),
            stream: Arc::new(Mutex::new(stream)),
        }
    }
}

pub struct RecvStream {
    id: u64,
    stream: Arc<Mutex<iroh::endpoint::RecvStream>>,
}

impl RecvStream {
    pub(crate) fn new(stream: iroh::endpoint::RecvStream) -> Self {
        RecvStream {
            id: stream.id().into(),
            stream: Arc::new(Mutex::new(stream)),
        }
    }
}

pub struct Bi {
    send: SendStream,
    recv: RecvStream,
}

impl Bi {
    pub(crate) fn new((send, recv): (iroh::endpoint::SendStream, iroh::endpoint::RecvStream)) -> Self {
        Bi {
            send: SendStream::new(send),
            recv: RecvStream::new(recv),
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_bi_split(
    bi: *mut Bi,
    send: *mut *mut SendStream,
    recv: *mut *mut RecvStream,
) {
    let bi = Box::from_raw(bi);
    *send = Box::into_raw(Box::new(bi.send));
    *recv = Box::into_raw(Box::new(bi.recv));
}

#[no_mangle]
pub unsafe extern "C" fn irohz_send_write(
    rt: *const Runtime,
    send: *const SendStream,
    data: Bytes,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let stream = (*send).stream.clone();
    let data = Lent::new(data.ptr.cast_mut(), data.len);
    submit(
        rt,
        async move {
            stream
                .lock()
                .await
                .write_all(data.slice())
                .await
                .map_err(|e| Error::new(Status::Write, &e))
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_send_finish(send: *const SendStream, err: *mut *mut Error) -> Status {
    let Ok(mut stream) = (*send).stream.try_lock() else {
        return fail(err, Error::msg(Status::InvalidArgument, "a write is pending"));
    };
    match stream.finish() {
        Ok(()) => Status::Ok,
        Err(e) => fail(err, Error::new(Status::Write, &e)),
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_send_id(send: *const SendStream) -> u64 {
    (*send).id
}

#[no_mangle]
pub unsafe extern "C" fn irohz_send_free(send: *mut SendStream) {
    drop(Box::from_raw(send));
}

pub struct Buffer(Box<dyn AsRef<[u8]> + Send>);

impl Buffer {
    pub(crate) fn new(data: impl AsRef<[u8]> + Send + 'static) -> Self {
        Buffer(Box::new(data))
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_recv_read(
    rt: *const Runtime,
    recv: *const RecvStream,
    buf: *mut u8,
    len: usize,
    read: *mut usize,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    if len == 0 {
        return fail(err, Error::msg(Status::InvalidArgument, "buffer must not be empty"));
    }
    let stream = (*recv).stream.clone();
    let buf = Lent::new(buf, len);
    let read = Lent::new(read, 1);
    submit(
        rt,
        async move {
            let n = stream
                .lock()
                .await
                .read(buf.slice_mut())
                .await
                .map_err(|e| Error::new(Status::Read, &e))?;
            read.slice_mut()[0] = n.unwrap_or(0);
            Ok(())
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_recv_read_to_end(
    rt: *const Runtime,
    recv: *const RecvStream,
    limit: usize,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status {
    let stream = (*recv).stream.clone();
    submit(
        rt,
        async move {
            let data = stream
                .lock()
                .await
                .read_to_end(limit)
                .await
                .map_err(|e| Error::new(Status::Read, &e))?;
            Ok(Buffer::new(data))
        },
        out,
        err,
    )
}

#[no_mangle]
pub unsafe extern "C" fn irohz_recv_id(recv: *const RecvStream) -> u64 {
    (*recv).id
}

#[no_mangle]
pub unsafe extern "C" fn irohz_recv_free(recv: *mut RecvStream) {
    drop(Box::from_raw(recv));
}

#[no_mangle]
pub unsafe extern "C" fn irohz_buffer_data(buf: *const Buffer, len: *mut usize) -> *const u8 {
    let data = (*(*buf).0).as_ref();
    *len = data.len();
    data.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn irohz_buffer_free(buf: *mut Buffer) {
    drop(Box::from_raw(buf));
}
