//! The boundary with libcomb: the declarations of comb.h, and the little that
//! must be `unsafe` to make them safe to call. Nothing else in the crate is.
#![allow(unsafe_code)]

use std::ffi::{c_char, c_int, CStr};
use std::ptr;
use std::slice;

/// `comb_store` in comb.h. Only ever behind a pointer.
#[repr(C)]
struct CombStore {
    _private: [u8; 0],
}

extern "C" {
    fn comb_open(config_json: *const u8, len: usize, out: *mut *mut CombStore) -> c_int;
    fn comb_close(s: *mut CombStore);
    fn comb_handle(
        s: *mut CombStore,
        req: *const u8,
        req_len: usize,
        out: *mut *mut u8,
        out_len: *mut usize,
    ) -> c_int;
    fn comb_free(buf: *mut u8, len: usize);
    fn comb_version() -> *const c_char;
    fn comb_abi_version() -> u32;
    fn comb_strerror(code: c_int) -> *const c_char;
    fn comb_last_error(s: *mut CombStore, out: *mut *mut u8, out_len: *mut usize) -> c_int;
}

/// Owns a `comb_store*`, open or holding the error of a failed open. It may be
/// null, which every function used here accepts.
pub(crate) struct Handle(*mut CombStore);

// SAFETY: comb.h says every function may be called from any thread, so the
// handle may move between threads.
unsafe impl Send for Handle {}
// SAFETY: comb.h says calls on one store run one at a time, so the library
// serialises the calls made through `&Handle`. The exception is `comb_close`,
// which only `drop` calls, and `drop` has the only reference.
unsafe impl Sync for Handle {}

impl Handle {
    /// The code of `comb_open`, and the handle to use or to ask why.
    pub(crate) fn open(config: &[u8]) -> (c_int, Handle) {
        let mut store = ptr::null_mut();
        // SAFETY: `config` is valid for its length and not kept; `store` is a
        // valid place for the result.
        let code = unsafe { comb_open(config.as_ptr(), config.len(), &mut store) };
        (code, Handle(store))
    }

    /// `None` if there is no response.
    pub(crate) fn handle(&self, request: &[u8]) -> Result<Option<Vec<u8>>, c_int> {
        let mut out = Buffer::empty();
        // SAFETY: the handle is live until `drop`; `request` is valid for its
        // length and not kept; `out` has places for the pointer and length.
        let code = unsafe {
            comb_handle(
                self.0,
                request.as_ptr(),
                request.len(),
                &mut out.ptr,
                &mut out.len,
            )
        };
        match code {
            0 => Ok(out.text()),
            code => Err(code),
        }
    }

    /// The explanation of the last failure, if there is one.
    pub(crate) fn last_error(&self) -> Option<String> {
        let mut out = Buffer::empty();
        // SAFETY: as in `handle`; a null store is allowed.
        unsafe { comb_last_error(self.0, &mut out.ptr, &mut out.len) };
        out.text()
            .map(|text| String::from_utf8_lossy(&text).into_owned())
    }
}

impl Drop for Handle {
    fn drop(&mut self) {
        // SAFETY: the pointer came from `comb_open` and is closed only here.
        unsafe { comb_close(self.0) }
    }
}

/// Text the library returned. Dropping it frees it, on every path.
struct Buffer {
    ptr: *mut u8,
    len: usize,
}

impl Buffer {
    fn empty() -> Buffer {
        Buffer {
            ptr: ptr::null_mut(),
            len: 0,
        }
    }

    /// A copy of the text, or `None` if there is none.
    fn text(&self) -> Option<Vec<u8>> {
        if self.ptr.is_null() || self.len == 0 {
            return None;
        }
        // SAFETY: the library returned `len` bytes at `ptr`, which live until
        // `comb_free`.
        Some(unsafe { slice::from_raw_parts(self.ptr, self.len) }.to_vec())
    }
}

impl Drop for Buffer {
    fn drop(&mut self) {
        // SAFETY: the pointer and length are as the library returned them, or
        // null, which is ignored.
        unsafe { comb_free(self.ptr, self.len) }
    }
}

pub(crate) fn version() -> &'static str {
    // SAFETY: a NUL-terminated string that is never freed.
    unsafe { CStr::from_ptr(comb_version()) }
        .to_str()
        .unwrap_or("unknown")
}

pub(crate) fn abi_version() -> u32 {
    // SAFETY: takes nothing and returns a number.
    unsafe { comb_abi_version() }
}

pub(crate) fn code_name(code: c_int) -> &'static str {
    // SAFETY: never null, NUL-terminated and never freed, for any number.
    unsafe { CStr::from_ptr(comb_strerror(code)) }
        .to_str()
        .unwrap_or("COMB_ERR_UNKNOWN")
}
