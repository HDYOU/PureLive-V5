//! The core's process and platform assembly, taken from Concord's own `bins/android` so this
//! library does not have to link `libconcord.so`'s crate.
//!
//! `concord-android` is the thin crate around these same files. Depending on it would also pull
//! its features - `tokio/full`, `log`/`tracing` at `release_max_level_debug`, and above all
//! `concord-engine` with `script`, which links QuickJS. Concord's workspace table leaves that
//! one off (`concord-engine = { default-features = false }`); only `bins/android` adds it, so
//! assembling the core here instead is what keeps the JavaScript engine out of the `.so`.
//!
//! Upstream keeps this code host-testable: nothing in it is Android-only except the `liblog`
//! call in [`logcat`], so `cargo test` on the host covers the same paths.

pub mod core;
pub(crate) mod logcat;
pub mod platform;
