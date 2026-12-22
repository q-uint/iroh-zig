use std::ffi::c_void;
use std::future::Future;
use std::sync::{Arc, Mutex};

use crate::{fail, wake, Error, Status};

pub struct Runtime {
    tokio: tokio::runtime::Runtime,
    pool: Arc<wake::Pool>,
}

#[no_mangle]
pub unsafe extern "C" fn irohz_runtime_new(out: *mut *mut Runtime, err: *mut *mut Error) -> Status {
    match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
        Ok(tokio) => {
            *out = Box::into_raw(Box::new(Runtime {
                tokio,
                pool: Default::default(),
            }));
            Status::Ok
        }
        Err(e) => fail(err, Error::new(Status::Io, &e)),
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_runtime_free(rt: *mut Runtime) {
    // A plain drop waits without limit for blocking tasks, e.g. iroh's net report probes.
    Box::from_raw(rt).tokio.shutdown_background();
}

struct Payload {
    ptr: *mut c_void,
    drop: unsafe fn(*mut c_void),
}

unsafe impl Send for Payload {}

impl Payload {
    fn new<T>(value: T) -> Self {
        unsafe fn drop_box<T>(ptr: *mut c_void) {
            drop(Box::from_raw(ptr.cast::<T>()));
        }
        Payload {
            ptr: Box::into_raw(Box::new(value)).cast(),
            drop: drop_box::<T>,
        }
    }

    fn into_raw(self) -> *mut c_void {
        let ptr = self.ptr;
        std::mem::forget(self);
        ptr
    }
}

impl Drop for Payload {
    fn drop(&mut self) {
        unsafe { (self.drop)(self.ptr) }
    }
}

#[derive(Default)]
enum State {
    #[default]
    Pending,
    Done(Result<Payload, Error>),
    Taken,
}

type Slot = Arc<Mutex<State>>;

/// Lives in the task, so the fd is also written when the task is aborted or
/// the runtime shuts down.
struct Done {
    wake: Arc<wake::Wake>,
    slot: Slot,
}

impl Drop for Done {
    fn drop(&mut self) {
        let mut slot = self.slot.lock().unwrap();
        if matches!(*slot, State::Pending) {
            *slot = State::Done(Err(Error::msg(Status::Canceled, "op canceled")));
        }
        drop(slot);
        self.wake.notify();
    }
}

pub struct Op {
    wake: Arc<wake::Wake>,
    slot: Slot,
    task: tokio::task::AbortHandle,
}

pub(crate) unsafe fn submit<T, F>(
    rt: *const Runtime,
    fut: F,
    out: *mut *mut Op,
    err: *mut *mut Error,
) -> Status
where
    T: Send + 'static,
    F: Future<Output = Result<T, Error>> + Send + 'static,
{
    let rt = &*rt;
    let wake = match rt.pool.take() {
        Ok(w) => Arc::new(w),
        Err(e) => return fail(err, Error::new(Status::Io, &e)),
    };
    let slot: Slot = Default::default();
    let done = Done {
        wake: wake.clone(),
        slot: slot.clone(),
    };
    let task = rt
        .tokio
        .spawn(async move {
            let res = fut.await.map(Payload::new);
            *done.slot.lock().unwrap() = State::Done(res);
        })
        .abort_handle();
    *out = Box::into_raw(Box::new(Op { wake, slot, task }));
    Status::Ok
}

#[no_mangle]
pub unsafe extern "C" fn irohz_op_fd(op: *const Op) -> i32 {
    (*op).wake.fd()
}

#[no_mangle]
pub unsafe extern "C" fn irohz_op_result(
    op: *mut Op,
    out: *mut *mut c_void,
    err: *mut *mut Error,
) -> Status {
    let mut slot = (*op).slot.lock().unwrap();
    match std::mem::replace(&mut *slot, State::Taken) {
        State::Pending => {
            *slot = State::Pending;
            Status::Pending
        }
        State::Done(Ok(p)) => {
            if !out.is_null() {
                *out = p.into_raw();
            }
            Status::Ok
        }
        State::Done(Err(e)) => fail(err, e),
        State::Taken => fail(err, Error::msg(Status::InvalidArgument, "result already taken")),
    }
}

/// The fd still becomes readable once the task has ended, with the result if
/// it completed first.
#[no_mangle]
pub unsafe extern "C" fn irohz_op_cancel(op: *const Op) {
    (*op).task.abort();
}

#[no_mangle]
pub unsafe extern "C" fn irohz_op_done(op: *const Op) -> bool {
    !matches!(*(*op).slot.lock().unwrap(), State::Pending)
}

#[no_mangle]
pub unsafe extern "C" fn irohz_op_free(op: *mut Op) {
    Box::from_raw(op).task.abort();
}
