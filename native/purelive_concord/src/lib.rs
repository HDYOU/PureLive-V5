//! `libpurelive_concord.so`: the Concord core as one Android library, behind PureLive's own
//! `pl_concord_*` C ABI.
//!
//! The heavy lifting is upstream: `concord-android` starts the core process
//! (`concord_start`) and registers the `VpnService` callbacks
//! (`concord_set_platform_host`), while `concord-ffi` carries the session functions a host uses
//! to speak JSON-RPC 2.0 with it (`concord_open`/`concord_send`/`concord_close`,
//! `concord_init_dart_api`, `concord_adopt_fd`). This crate does not reimplement any of that: it
//! re-exports those symbols under the `pl_concord_` prefix so the Dart side calls one ABI that
//! PureLive owns and can version.
//!
//! Everything here is tested on the host; only `cargo build --target *-linux-android` produces a
//! loadable Android library.

#![allow(
    unsafe_code,
    reason = "the exported C functions, and the pointers and callbacks a host hands over"
)]

mod purelive_ffi;

pub use purelive_ffi::*;
