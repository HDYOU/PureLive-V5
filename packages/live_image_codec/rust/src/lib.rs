//! Decode-only image codec for PureLive (`W06`).
//!
//! Design rules:
//!
//! * **Decoding only.** The `image` crate is compiled without its encoders;
//!   every format its decoders cover is on (JPEG, PNG, GIF, BMP, ICO, TIFF,
//!   TGA, DDS, HDR, EXR, PNM, QOI, farbfeld). JPEG goes through
//!   `libjpeg-turbo-rs`, WebP through `wpd`, AVIF through `av1oxide`, BMP
//!   through `oxideav-bmp`, JPEG XL through `zenjxl-decoder`, SVG through
//!   `resvg` — all purely to decode, all without a C dependency.
//! * **One pass, no intermediate RGBA copy.** The decoded image is sampled
//!   straight into the caller's RGBA8 buffer, at the requested size, so a
//!   4000 × 3000 cover decoded at 720 px never allocates 48 MB of RGBA.
//! * **Parallel.** Output rows are independent, so sampling, channel
//!   expansion and downscaling run on the global rayon pool
//!   (`par_chunks_mut`), one row per thread chunk.
//! * **SIMD where it pays.** Full-size rows are copied with `memcpy`
//!   (already vectorised, and the only correct choice for RGBA→RGBA), the
//!   RGB→RGBA and grey→RGBA expansions are written as fixed-width chunk
//!   loops that LLVM turns into SSE2/AVX2 or NEON, and the shrink path uses
//!   integer sums that vectorise the same way.
//!
//! The C ABI below is what the Dart package `live_image_codec` binds to.

use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::{c_char, CStr, CString};
use std::slice;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::Mutex;

use image::ImageReader;

pub mod anim;
#[cfg(feature = "avif")]
mod avif;
mod bmp;
mod jpeg;
#[cfg(feature = "jxl")]
mod jxl;
mod orient;
mod sample;
#[cfg(feature = "svg")]
mod svg;
mod webp;

/// Pixel layouts this codec can hand back. Only [`FORMAT_RGBA8`] is produced
/// today; the field exists so a future decoder can return premultiplied or
/// 16-bit data without a new entry point.
pub const FORMAT_RGBA8: u32 = 0;

/// Return codes of the C entry points.
pub const OK: i32 = 0;
pub const ERR_ARGS: i32 = -1;
pub const ERR_DECODE: i32 = -2;
pub const ERR_TOO_SMALL: i32 = -3;

/// Geometry of a decoded picture, `repr(C)` for the Dart side.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct PliImageInfo {
    /// Width in pixels.
    pub width: u32,
    /// Height in pixels.
    pub height: u32,
    /// Bytes per row (`width * 4` for RGBA8).
    pub stride: u32,
    /// One of the `FORMAT_*` constants.
    pub format: u32,
}

/// A Rust-owned decode result: `data` is `len` bytes of RGBA8.
#[repr(C)]
pub struct PliImage {
    /// Pixel buffer, freed by [`pli_image_free`].
    pub data: *mut u8,
    /// Length of `data` in bytes.
    pub len: usize,
    /// Geometry of `data`.
    pub info: PliImageInfo,
}

/// A decode failure with a message worth showing in a log.
#[derive(Debug)]
pub enum Error {
    /// The bytes are not an image this build can read.
    Decode(String),
    /// The caller's buffer is smaller than the picture.
    TooSmall {
        /// Needed bytes.
        needed: usize,
        /// Provided bytes.
        got: usize,
    },
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Decode(message) => write!(f, "{message}"),
            Self::TooSmall { needed, got } => write!(f, "buffer too small: {needed} > {got}"),
        }
    }
}

impl std::error::Error for Error {}

thread_local! {
    static LAST_ERROR: RefCell<CString> = RefCell::new(CString::new("").unwrap());
    /// Staging buffer for an EXIF-rotated decode (grows, never shrinks).
    static ORIENTED: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

fn set_last_error(message: &str) {
    let sanitized = message.replace('\0', " ");
    LAST_ERROR.with(|slot| {
        *slot.borrow_mut() =
            CString::new(sanitized).unwrap_or_else(|_| CString::new("error").unwrap());
    });
}

/// Reads the header and returns the size the picture is **displayed** at,
/// without decoding pixels (JPEG, PNG and AVIF answer from the header alone).
///
/// For an EXIF orientation of 5-8 that is the stored size with width and
/// height swapped, so a caller sizing a buffer with this gets the picture it
/// will actually see.
pub fn probe(bytes: &[u8]) -> Result<(u32, u32), Error> {
    let (width, height) = native_dims(bytes)?;
    Ok(orient::swap(orient::of(bytes), width, height))
}

/// The size as stored in the file, before EXIF orientation.
fn native_dims(bytes: &[u8]) -> Result<(u32, u32), Error> {
    if jpeg::is_jpeg(bytes) {
        return jpeg::dimensions(bytes).map_err(Error::Decode);
    }
    if bmp::is_bmp(bytes) {
        return bmp::dimensions(bytes).map_err(Error::Decode);
    }
    #[cfg(feature = "jxl")]
    if jxl::is_jxl(bytes) {
        return jxl::dimensions(bytes).map_err(Error::Decode);
    }
    #[cfg(feature = "svg")]
    if svg::is_svg(bytes) {
        return svg::dimensions(bytes).map_err(Error::Decode);
    }
    #[cfg(feature = "avif")]
    if avif::is_avif(bytes) {
        return avif::dimensions(bytes).map_err(Error::Decode);
    }
    let reader = ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|error| Error::Decode(error.to_string()))?;
    reader
        .into_dimensions()
        .map_err(|error| Error::Decode(error.to_string()))
}

