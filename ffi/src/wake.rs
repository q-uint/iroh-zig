use std::io;
use std::os::fd::RawFd;
use std::sync::{Arc, Mutex};

struct Fds {
    read: RawFd,
    write: RawFd,
}

impl Fds {
    #[cfg(target_os = "linux")]
    fn new() -> io::Result<Self> {
        let fd = unsafe { libc::eventfd(0, libc::EFD_CLOEXEC) };
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(Fds { read: fd, write: fd })
    }

    #[cfg(not(target_os = "linux"))]
    fn new() -> io::Result<Self> {
        let mut fds = [0; 2];
        if unsafe { libc::pipe(fds.as_mut_ptr()) } < 0 {
            return Err(io::Error::last_os_error());
        }
        let fds = Fds {
            read: fds[0],
            write: fds[1],
        };
        for fd in [fds.read, fds.write] {
            if unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
                return Err(io::Error::last_os_error());
            }
        }
        Ok(fds)
    }

    fn drain(&self) {
        let mut pfd = libc::pollfd {
            fd: self.read,
            events: libc::POLLIN,
            revents: 0,
        };
        let mut buf = [0u8; 8];
        while unsafe { libc::poll(&mut pfd, 1, 0) } > 0 {
            if unsafe { libc::read(self.read, buf.as_mut_ptr().cast(), buf.len()) } <= 0 {
                break;
            }
        }
    }
}

impl Drop for Fds {
    fn drop(&mut self) {
        unsafe {
            libc::close(self.read);
            if self.write != self.read {
                libc::close(self.write);
            }
        }
    }
}

#[derive(Default)]
pub struct Pool {
    free: Mutex<Vec<Fds>>,
}

impl Pool {
    pub fn take(self: &Arc<Self>) -> io::Result<Wake> {
        let fds = match self.free.lock().unwrap().pop() {
            Some(fds) => fds,
            None => Fds::new()?,
        };
        Ok(Wake {
            fds: Some(fds),
            pool: self.clone(),
        })
    }
}

pub struct Wake {
    fds: Option<Fds>,
    pool: Arc<Pool>,
}

impl Wake {
    pub fn fd(&self) -> RawFd {
        self.fds.as_ref().unwrap().read
    }

    pub fn notify(&self) {
        let one = 1u64.to_ne_bytes();
        let len = if cfg!(target_os = "linux") { 8 } else { 1 };
        unsafe { libc::write(self.fds.as_ref().unwrap().write, one.as_ptr().cast(), len) };
    }
}

impl Drop for Wake {
    fn drop(&mut self) {
        let fds = self.fds.take().unwrap();
        fds.drain();
        self.pool.free.lock().unwrap().push(fds);
    }
}
