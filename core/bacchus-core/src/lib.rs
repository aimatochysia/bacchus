// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Bacchus native core, loaded by the Android app as `libbacchus_core.so`.
//!
//! The Flutter bindings (flutter_rust_bridge) and the JNI surface for the
//! Kotlin host are added in M0/M1; for now this crate links the core modules
//! so the cross-compiled library is exercised in CI.

pub use bacchus_keyboard as keyboard;
pub use bacchus_vault as vault;

/// Version of the native core, reported in About.
pub fn core_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}