/// Decodes `bytes` and writes RGBA8 into `dst`, scaled down so that neither
/// side exceeds `max_dim` (`0` keeps the original size).
///
/// Returns the written geometry; the pixels are exactly
/// `width * height * 4` bytes, tightly packed, ready for
/// `ui.decodeImageFromPixels`/`ui.ImageDescriptor.raw`.
pub fn decode_into(bytes: &[u8], dst: &mut [u8], max_dim: u32) -> Result<PliImageInfo, Error> {
    // SVG answers both questions at once and has no EXIF orientation, so it
    // takes the shortcut: one usvg parse per decode instead of one per call
    // into this module.
    #[cfg(feature = "svg")]
    if svg::is_svg(bytes) {
        return svg::decode(bytes, dst, max_dim);
    }
    let orientation = orient::of(bytes);
    let (width, height) = probe(bytes)?;
    let (dw, dh) = fit(width, height, max_dim);
    if orientation == 1 {
        return decode_to(bytes, dst, dw, dh, (width, height));
    }
    // A turned picture: decode at the stored proportions into a scratch
    // buffer, then rotate it into `dst` at the displayed size.
    let (sw, sh) = native_dims(bytes)?;
    let (iw, ih) = fit(sw, sh, max_dim);
    let stride = dw as usize * 4;
    let needed = stride * dh as usize;
    if dst.len() < needed {
        return Err(Error::TooSmall {
            needed,
            got: dst.len(),
        });
    }
    let staged = iw as usize * 4 * ih as usize;
    ORIENTED.with(|cell| {
        let mut buffer = cell.borrow_mut();
        if buffer.len() < staged {
            buffer.resize(staged, 0);
        }
        let info = decode_to(bytes, &mut buffer[..staged], iw, ih, (sw, sh))?;
        if (info.width, info.height) != (iw, ih) || (dw, dh) != (ih, iw) {
            return Err(Error::Decode(format!(
                "orientation {orientation}: staged {}x{} for {}x{} target",
                info.width, info.height, dw, dh
            )));
        }
        orient::apply(
            &buffer[..staged],
            info.width,
            info.height,
            dst,
            dw,
            dh,
            stride,
            orientation,
        );
        Ok(PliImageInfo {
            width: dw,
            height: dh,
            stride: dw * 4,
            format: FORMAT_RGBA8,
        })
    })
}

/// Decodes at exactly `dw × dh`, the size the caller already fitted.
fn decode_to(
    bytes: &[u8],
    dst: &mut [u8],
    dw: u32,
    dh: u32,
    native: (u32, u32),
) -> Result<PliImageInfo, Error> {
    let (sw, sh) = native;
    if webp::is_webp(bytes) {
        // WebP is decoded by wpd straight into `dst`, at the target size.
        webp::decode_into(bytes, dst, dw, dh, (sw, sh))?;
        return Ok(PliImageInfo {
            width: dw,
            height: dh,
            stride: dw * 4,
            format: FORMAT_RGBA8,
        });
    }
    #[cfg(feature = "avif")]
    if avif::is_avif(bytes) {
        // AVIF: `av1oxide` decodes, the shared row writer samples into `dst`.
        let stride = dw as usize * 4;
        let needed = stride * dh as usize;
        if dst.len() < needed {
            return Err(Error::TooSmall {
                needed,
                got: dst.len(),
            });
        }
        avif::decode_into(bytes, dst, dw, dh, (sw, sh)).map_err(Error::Decode)?;
        return Ok(PliImageInfo {
            width: dw,
            height: dh,
            stride: dw * 4,
            format: FORMAT_RGBA8,
        });
    }
    #[cfg(feature = "jxl")]
    if jxl::is_jxl(bytes) {
        // JPEG XL: `zenjxl-decoder` renders straight into `dst` when the file
        // has no alpha and needs no scaling, otherwise through `sample`.
        let needed = dw as usize * 4 * dh as usize;
        if dst.len() < needed {
            return Err(Error::TooSmall {
                needed,
                got: dst.len(),
            });
        }
        jxl::decode_into(bytes, dst, dw, dh, native).map_err(Error::Decode)?;
        return Ok(PliImageInfo {
            width: dw,
            height: dh,
            stride: dw * 4,
            format: FORMAT_RGBA8,
        });
    }
    if bmp::is_bmp(bytes) {
        // BMP: `oxideav-bmp` decodes, the swizzle writes RGBA straight into
        // `dst` (an uncompressed format, so this is the whole cost).
        return match bmp::decode_into(bytes, dst, dw, dh, native) {
            Ok(()) => Ok(PliImageInfo {
                width: dw,
                height: dh,
                stride: dw * 4,
                format: FORMAT_RGBA8,
            }),
            // An exotic BMP `oxideav-bmp` refuses still has a chance in `image`.
            Err(_) => decode_with_image(bytes, dst, dw, dh, native),
        };
    }
    if jpeg::is_jpeg(bytes) && jpeg::components(bytes) != Some(4) {
        // 4-component streams (CMYK/YCCK) stay on `image`: libjpeg-turbo stages
        // them through an internal buffer and its colour conversion is slower
        // than zune-jpeg's here, and covers are never CMYK.
        let needed = dw as usize * 4 * dh as usize;
        if dst.len() < needed {
            return Err(Error::TooSmall {
                needed,
                got: dst.len(),
            });
        }
        return match jpeg::decode_into(bytes, dst, dw, dh, (sw, sh)) {
            Ok(()) => Ok(PliImageInfo {
                width: dw,
                height: dh,
                stride: dw * 4,
                format: FORMAT_RGBA8,
            }),
            // A stream libjpeg-turbo refuses (12-bit, lossless, corrupt) still
            // has a chance in `image`, so only this branch falls through.
            Err(_) => decode_with_image(bytes, dst, dw, dh, native),
        };
    }
    decode_with_image(bytes, dst, dw, dh, native)
}

