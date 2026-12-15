/// A decode-only image codec written in Rust, for Flutter.
///
/// `RustImageDecoder.decode` returns a `ui.Image`; `decodeRgba` returns the
/// pixels. Both block the calling isolate, so UI code should call
/// `decodeAsync` / `decodeRgbaAsync`, which decode on a `DecodeWorkers`
/// background isolate. Formats, parallelism and the zero-copy path are
/// described in `BENCHMARK.md` and `rust/src/lib.rs`.
library;

export 'src/bindings.dart' show PliImageInfo, PliNative;
export 'src/decoder.dart' show ImageCodecException, RgbaImage, RustImageDecoder;
export 'src/workers.dart' show DecodeWorkers;
