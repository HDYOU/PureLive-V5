//! `libpurelive_concord.so`: the Concord core as one Android library, behind PureLive's own
//! `pl_concord_*` C ABI.
//!
//! The heavy lifting is upstream: [`android::core`] starts the core process, [`purelive_ffi`]
//! holds the `VpnService` host and wraps the session functions of `concord-ffi`
//! (`concord_open`/`concord_send`/`concord_close`, `concord_init_dart_api`, `concord_adopt_fd`).
//! All of them are exported under the `pl_concord_` prefix so the Dart side calls one ABI that
//! PureLive owns and can version.
//!
//! The assembly lives here rather than in `concord-android` so the build does not inherit that
//! crate's features - `concord-engine` with `script` above all, which links QuickJS.
//!
//! Everything here is tested on the host; only `cargo build --target *-linux-android` produces a
//! loadable Android library.

#![allow(
    unsafe_code,
    reason = "the exported C functions, and the pointers and callbacks a host hands over"
)]

mod android;
mod purelive_ffi;

pub use purelive_ffi::*;