/// The `image` crate path: every format except WebP, AVIF and JPEG.
fn decode_with_image(
    bytes: &[u8],
    dst: &mut [u8],
    dw: u32,
    dh: u32,
    native: (u32, u32),
) -> Result<PliImageInfo, Error> {
    let reader = ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|error| Error::Decode(error.to_string()))?;
    let image = reader
        .decode()
        .map_err(|error| Error::Decode(error.to_string()))?;
    let (sw, sh) = native;
    if sw == 0 || sh == 0 || image.width() == 0 || image.height() == 0 {
        return Err(Error::Decode("empty picture".to_owned()));
    }
    let stride = dw as usize * 4;
    let needed = stride * dh as usize;
    if dst.len() < needed {
        return Err(Error::TooSmall {
            needed,
            got: dst.len(),
        });
    }
    sample::write(&image, &mut dst[..needed], dw, dh, stride);
    Ok(PliImageInfo {
        width: dw,
        height: dh,
        stride: stride as u32,
        format: FORMAT_RGBA8,
    })
}

/// Decodes into a buffer this library owns (see [`pli_decode_alloc`]).
pub fn decode(bytes: &[u8], max_dim: u32) -> Result<(Vec<u8>, PliImageInfo), Error> {
    let (w, h) = probe(bytes)?;
    let (dw, dh) = fit(w, h, max_dim);
    let mut buffer = vec![0u8; dw as usize * dh as usize * 4];
    let info = decode_into(bytes, &mut buffer, max_dim)?;
    Ok((buffer, info))
}

/// Fits `sw × sh` into `max_dim` (longest side), never enlarging.
#[inline]
fn fit(sw: u32, sh: u32, max_dim: u32) -> (u32, u32) {
    let longest = sw.max(sh);
    if max_dim == 0 || longest <= max_dim {
        return (sw, sh);
    }
    let scale = max_dim as f64 / longest as f64;
    let dw = ((sw as f64 * scale).round() as u32).max(1);
    let dh = ((sh as f64 * scale).round() as u32).max(1);
    (dw, dh)
}

/// Whether `bytes` are an animation this build decodes (GIF or APNG).
#[inline]
pub fn is_animation(bytes: &[u8]) -> bool {
    anim::is_animated(bytes)
}

/// Decodes every frame of a GIF/APNG into the `max_width` × `max_height` box.
///
/// Frames come back canvas-sized and already composited, each with the delay
/// that follows it, which is what a multi-frame `ImageStreamCompleter` needs.
pub fn decode_animation(
    bytes: &[u8],
    max_width: u32,
    max_height: u32,
) -> Result<anim::Animation, Error> {
    anim::decode(bytes, max_width, max_height).map_err(Error::Decode)
}

/// Sets the rayon worker count (`0` keeps the machine's own).
#[no_mangle]
pub extern "C" fn pli_set_threads(threads: u32) -> i32 {
    let threads = threads as usize;
    let builder = rayon::ThreadPoolBuilder::new();
    let result = if threads == 0 {
        builder.build_global()
    } else {
        builder.num_threads(threads).build_global()
    };
    match result {
        Ok(()) => OK,
        Err(error) => {
            set_last_error(&error.to_string());
            ERR_ARGS
        }
    }
}

/// Number of rayon workers.
#[no_mangle]
pub extern "C" fn pli_threads() -> u32 {
    rayon::current_num_threads() as u32
}

/// Reads the picture's size without decoding pixels.
///
/// # Safety
/// `src` must point to `len` readable bytes, `out` to a writable
/// [`PliImageInfo`].
#[no_mangle]
pub unsafe extern "C" fn pli_probe(src: *const u8, len: usize, out: *mut PliImageInfo) -> i32 {
    if src.is_null() || out.is_null() || len == 0 {
        set_last_error("null pointer or empty input");
        return ERR_ARGS;
    }
    let bytes = slice::from_raw_parts(src, len);
    match probe(bytes) {
        Ok((width, height)) => {
            *out = PliImageInfo {
                width,
                height,
                stride: width * 4,
                format: FORMAT_RGBA8,
            };
            OK
        }
        Err(error) => {
            set_last_error(&error.to_string());
            ERR_DECODE
        }
    }
}

/// Decodes `src` into the caller's RGBA8 buffer, scaled so the longest side
/// is at most `max_dim` (`0` = original).
///
/// # Safety
/// `src`/`dst` must be valid for `len`/`dst_len` bytes and must not overlap;
/// `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn pli_decode_into(
    src: *const u8,
    len: usize,
    dst: *mut u8,
    dst_len: usize,
    max_dim: u32,
    out: *mut PliImageInfo,
) -> i32 {
    if src.is_null() || dst.is_null() || out.is_null() || len == 0 || dst_len == 0 {
        set_last_error("null pointer or empty buffer");
        return ERR_ARGS;
    }
    let bytes = slice::from_raw_parts(src, len);
    let target = slice::from_raw_parts_mut(dst, dst_len);
    match decode_into(bytes, target, max_dim) {
        Ok(info) => {
            *out = info;
            OK
        }
        Err(Error::TooSmall { needed, got }) => {
            set_last_error(&format!("buffer too small: {needed} > {got}"));
            ERR_TOO_SMALL
        }
        Err(error) => {
            set_last_error(&error.to_string());
            ERR_DECODE
        }
    }
}

