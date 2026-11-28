// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Bacchus native core, loaded by the app as `libbacchus_core.so`.
//!
//! The app talks to it through one C function, [`bacchus_call`], taking a
//! method name and JSON arguments and returning JSON
//! (`{"ok": …}` or `{"err": "…"}`). Keeping the boundary to a single
//! dispatcher keeps the FFI surface tiny and easy to audit; Dart binds it
//! with `dart:ffi` (app/lib/src/core/native.dart).

mod api;

use std::ffi::{c_char, CStr, CString};

pub use bacchus_keyboard as keyboard;
pub use bacchus_store as store;
pub use bacchus_vault as vault;

pub use api::call;

/// Version of the native core, reported in About.
pub fn core_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

/// Calls `method` with `args` (JSON). Returns a newly allocated JSON string
/// that must be released with [`bacchus_free`].
///
/// # Safety
/// `method` and `args` must be valid NUL-terminated UTF-8 strings (or null).
#[no_mangle]
pub unsafe extern "C" fn bacchus_call(method: *const c_char, args: *const c_char) -> *mut c_char {
    let read = |p: *const c_char| -> String {
        if p.is_null() {
            String::new()
        } else {
            // SAFETY: caller guarantees a valid NUL-terminated string.
            unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
        }
    };
    let (m, a) = (read(method), read(args));
    let out = std::panic::catch_unwind(|| call(&m, &a))
        .unwrap_or_else(|_| r#"{"err":"internal error (panic)"}"#.to_string());
    CString::new(out).unwrap_or_default().into_raw()
}

/// Frees a string returned by [`bacchus_call`].
///
/// # Safety
/// `s` must come from `bacchus_call` and not be freed twice.
#[no_mangle]
pub unsafe extern "C" fn bacchus_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: `s` was produced by CString::into_raw in bacchus_call.
        drop(unsafe { CString::from_raw(s) });
    }
}
