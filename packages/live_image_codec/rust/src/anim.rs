//! Animated containers: every frame of a GIF or an APNG.
//!
//! The still path decodes one picture at a time; an animated one needs the
//! whole sequence *and* its timing, which is why it gets its own entry point:
//! re-parsing the container per frame would make a 24-frame emoticon do
//! 24 × 24 frame decodes.
//!
//! Both `image` decoders hand back **canvas-sized, already composited** frames
//! (the GIF one keeps the canvas and applies each frame's disposal method), so
//! a frame only has to be resampled to the target box and copied out.
//!
//! Animated WebP goes through `wpd` like the still path does: its
//! `Animation::Composited` mode hands back the whole canvas per frame (blend
//! and disposal already applied) and writes it straight into the frame buffer,
//! so WebP keeps the fastest decoder and gains frames at the same time.

use std::io::Cursor;

use image::codecs::gif::GifDecoder;
use image::codecs::png::PngDecoder;
use image::{AnimationDecoder, DynamicImage, ImageDecoder};
use wpd::api::{Animation as WpdAnimation, Decoder as WpdDecoder, Format, Options};

use crate::sample;

/// Frames one call may return. An emoticon is 5–40; a 256-frame "animation"
/// is a video, and refusing it keeps one picture from owning the heap.
pub(crate) const MAX_FRAMES: usize = 256;

/// Bytes one call may return (all frames together).
pub(crate) const MAX_BYTES: usize = 64 << 20;

/// Shortest and longest frame delay actually honoured, in milliseconds.
const MIN_DELAY_MS: u32 = 10;
const MAX_DELAY_MS: u32 = 1000;
/// What a zero delay means: browsers treat "0" as "as fast as sensible".
const ZERO_DELAY_MS: u32 = 100;

/// A decoded animation: every frame at one target size, plus its delay.
pub struct Animation {
    /// Width of one frame in pixels.
    pub width: u32,
    /// Height of one frame in pixels.
    pub height: u32,
    /// Tightly packed RGBA8 per frame, with the delay that follows it.
    pub frames: Vec<(Vec<u8>, u32)>,
}

/// Whether the bytes are a GIF or an APNG.
///
/// A GIF always is (a single-frame GIF is just an animation with one frame).
/// For PNG the `acTL` chunk has to come before the first `IDAT`; both markers
/// are searched in the first 64 KiB only, so a JPEG full of noise cannot pass
/// for an animation by accident. For WebP an `ANIM` chunk is required, and a
/// false positive is harmless: `wpd` then hands back one composited frame,
/// which the Dart side shows as a still.
pub(crate) fn is_animated(bytes: &[u8]) -> bool {
    if bytes.starts_with(b"GIF8") {
        return true;
    }
    if crate::webp::is_webp(bytes) {
        return find(bytes, b"ANIM").is_some();
    }
    let head = &bytes[..bytes.len().min(1 << 16)];
    let Some(control) = find(head, b"acTL") else {
        return false;
    };
    match find(head, b"IDAT") {
        Some(data) => control < data,
        None => true,
    }
}

fn find(haystack: &[u8], needle: &[u8; 4]) -> Option<usize> {
    haystack
        .windows(4)
        .position(|window| window == needle.as_slice())
}

/// Decodes every frame into the box `max_width` × `max_height`.
///
/// `max_width`/`max_height` of 0 mean "no limit"; the box follows the same
/// rule as the still path, so an animation and its poster frame land on the
/// same pixels.
pub(crate) fn decode(bytes: &[u8], max_width: u32, max_height: u32) -> Result<Animation, String> {
    if crate::webp::is_webp(bytes) {
        return decode_webp(bytes, max_width, max_height);
    }
    let reader = Cursor::new(bytes);
    let (canvas, decoded): ((u32, u32), Vec<image::Frame>) = if bytes.starts_with(b"GIF8") {
        let decoder = GifDecoder::new(reader).map_err(|error| error.to_string())?;
        let canvas = decoder.dimensions();
        let frames = decoder
            .into_frames()
            .collect_frames()
            .map_err(|error| error.to_string())?;
        (canvas, frames)
    } else {
        let decoder = PngDecoder::new(reader).map_err(|error| error.to_string())?;
        let canvas = decoder.dimensions();
        let apng = decoder.apng().map_err(|error| error.to_string())?;
        let frames = apng
            .into_frames()
            .collect_frames()
            .map_err(|error| error.to_string())?;
        (canvas, frames)
    };

    if decoded.is_empty() {
        return Err("animation has no frames".to_owned());
    }
    if decoded.len() > MAX_FRAMES {
        return Err(format!(
            "animation has {} frames, the limit is {MAX_FRAMES}",
            decoded.len()
        ));
    }
    let (width, height) = fit_box(canvas.0, canvas.1, max_width, max_height);
    let stride = width as usize * 4;
    let frame_bytes = stride * height as usize;
    if decoded.len() * frame_bytes > MAX_BYTES {
        return Err(format!(
            "animation would need {} MiB at {width}x{height}, the limit is {} MiB",
            (decoded.len() * frame_bytes) >> 20,
            MAX_BYTES >> 20
        ));
    }
    let mut frames = Vec::with_capacity(decoded.len());
    for frame in decoded {
        let (numerator, denominator) = frame.delay().numer_denom_ms();
        let delay = numerator.checked_div(denominator).unwrap_or(0);
        let buffer = frame.into_buffer();
        let mut target = vec![0u8; frame_bytes];
        sample::write(
            &DynamicImage::ImageRgba8(buffer),
            &mut target,
            width,
            height,
            stride,
        );
        frames.push((target, clamp_delay(delay)));
    }
    Ok(Animation {
        width,
        height,
        frames,
    })
}