/// Decodes into a buffer the library allocates; free it with
/// [`pli_image_free`].
///
/// # Safety
/// `src` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn pli_decode_alloc(
    src: *const u8,
    len: usize,
    max_dim: u32,
) -> *mut PliImage {
    if src.is_null() || len == 0 {
        set_last_error("null pointer or empty input");
        return std::ptr::null_mut();
    }
    let bytes = slice::from_raw_parts(src, len);
    match decode(bytes, max_dim) {
        Ok((mut buffer, info)) => {
            let image = Box::new(PliImage {
                data: buffer.as_mut_ptr(),
                len: buffer.len(),
                info,
            });
            std::mem::forget(buffer);
            Box::into_raw(image)
        }
        Err(error) => {
            set_last_error(&error.to_string());
            std::ptr::null_mut()
        }
    }
}

/// An animation: every frame of a GIF or APNG at one target size.
///
/// `data` is one allocation holding `frames` little-endian `u32` delays (in
/// milliseconds) followed by `frames * frame_bytes` of tightly packed RGBA8,
/// where `frame_bytes = stride * height`. One buffer, one free.
#[repr(C)]
pub struct PliAnimation {
    /// Delays, then pixels; freed by [`pli_anim_free`].
    pub data: *mut u8,
    /// Length of `data` in bytes.
    pub len: usize,
    /// Number of frames in `data`.
    pub frames: u32,
    /// Width of one frame in pixels.
    pub width: u32,
    /// Height of one frame in pixels.
    pub height: u32,
    /// Bytes per row of one frame (`width * 4`).
    pub stride: u32,
}

/// Whether these bytes are an animation this build can decode (GIF or APNG).
///
/// # Safety
/// `src` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn pli_anim_is_animated(src: *const u8, len: usize) -> i32 {
    if src.is_null() || len == 0 {
        return 0;
    }
    i32::from(anim::is_animated(slice::from_raw_parts(src, len)))
}

/// Decodes every frame of a GIF/APNG into the `max_width` × `max_height` box.
///
/// Returns null (with [`pli_last_error`] set) when the bytes are not an
/// animation, when a frame fails, or when the sequence is larger than the
/// library's limits (`anim::MAX_FRAMES`, `anim::MAX_BYTES`).
///
/// # Safety
/// `src` must point to `len` readable bytes; the result must be freed with
/// [`pli_anim_free`].
#[no_mangle]
pub unsafe extern "C" fn pli_anim_decode(
    src: *const u8,
    len: usize,
    max_width: u32,
    max_height: u32,
) -> *mut PliAnimation {
    if src.is_null() || len == 0 {
        set_last_error("null pointer or empty input");
        return std::ptr::null_mut();
    }
    let bytes = slice::from_raw_parts(src, len);
    if !anim::is_animated(bytes) {
        set_last_error("not an animated GIF or APNG");
        return std::ptr::null_mut();
    }
    match anim::decode(bytes, max_width, max_height) {
        Ok(animation) => {
            let frames = animation.frames.len();
            let frame_bytes = animation.width as usize * 4 * animation.height as usize;
            let mut buffer = Vec::with_capacity(frames * 4 + frames * frame_bytes);
            for (_, delay) in &animation.frames {
                buffer.extend_from_slice(&delay.to_le_bytes());
            }
            for (pixels, _) in &animation.frames {
                buffer.extend_from_slice(pixels);
            }
            let anim = Box::new(PliAnimation {
                data: buffer.as_mut_ptr(),
                len: buffer.len(),
                frames: frames as u32,
                width: animation.width,
                height: animation.height,
                stride: animation.width * 4,
            });
            std::mem::forget(buffer);
            Box::into_raw(anim)
        }
        Err(error) => {
            set_last_error(&format!("animation decode failed: {error}"));
            std::ptr::null_mut()
        }
    }
}

/// Geometry of an animation held open by [`pli_anim_open`], `repr(C)`.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct PliAnimInfo {
    /// Number of frames.
    pub frames: u32,
    /// Width of one frame in pixels, after the decode box.
    pub width: u32,
    /// Height of one frame in pixels, after the decode box.
    pub height: u32,
    /// Bytes per row (`width * 4`).
    pub stride: u32,
}

/// Open animations, so `Dart` can take one frame at a time.
///
/// The whole sequence is decoded once and kept here, not on the Dart heap: a
/// 24-frame 480x270 emote is 12 MiB of RGBA that the image cache cannot see,
/// and a page of them would quietly own hundreds of megabytes. With a handle,
/// the only resident copy is this one, it is bounded below, and a picture that
/// scrolls away can close it and re-open later from the compressed bytes.
static ANIMATIONS: Mutex<Option<HashMap<u64, anim::Animation>>> = Mutex::new(None);
static NEXT_HANDLE: AtomicU64 = AtomicU64::new(1);
static HELD_BYTES: AtomicUsize = AtomicUsize::new(0);

/// How many bytes of decoded animation may be held at once.
///
/// Four 64 MiB emote animations would be a video, not a screen; refusing the
/// fifth open makes the Dart side fall back to decoding one sequence and
/// copying it, which is what it did before handles existed.
const MAX_HELD_BYTES: usize = 96 << 20;

fn animations() -> std::sync::MutexGuard<'static, Option<HashMap<u64, anim::Animation>>> {
    ANIMATIONS.lock().unwrap_or_else(|error| error.into_inner())
}

fn anim_bytes(animation: &anim::Animation) -> usize {
    animation.frames.iter().map(|(pixels, _)| pixels.len()).sum()
}

