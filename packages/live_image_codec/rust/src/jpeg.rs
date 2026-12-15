//! JPEG through `libjpeg-turbo-rs`, the pure-Rust port of libjpeg-turbo.
//!
//! What this buys over `zune-jpeg`:
//!
//! * **Reduced IDCT.** libjpeg-turbo can run the inverse DCT at 1/2, 3/8,
//!   1/4 or 1/8 size, so a 1920 × 1080 cover decoded for a 720 px card does
//!   a quarter of the IDCT work instead of decoding every block and then
//!   throwing 7/8 of the pixels away. Skia does the same thing, which is why
//!   it was 3× faster on the cover path.
//! * **Decode into our buffer.** `decode_image_into` writes RGB/RGBA into the
//!   caller's slice, so the scaled intermediate is a reused thread-local
//!   buffer, and a decode whose scaled size already equals the target writes
//!   straight into the destination.
//!
//! Everything else (colour conversion, upsampling, entropy decoding) stays
//! inside the crate; we only pick the scale and sample the result down to the
//! exact requested size.

use std::cell::RefCell;

use libjpeg_turbo_rs::{Decoder, PixelFormat, ScalingFactor};

use crate::sample::{self, Pixels};

thread_local! {
    /// Reused staging buffer for scaled decodes (grows, never shrinks).
    static SCRATCH: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

/// True for a JPEG stream (`SOI` followed by another marker).
pub(crate) fn is_jpeg(bytes: &[u8]) -> bool {
    bytes.len() >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF
}

/// Width and height from the SOF marker, without decoding pixels.
pub(crate) fn dimensions(bytes: &[u8]) -> Result<(u32, u32), String> {
    libjpeg_turbo_rs::probe(bytes)
        .map(|info| (info.width as u32, info.height as u32))
        .map_err(|error| format!("jpeg: {error}"))
}

/// Component count (1 grey, 3 YCbCr/RGB, 4 CMYK/YCCK), from the SOF marker.
pub(crate) fn components(bytes: &[u8]) -> Option<usize> {
    libjpeg_turbo_rs::probe(bytes)
        .ok()
        .map(|info| info.components)
}

/// The smallest DCT scale that still covers `dw × dh`.
///
/// Only downscaling factors are considered: enlarging during decode would
/// mean decoding more blocks than the source has.
fn scale_for(sw: u32, sh: u32, dw: u32, dh: u32) -> ScalingFactor {
    let identity = ScalingFactor::try_new(1, 1).expect("1/1 is a supported scale");
    if dw >= sw || dh >= sh {
        return identity;
    }
    let mut chosen = identity;
    // Ascending denominators: keep the last factor that still covers the target.
    for (num, denom) in [(1, 2), (3, 8), (1, 4), (1, 8)] {
        let factor = ScalingFactor::try_new(num, denom).expect("listed in SUPPORTED");
        if factor.scale_dim(sw as usize) as u32 >= dw && factor.scale_dim(sh as usize) as u32 >= dh
        {
            chosen = factor;
        }
    }
    chosen
}

/// Decodes `bytes` and samples it into `dst` at `dw × dh`.
pub(crate) fn decode_into(
    bytes: &[u8],
    dst: &mut [u8],
    dw: u32,
    dh: u32,
    native: (u32, u32),
) -> Result<(), String> {
    let (sw, sh) = native;
    let mut decoder = Decoder::new(bytes).map_err(|error| format!("jpeg: {error}"))?;
    decoder.set_output_format(PixelFormat::Rgba);
    let scale = scale_for(sw, sh, dw, dh);
    decoder.set_scale(scale);
    let scaled = (
        scale.scale_dim(sw as usize) as u32,
        scale.scale_dim(sh as usize) as u32,
    );
    let stride = dw as usize * 4;
    let needed = stride * dh as usize;
    if dst.len() < needed {
        return Err(format!("jpeg: need {needed} bytes, got {}", dst.len()));
    }

    // Exact size after the DCT scale: the decoder writes into `dst` directly.
    if scaled == (dw, dh) {
        decoder
            .decode_image_into(&mut dst[..needed])
            .map_err(|error| format!("jpeg: {error}"))?;
        return Ok(());
    }

    // Otherwise stage the scaled picture, then box-filter it down the rest of
    // the way (720 px from a 1/2 decode of 1920 px is a 1.33× finish).
    let staged = scaled.0 as usize * 4 * scaled.1 as usize;
    SCRATCH.with(|cell| {
        let mut scratch = cell.borrow_mut();
        if scratch.len() < staged {
            scratch.resize(staged, 0);
        }
        let info = decoder
            .decode_image_into(&mut scratch[..staged])
            .map_err(|error| format!("jpeg: {error}"))?;
        let (wrote_w, wrote_h) = (info.width as u32, info.height as u32);
        if (wrote_w, wrote_h) != scaled {
            return Err(format!(
                "jpeg: asked for {scaled:?}, decoder produced {wrote_w}x{wrote_h}"
            ));
        }
        sample::write_pixels(
            &Pixels::Rgba8(&scratch[..staged]),
            wrote_w,
            wrote_h,
            dst,
            dw,
            dh,
            stride,
        );
        Ok(())
    })
}
