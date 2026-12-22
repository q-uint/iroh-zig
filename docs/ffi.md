# FFI design

A small Rust crate in `ffi/` on top of iroh, built for this repo's Zig wrapper only. It replaced iroh-c-ffi. Exports use the `irohz_` prefix.

Goals: clear ownership, errors with a cause, cancel on every call that waits, and a natural fit with `std.Io`. Non-goals: a general C API for other languages.

## Handles

| Option | Pros | Cons |
| --- | --- | --- |
| Pointer to a Box pointer (iroh-c-ffi) | Nothing to build | Easy to misread, the header hid that `endpoint_accept_any_cb` took ownership |
| Plain owned pointer, `irohz_endpoint *` | Maps to a Zig `*Endpoint`, ownership visible in the signature | Use after free is still undefined behaviour |
| Integer handles in a table | Use after free becomes an error | Global table, a lock on every call |

**Decision:** plain owned pointers. Each object holds an `Arc`, and `close` is separate from `free`. `close` is safe while ops are pending and completes them with `closed`. `free` is only valid once no ops are pending. Functions are plain `extern "C"` with a hand written header, no safer-ffi, whose `repr_c::Box` is what produced the pointer to pointer signatures.

## Errors

| Option | Pros | Cons |
| --- | --- | --- |
| Status code only (iroh-c-ffi) | Simple | No cause, a bind error drops the OS error |
| Thread local last error | Signatures stay short | Wrong when results are produced on a tokio thread, easy to read stale |
| Status code plus an error handle | Thread safe, cause is explicit | One more thing to free |

**Decision:** status code plus an error handle holding a code and a message, freed by the caller. Synchronous calls and `irohz_op_result` take a nullable `irohz_error **`. In Zig the code becomes the error set and the message goes to an optional `Diagnostics` argument.

## Waiting and cancel

| Option | Pros | Cons |
| --- | --- | --- |
| Callbacks (iroh-c-ffi `_cb`) | No blocked thread | Callback runs on a runtime thread where blocking calls panic, `ctx` lifetime is on the caller |
| Blocking calls with `timeout_ms` and a cancel token | Matches the current Zig API, cancel works from any thread | One thread per pending call, bypasses `std.Io` |
| Submit, then wait on a wake fd | No threads on the Zig side, fits every `std.Io` backend | Most design work |

**Decision:** submit, then wait on a wake fd.

Why an fd: in Zig 0.17 the only `std.Io` primitive that waits on something outside the `Io` is `io.operate(.file_read_streaming)`. It works on `Threaded` (blocking read, canceled with `SIG.IO`), `Uring` (io_uring read) and `Dispatch` (GCD read source). Waking Zig from a tokio thread any other way is unsafe: `futexWake` on `Uring` and `Dispatch` acts on the calling thread's fiber or ring, so it only works on `Threaded`.

| Option | Pros | Cons |
| --- | --- | --- |
| One fd per runtime plus a reader task that wakes waiters | Few fds | A long lived task, and a decision on who starts it |
| One fd per pending op, pooled | No reader task, each wait and cancel is plain `std.Io` | An eventfd (Linux) or a pipe (macOS) per pending op, bounded by the fd limit |

**Decision:** one fd per pending op, taken from a pool owned by the runtime.

- `irohz_runtime` owns the tokio runtime and the fd pool.
- Every call that waits returns an `irohz_op *` at once. `irohz_op_fd(op)` is the fd that becomes readable when the op is done.
- `irohz_op_result(op, &out, &err)` takes the result once the fd is readable.
- `irohz_op_cancel(op)` stops the op. The fd still becomes readable once the task has ended, and the result is there if it completed first. A canceled op ends with `IROHZ_CANCELED`.
- `irohz_op_free(op)` cancels the op if it is still pending, drops any result not taken, and returns the fd to the pool.
- Memory passed to an op, such as a read or write buffer, is used in place and must stay valid until the fd is readable.
- Timeouts are not in the FFI. The Zig side waits on the fd with a `std.Io` timeout.
- No callbacks into user code.

A Zig call then reads like ordinary `std.Io` code: submit, read the fd, take the result, free the op. On a timeout or `error.Canceled` it cancels the op and waits, with cancelation blocked, until the fd is readable. So a call never returns while Rust may still use the caller's memory, and a result that arrived just before is returned instead of dropped.

## Open questions

- Only tested on `Io.Threaded`. In Zig 0.17.1 the evented backends (`Dispatch`, `Uring`) do not compile, and `Dispatch` timeouts and cancel of fd reads are broken.
- One runtime per process, or one per `Io` instance.
- Pool size and what happens when it runs out: grow, or fail with an error.
- Whether to keep sending fixes upstream to iroh-c-ffi.