/// Decodes every frame of a GIF/APNG/WebP animation and keeps it behind a
/// handle, without copying the pixels to the caller yet.
///
/// Returns the handle, or `0` with [`pli_last_error`] set: not an animation,
/// a frame failed, the sequence is over `anim::MAX_FRAMES` / `anim::MAX_BYTES`,
/// or other open animations already hold `MAX_HELD_BYTES`.
///
/// # Safety
/// `src` must point to `len` readable bytes; the handle must be closed with
/// [`pli_anim_close`].
#[no_mangle]
pub unsafe extern "C" fn pli_anim_open(
    src: *const u8,
    len: usize,
    max_width: u32,
    max_height: u32,
) -> u64 {
    if src.is_null() || len == 0 {
        set_last_error("null pointer or empty input");
        return 0;
    }
    let bytes = slice::from_raw_parts(src, len);
    if !anim::is_animated(bytes) {
        set_last_error("not an animated GIF, APNG or WebP");
        return 0;
    }
    let animation = match anim::decode(bytes, max_width, max_height) {
        Ok(animation) => animation,
        Err(error) => {
            set_last_error(&format!("animation decode failed: {error}"));
            return 0;
        }
    };
    let bytes = anim_bytes(&animation);
    let held = HELD_BYTES.fetch_add(bytes, Ordering::AcqRel) + bytes;
    if held > MAX_HELD_BYTES {
        HELD_BYTES.fetch_sub(bytes, Ordering::AcqRel);
        set_last_error(&format!(
            "open animations already hold {} MiB, the limit is {} MiB",
            (held - bytes) >> 20,
            MAX_HELD_BYTES >> 20
        ));
        return 0;
    }
    let handle = NEXT_HANDLE.fetch_add(1, Ordering::AcqRel);
    animations()
        .get_or_insert_with(HashMap::new)
        .insert(handle, animation);
    handle
}

/// Geometry and frame count of an open animation.
///
/// # Safety
/// `out` must point to a writable [`PliAnimInfo`].
#[no_mangle]
pub unsafe extern "C" fn pli_anim_info(handle: u64, out: *mut PliAnimInfo) -> i32 {
    if out.is_null() {
        set_last_error("null output");
        return ERR_ARGS;
    }
    let animations = animations();
    let Some(animation) = animations.as_ref().and_then(|open| open.get(&handle)) else {
        set_last_error("unknown animation handle");
        return ERR_ARGS;
    };
    *out = PliAnimInfo {
        frames: animation.frames.len() as u32,
        width: animation.width,
        height: animation.height,
        stride: animation.width * 4,
    };
    OK
}

/// Delay that follows frame `index`, in milliseconds, or [`ERR_ARGS`].
#[no_mangle]
pub extern "C" fn pli_anim_delay_ms(handle: u64, index: u32) -> i32 {
    let animations = animations();
    let Some(animation) = animations.as_ref().and_then(|open| open.get(&handle)) else {
        set_last_error("unknown animation handle");
        return ERR_ARGS;
    };
    match animation.frames.get(index as usize) {
        Some((_, delay)) => *delay as i32,
        None => {
            set_last_error("frame index out of range");
            ERR_ARGS
        }
    }
}

/// Copies frame `index` into `dst` (tightly packed RGBA8, `stride * height`).
///
/// # Safety
/// `dst` must point to `len` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn pli_anim_frame_into(
    handle: u64,
    index: u32,
    dst: *mut u8,
    len: usize,
) -> i32 {
    if dst.is_null() {
        set_last_error("null destination");
        return ERR_ARGS;
    }
    let animations = animations();
    let Some(animation) = animations.as_ref().and_then(|open| open.get(&handle)) else {
        set_last_error("unknown animation handle");
        return ERR_ARGS;
    };
    let Some((pixels, _)) = animation.frames.get(index as usize) else {
        set_last_error("frame index out of range");
        return ERR_ARGS;
    };
    if len < pixels.len() {
        set_last_error("destination too small");
        return ERR_TOO_SMALL;
    }
    std::ptr::copy_nonoverlapping(pixels.as_ptr(), dst, pixels.len());
    OK
}

/// Closes an animation from [`pli_anim_open`], freeing its frames.
///
/// Closing twice is a no-op, so a Dart finalizer and an explicit `close` can
/// race without either having to win.
#[no_mangle]
pub extern "C" fn pli_anim_close(handle: u64) {
    let removed = animations()
        .get_or_insert_with(HashMap::new)
        .remove(&handle);
    if let Some(animation) = removed {
        HELD_BYTES.fetch_sub(anim_bytes(&animation), Ordering::AcqRel);
    }
}

/// Frees a [`PliAnimation`] from [`pli_anim_decode`].
///
/// # Safety
/// `animation` must come from [`pli_anim_decode`] and be freed once.
#[no_mangle]
pub unsafe extern "C" fn pli_anim_free(animation: *mut PliAnimation) {
    if animation.is_null() {
        return;
    }
    let animation = Box::from_raw(animation);
    if !animation.data.is_null() {
        drop(Vec::from_raw_parts(
            animation.data,
            animation.len,
            animation.len,
        ));
    }
}

/// Frees a [`PliImage`] from [`pli_decode_alloc`].
///
/// # Safety
/// `image` must come from [`pli_decode_alloc`] and be freed once.
#[no_mangle]
pub unsafe extern "C" fn pli_image_free(image: *mut PliImage) {
    if image.is_null() {
        return;
    }
    let image = Box::from_raw(image);
    if !image.data.is_null() {
        drop(Vec::from_raw_parts(image.data, image.len, image.len));
    }
}

/// The last error message of the calling thread (never null, may be empty).
#[no_mangle]
pub extern "C" fn pli_last_error() -> *const c_char {
    LAST_ERROR.with(|slot| slot.borrow().as_ptr())
}