/// Decodes every frame of an animated WebP with `wpd`.
///
/// `wpd` composes in `Animation::Composited` mode: each `next_frame_into`
/// leaves the full canvas in the caller's buffer, blend and disposal already
/// applied, and its rescaler takes the target box, so a 320 px emote is never
/// decoded at 1600 px first. Frames are written into their own `Vec` and never
/// moved, which keeps the whole sequence to one allocation per frame.
fn decode_webp(bytes: &[u8], max_width: u32, max_height: u32) -> Result<Animation, String> {
    let canvas = {
        let mut probe = open_webp(bytes)?;
        let info = probe
            .info()
            .map_err(|error| format!("webp info: {error}"))?;
        (
            info.width.max(0) as u32,
            info.height.max(0) as u32,
            info.frame_count,
        )
    };
    let (canvas_width, canvas_height, declared) = canvas;
    if declared <= 0 {
        return Err("webp animation declares no frames".to_owned());
    }
    if declared as usize > MAX_FRAMES {
        return Err(format!(
            "animation has {declared} frames, the limit is {MAX_FRAMES}"
        ));
    }
    let (width, height) = fit_box(canvas_width, canvas_height, max_width, max_height);
    let stride = width as usize * 4;
    let frame_bytes = stride * height as usize;
    let declared = declared as usize;
    if declared * frame_bytes > MAX_BYTES {
        return Err(format!(
            "animation would need {} MiB at {width}x{height}, the limit is {} MiB",
            (declared * frame_bytes) >> 20,
            MAX_BYTES >> 20
        ));
    }

    let mut decoder = WpdDecoder::new();
    decoder
        .set_format(Format::Rgba)
        .map_err(|error| format!("webp format: {error}"))?;
    decoder
        .set_animation(WpdAnimation::Composited)
        .map_err(|error| format!("webp animation: {error}"))?;
    if (width, height) != (canvas_width, canvas_height) {
        decoder
            .set_options(Options {
                scale: Some((width as i32, height as i32)),
                ..Options::default()
            })
            .map_err(|error| format!("webp scale: {error}"))?;
    }
    decoder
        .open(bytes)
        .map_err(|error| format!("webp: {error}"))?;

    let mut frames = Vec::with_capacity(declared);
    loop {
        if frames.len() == MAX_FRAMES {
            return Err(format!("animation has more than {MAX_FRAMES} frames"));
        }
        let mut buffer = vec![0u8; frame_bytes];
        // The picture borrows `buffer`; the delay is read out and the borrow
        // ends before the buffer is stored, so no frame is ever copied.
        let delay = match decoder
            .next_frame_into(&mut buffer, stride)
            .map_err(|error| format!("webp frame: {error}"))?
        {
            Some(picture) => {
                if picture.width() as u32 != width || picture.height() as u32 != height {
                    return Err(format!(
                        "webp: asked for {width}x{height}, got {}x{}",
                        picture.width(),
                        picture.height()
                    ));
                }
                clamp_delay(picture.duration().max(0) as u32)
            }
            None => break,
        };
        frames.push((buffer, delay));
    }
    if frames.is_empty() {
        return Err("animation has no frames".to_owned());
    }
    Ok(Animation {
        width,
        height,
        frames,
    })
}

/// Opens `bytes` with `wpd` for a header read only.
fn open_webp(bytes: &[u8]) -> Result<WpdDecoder<'_>, String> {
    let mut decoder = WpdDecoder::new();
    decoder
        .set_format(Format::Rgba)
        .map_err(|error| format!("webp format: {error}"))?;
    decoder
        .set_animation(WpdAnimation::Composited)
        .map_err(|error| format!("webp animation: {error}"))?;
    decoder
        .open(bytes)
        .map_err(|error| format!("webp: {error}"))?;
    Ok(decoder)
}

/// Fits `sw × sh` into the `max_width` × `max_height` box, never enlarging;
/// `0` on either side means "no limit there".
pub(crate) fn fit_box(sw: u32, sh: u32, max_width: u32, max_height: u32) -> (u32, u32) {
    if sw == 0 || sh == 0 || (max_width == 0 && max_height == 0) {
        return (sw, sh);
    }
    let mut scale = 1.0f64;
    if max_width > 0 {
        scale = scale.min(max_width as f64 / sw as f64);
    }
    if max_height > 0 {
        scale = scale.min(max_height as f64 / sh as f64);
    }
    if scale >= 1.0 {
        return (sw, sh);
    }
    (
        ((sw as f64 * scale).round() as u32).max(1),
        ((sh as f64 * scale).round() as u32).max(1),
    )
}

fn clamp_delay(delay: u32) -> u32 {
    if delay == 0 {
        return ZERO_DELAY_MS;
    }
    delay.clamp(MIN_DELAY_MS, MAX_DELAY_MS)
}
