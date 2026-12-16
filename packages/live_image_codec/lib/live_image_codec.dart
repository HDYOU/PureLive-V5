/// A decode-only image codec written in Rust, for Flutter.
///
/// `RustImageDecoder.decode` returns a `ui.Image`; `decodeRgba` returns the
/// pixels. Both block the calling isolate, so UI code should call
/// `decodeAsync` / `decodeRgbaAsync`, which decode on a `DecodeWorkers`
/// background isolate. Animated GIF/APNG files are decoded frame by frame by
/// `decodeAnimation`, or by `decodeAny`, which answers "still or animated"
/// from the bytes themselves. Formats, parallelism and the zero-copy path are
/// described in `BENCHMARK.md` and `rust/src/lib.rs`.
library;

export 'src/animation_handle.dart'
    show OpenedAnimation, RustAnimationHandle, openAnimationRaw;
export 'src/bindings.dart' show PliImageInfo, PliNative;
export 'src/decoder.dart'
    show
        AnimationFrame,
        DecodedAnimation,
        DecodedImage,
        DecodedStill,
        ImageCodecException,
        RgbaImage,
        RustAnimation,
        RustImageDecoder;
export 'src/workers.dart' show DecodeWorkers;