/// A build marker the Dart side logs once, to be sure which library it bound.
#[no_mangle]
pub extern "C" fn pli_version() -> *const c_char {
    static VERSION: &CStr = c"live_image_codec/0.1.0 (decode-only, rayon)";
    VERSION.as_ptr()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn png(width: u32, height: u32, color: [u8; 4]) -> Vec<u8> {
        let mut bytes = Vec::new();
        {
            let mut encoder = png::Encoder::new(&mut bytes, width, height);
            encoder.set_color(png::ColorType::Rgba);
            encoder.set_depth(png::BitDepth::Eight);
            let mut writer = encoder.write_header().unwrap();
            let data: Vec<u8> = color
                .iter()
                .copied()
                .cycle()
                .take((width * height * 4) as usize)
                .collect();
            writer.write_image_data(&data).unwrap();
        }
        bytes
    }

    #[test]
    fn decodes_at_the_original_size() {
        let bytes = png(4, 3, [10, 20, 30, 255]);
        let mut out = vec![0u8; 4 * 3 * 4];
        let info = decode_into(&bytes, &mut out, 0).unwrap();
        assert_eq!((info.width, info.height, info.stride), (4, 3, 16));
        assert_eq!(&out[..4], &[10, 20, 30, 255]);
    }

    #[test]
    fn shrinks_to_the_longest_side() {
        let bytes = png(400, 200, [200, 100, 50, 255]);
        let mut out = vec![0u8; 100 * 50 * 4];
        let info = decode_into(&bytes, &mut out, 100).unwrap();
        assert_eq!((info.width, info.height), (100, 50));
        assert_eq!(
            &out[..4],
            &[200, 100, 50, 255],
            "a flat picture stays flat under a box filter"
        );
    }

    #[test]
    fn refuses_a_small_buffer() {
        let bytes = png(8, 8, [0, 0, 0, 255]);
        let mut out = vec![0u8; 16];
        assert!(matches!(
            decode_into(&bytes, &mut out, 0),
            Err(Error::TooSmall {
                needed: 256,
                got: 16
            })
        ));
    }

    #[test]
    fn decodes_bmp_through_oxideav() {
        // testdata/tiny_8x4.bmp: 8x4 24 bpp, left half red, right half blue.
        let bytes = include_bytes!("../testdata/tiny_8x4.bmp");
        assert!(bmp::is_bmp(bytes));
        assert_eq!(native_dims(bytes).unwrap(), (8, 4));
        let mut out = vec![0u8; 8 * 4 * 4];
        let info = decode_into(bytes, &mut out, 0).unwrap();
        assert_eq!((info.width, info.height), (8, 4));
        // Top-left is red, top-right is blue, and BGR arrived in RGB order.
        assert_eq!(&out[..4], &[255, 0, 0, 255]);
        assert_eq!(&out[7 * 4..7 * 4 + 4], &[0, 0, 255, 255]);
        // Half size goes through the shared resizer.
        let mut small = vec![0u8; 4 * 2 * 4];
        let info = decode_into(bytes, &mut small, 4).unwrap();
        assert_eq!((info.width, info.height), (4, 2));
    }

    #[test]
    fn decodes_webp_through_wpd() {
        // 4x4 lossless WebP: a 10/20/30 field with a red first row.
        const WEBP: &[u8] = &[
            82, 73, 70, 70, 34, 0, 0, 0, 87, 69, 66, 80, 86, 80, 56, 76, 21, 0, 0, 0, 47, 3, 192,
            0, 0, 15, 48, 20, 95, 248, 31, 143, 249, 15, 45, 204, 67, 68, 255, 195, 1, 0,
        ];
        assert!(webp::is_webp(WEBP));
        let mut out = vec![0u8; 4 * 4 * 4];
        let info = decode_into(WEBP, &mut out, 0).unwrap();
        assert_eq!((info.width, info.height), (4, 4));
        assert_eq!(&out[..4], &[255, 0, 0, 255]);
        assert_eq!(&out[4 * 4..4 * 4 + 4], &[10, 20, 30, 255]);
        // And at half size, through wpd's scaler.
        let mut small = vec![0u8; 2 * 2 * 4];
        let info = decode_into(WEBP, &mut small, 2).unwrap();
        assert_eq!((info.width, info.height), (2, 2));
    }

    /// 8×4 SVG (196 bytes): left half red, right half blue, no text.
    #[cfg(feature = "svg")]
    const SVG: &[u8] = include_bytes!("../testdata/tiny_8x4.svg");

    #[cfg(feature = "svg")]
    #[test]
    fn renders_svg_through_resvg() {
        assert!(svg::is_svg(SVG));
        assert_eq!(probe(SVG).unwrap(), (8, 4));
        let mut out = vec![0u8; 8 * 4 * 4];
        let info = decode_into(SVG, &mut out, 0).unwrap();
        assert_eq!((info.width, info.height, info.stride), (8, 4, 32));
        assert_eq!(&out[..4], &[255, 0, 0, 255]);
        assert_eq!(&out[7 * 4..7 * 4 + 4], &[0, 0, 255, 255]);
        // A vector resize is a re-render at the target size, not a resample:
        // halving is still exact, and nothing outside the shapes is opaque.
        let mut small = vec![0u8; 4 * 2 * 4];
        let info = decode_into(SVG, &mut small, 4).unwrap();
        assert_eq!((info.width, info.height), (4, 2));
        assert_eq!(&small[..4], &[255, 0, 0, 255]);
        // The caller's buffer arrives dirty; the untouched area must be cleared.
        let mut dirty = vec![0xABu8; 8 * 4 * 4];
        decode_into(SVG, &mut dirty, 0).unwrap();
        assert_eq!(&dirty[..4], &[255, 0, 0, 255]);
    }

    /// 8×4 lossless JPEG XL (bare codestream, `pillow-jxl`): left half red,
    /// right half blue, no alpha, so it takes the straight-into-`dst` path.
    #[cfg(feature = "jxl")]
    const JXL: &[u8] = include_bytes!("../testdata/tiny_8x4.jxl");

    #[cfg(feature = "jxl")]
    #[test]
    fn decodes_jxl_through_zenjxl() {
        assert!(jxl::is_jxl(JXL));
        assert_eq!(probe(JXL).unwrap(), (8, 4));
        let mut out = vec![0u8; 8 * 4 * 4];
        let info = decode_into(JXL, &mut out, 0).unwrap();
        assert_eq!((info.width, info.height, info.stride), (8, 4, 32));
        // Lossless and colour without extra channels: written in place.
        assert_eq!(&out[..4], &[255, 0, 0, 255]);
        assert_eq!(&out[7 * 4..7 * 4 + 4], &[0, 0, 255, 255]);
        assert_eq!(&out[out.len() - 4..], &[0, 0, 255, 255]);
        // Half size goes through the shared resizer.
        let mut small = vec![0u8; 4 * 2 * 4];
        let info = decode_into(JXL, &mut small, 4).unwrap();
        assert_eq!((info.width, info.height), (4, 2));
        assert_eq!(&small[..4], &[255, 0, 0, 255]);
    }

    /// 8×8 AVIF, `--lossless -y 444` (see `testdata/`), red with a blue corner.
    #[cfg(feature = "avif")]
    const AVIF: &[u8] = include_bytes!("../testdata/tiny_8x8.avif");

    #[cfg(feature = "avif")]
    #[test]
    fn decodes_avif() {
        assert!(avif::is_avif(AVIF));
        assert_eq!(probe(AVIF).unwrap(), (8, 8));
        let mut out = vec![0u8; 8 * 8 * 4];
        let info = decode_into(AVIF, &mut out, 0).unwrap();
        assert_eq!((info.width, info.height, info.stride), (8, 8, 32));
        // Lossless, so both the blue top-left pixel and the red field are exact.
        assert_eq!(&out[..4], &[0, 0, 255, 255]);
        assert_eq!(&out[4..8], &[255, 0, 0, 255]);
        assert_eq!(&out[out.len() - 4..], &[255, 0, 0, 255]);
        // Downscaled through the shared row writer.
        let mut small = vec![0u8; 4 * 4 * 4];
        let info = decode_into(AVIF, &mut small, 4).unwrap();
        assert_eq!((info.width, info.height), (4, 4));
    }

    /// A 64×48 RGB gradient, encoded at quality 92 (4:2:0), as JPEG bytes.
    fn jpeg(width: u32, height: u32) -> Vec<u8> {
        let mut rgb = Vec::with_capacity((width * height * 3) as usize);
        for y in 0..height {
            for x in 0..width {
                rgb.extend_from_slice(&[
                    (x * 255 / width.max(1)) as u8,
                    (y * 255 / height.max(1)) as u8,
                    ((x + y) * 127 / (width + height).max(1)) as u8,
                ]);
            }
        }
        libjpeg_turbo_rs::compress(
            &rgb,
            width as usize,
            height as usize,
            libjpeg_turbo_rs::PixelFormat::Rgb,
            92,
            libjpeg_turbo_rs::Subsampling::S420,
        )
        .unwrap()
    }

    #[test]
    fn decodes_jpeg_through_libjpeg_turbo() {
        let bytes = jpeg(64, 48);
        assert!(jpeg::is_jpeg(&bytes));
        assert_eq!(probe(&bytes).unwrap(), (64, 48));
        let mut out = vec![0u8; 64 * 48 * 4];
        let info = decode_into(&bytes, &mut out, 0).unwrap();
        assert_eq!((info.width, info.height, info.stride), (64, 48, 256));
        // Lossy, so compare against the source gradient with a tolerance.
        for (x, y) in [(0u32, 0u32), (32, 24), (63, 47)] {
            let at = ((y * 64 + x) * 4) as usize;
            let expected = [
                (x * 255 / 64) as i32,
                (y * 255 / 48) as i32,
                ((x + y) * 127 / (64 + 48)) as i32,
            ];
            for channel in 0..3 {
                let got = out[at + channel] as i32;
                assert!(
                    (got - expected[channel]).abs() <= 16,
                    "{x}x{y} channel {channel}: {got} vs {}",
                    expected[channel]
                );
            }
            assert_eq!(out[at + 3], 255);
        }
    }

    #[test]
    fn scales_jpeg_with_the_dct_not_a_box_filter() {
        let bytes = jpeg(64, 48);
        // 16 px wide is 1/4 of 64: an exact scaling factor, so the decoder
        // itself writes the target and no box filter runs.
        let mut out = vec![0u8; 16 * 12 * 4];
        let info = decode_into(&bytes, &mut out, 16).unwrap();
        assert_eq!((info.width, info.height), (16, 12));
        assert!(
            out[0] < 20 && out[1] < 20 && out[2] < 20,
            "top-left stays dark, got {:?}",
            &out[..4]
        );
        // 24 px is 3/8 × 64 = 24 exactly, also a decoder-side scale.
        let mut out = vec![0u8; 24 * 18 * 4];
        let info = decode_into(&bytes, &mut out, 24).unwrap();
        assert_eq!((info.width, info.height), (24, 18));
        // 40 px is 5/8 of 64: 5/8 is not a downscale factor we pick, and 1/2
        // (32) would be too small, so this decodes at 1/1 and box-filters to
        // exactly 40 × 30.
        let mut out = vec![0u8; 40 * 30 * 4];
        let info = decode_into(&bytes, &mut out, 40).unwrap();
        assert_eq!((info.width, info.height), (40, 30));
    }

    #[test]
    fn decodes_every_gif_frame_at_the_target_size() {
        // testdata/anim_4x4.gif: 4x4, red for 40 ms then blue for 90 ms.
        let bytes = include_bytes!("../testdata/anim_4x4.gif");
        assert!(anim::is_animated(bytes));
        let animation = anim::decode(bytes, 2, 2).unwrap();
        assert_eq!((animation.width, animation.height), (2, 2));
        assert_eq!(animation.frames.len(), 2);
        let (first, first_delay) = &animation.frames[0];
        assert_eq!(&first[..4], &[255, 0, 0, 255], "frame 0 is the red one");
        assert_eq!(*first_delay, 40);
        let (second, second_delay) = &animation.frames[1];
        assert_eq!(&second[..4], &[0, 0, 255, 255], "frame 1 is the blue one");
        assert_eq!(*second_delay, 90);
        assert_eq!(first.len(), 2 * 2 * 4);
    }

    #[test]
    fn decodes_every_apng_frame_at_the_target_size() {
        // testdata/anim_4x4.png: 4x4 APNG, green for 50 ms then white.
        let bytes = include_bytes!("../testdata/anim_4x4.png");
        assert!(anim::is_animated(bytes));
        let animation = anim::decode(bytes, 0, 0).unwrap();
        assert_eq!(animation.frames.len(), 2);
        assert_eq!(&animation.frames[0].0[..4], &[0, 255, 0, 255]);
        assert_eq!(animation.frames[0].1, 50);
        assert_eq!(&animation.frames[1].0[..4], &[255, 255, 255, 255]);
        assert_eq!(animation.frames[1].1, 120);
    }

    #[test]
    fn decodes_every_animated_webp_frame() {
        // testdata/anim_4x4.webp: 4x4 lossless, red for 40 ms then half-blue for 90 ms;
        let bytes = include_bytes!("../testdata/anim_4x4.webp");
        assert!(anim::is_animated(bytes));
        let animation = anim::decode(bytes, 0, 0).unwrap();
        assert_eq!((animation.width, animation.height), (4, 4));
        assert_eq!(animation.frames.len(), 2);
        assert_eq!(&animation.frames[0].0[..4], &[255, 0, 0, 255]);
        assert_eq!(animation.frames[0].1, 40);
        assert_eq!(&animation.frames[1].0[..4], &[0, 0, 255, 128]);
        assert_eq!(animation.frames[1].1, 90);
        // Same box rule as the still path: 4x4 into 2x2 is a halving.
        let scaled = anim::decode(bytes, 2, 2).unwrap();
        assert_eq!((scaled.width, scaled.height), (2, 2));
        assert_eq!(scaled.frames[0].0.len(), 2 * 2 * 4);
    }

    #[test]
    fn a_still_webp_is_not_an_animation() {
        let bytes = png(4, 4, [0, 0, 0, 255]);
        assert!(!anim::is_animated(&bytes));
        assert!(anim::decode(&bytes, 0, 0).is_err());
    }

    #[test]
    fn a_handle_lends_out_one_frame_at_a_time() {
        let bytes = include_bytes!("../testdata/anim_4x4.webp");
        let handle = unsafe { pli_anim_open(bytes.as_ptr(), bytes.len(), 0, 0) };
        assert_ne!(handle, 0);
        let mut info = PliAnimInfo::default();
        assert_eq!(unsafe { pli_anim_info(handle, &mut info) }, OK);
        assert_eq!(info.frames, 2);
        assert_eq!((info.width, info.height, info.stride), (4, 4, 16));
        assert_eq!(pli_anim_delay_ms(handle, 0), 40);
        assert_eq!(pli_anim_delay_ms(handle, 1), 90);
        assert_eq!(pli_anim_delay_ms(handle, 2), ERR_ARGS);

        // Frame 1 is the half-blue one: the handle hands out the frame asked
        // for, not the first one, and leaves the sequence open for frame 0.
        let mut frame = vec![0u8; info.stride as usize * info.height as usize];
        assert_eq!(
            unsafe { pli_anim_frame_into(handle, 1, frame.as_mut_ptr(), frame.len()) },
            OK
        );
        assert_eq!(&frame[..4], &[0, 0, 255, 128]);
        let mut first = vec![0u8; frame.len()];
        assert_eq!(
            unsafe { pli_anim_frame_into(handle, 0, first.as_mut_ptr(), first.len()) },
            OK
        );
        assert_eq!(&first[..4], &[255, 0, 0, 255]);

        // A short destination is refused rather than overrunning.
        assert_eq!(
            unsafe { pli_anim_frame_into(handle, 0, frame.as_mut_ptr(), 4) },
            ERR_TOO_SMALL
        );

        pli_anim_close(handle);
        pli_anim_close(handle);
        assert_eq!(unsafe { pli_anim_info(handle, &mut info) }, ERR_ARGS);
    }

    #[test]
    fn a_gif_can_be_held_by_a_handle() {
        let bytes = include_bytes!("../testdata/anim_4x4.gif");
        let handle = unsafe { pli_anim_open(bytes.as_ptr(), bytes.len(), 2, 2) };
        assert_ne!(handle, 0);
        let mut info = PliAnimInfo::default();
        assert_eq!(unsafe { pli_anim_info(handle, &mut info) }, OK);
        assert_eq!((info.width, info.height), (2, 2));
        assert!(info.frames >= 2);
        pli_anim_close(handle);
    }

    #[test]
    fn a_still_is_refused_by_the_handle_entry_point() {
        let bytes = png(4, 4, [0, 0, 0, 255]);
        assert_eq!(unsafe { pli_anim_open(bytes.as_ptr(), bytes.len(), 0, 0) }, 0);
    }

    #[test]
    fn reports_garbage() {
        assert!(probe(b"not an image").is_err());
    }
}
