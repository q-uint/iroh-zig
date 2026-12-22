use std::ffi::{c_char, CStr};

use iroh::{PublicKey, SecretKey};

use crate::{fail, parse_utf8, Error, Status};

/// Leaves the input out of the message, it may be a secret.
unsafe fn parse<T: std::str::FromStr>(s: *const c_char, what: &str) -> Result<T, Error> {
    parse_utf8(CStr::from_ptr(s).to_bytes())
        .ok_or_else(|| Error::msg(Status::InvalidArgument, format!("invalid {what}")))
}

/// Accepts hex or base32, like iroh's `FromStr`.
#[no_mangle]
pub unsafe extern "C" fn irohz_public_key_parse(s: *const c_char, out: *mut u8, err: *mut *mut Error) -> Status {
    match parse::<PublicKey>(s, "public key") {
        Ok(key) => {
            *out.cast::<[u8; 32]>() = *key.as_bytes();
            Status::Ok
        }
        Err(e) => fail(err, e),
    }
}

#[no_mangle]
pub unsafe extern "C" fn irohz_secret_key_parse(s: *const c_char, out: *mut u8, err: *mut *mut Error) -> Status {
    match parse::<SecretKey>(s, "secret key") {
        Ok(key) => {
            *out.cast::<[u8; 32]>() = key.to_bytes();
            Status::Ok
        }
        Err(e) => fail(err, e),
    }
}
