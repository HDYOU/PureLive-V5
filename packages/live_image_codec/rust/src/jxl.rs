//! JPEG XL through `zenjxl-decoder`.
//!
//! The crate is a pure-Rust port of `libjxl` (forked from `jxl-rs`): no C, no
//! `unsafe`, SSE4.2/AVX2/AVX-512/NEON dispatched at runtime, and rayon-parallel
//! group decode when the `threads` feature is on. Decoding only — nothing here
//! encodes.
//!
//! Two paths, in this order:
//!
//! * **Straight into the caller's buffer.** A colour image without extra
//!   channels (no alpha, no spot colours) decoded at its own size is handed the
//!   destination slice as the decoder's output buffer, so the pixels are
//!   rendered where they are wanted and never copied. This is the cover path.
//! * **Through the decoder's own image.** Alpha, grayscale, and any scaled
//!   request go through `decode_with`, and the shared row writer samples into
//!   `dst` (a `memcpy` per row when the size already matches).
//!
//! Orientation needs no work here: `zenjxl-decoder` bakes the container's
//! orientation into the output by default, so `info.size` is the displayed
//! size and the pixels come out upright.

use crate::sample::{self, Pixels};
use zenjxl_decoder::api::{
    states, JxlColorType, JxlDataFormat, JxlDecoder, JxlDecoderOptions, JxlOutputBuffer,
    JxlPixelFormat, ProcessingResult,
};

/// Bare codestream signature (`FF 0A`).
const CODESTREAM: [u8; 2] = [0xFF, 0x0A];

/// Container signature box: `JXL ` + `\r\n\x87\n`.
const CONTAINER: [u8; 12] = [
    0x00, 0x00, 0x00, 0x0C, b'J', b'X', b'L', b' ', 0x0D, 0x0A, 0x87, 0x0A,
];

/// Whether these bytes start like a JPEG XL file.
pub(crate) fn is_jxl(bytes: &[u8]) -> bool {
    bytes.starts_with(&CODESTREAM) || bytes.starts_with(&CONTAINER)
}

/// Displayed size, from the header alone (`read_header` parses the codestream
/// header and the ICC profile, not the pixels).
pub(crate) fn dimensions(bytes: &[u8]) -> Result<(u32, u32), String> {
    let header = zenjxl_decoder::read_header(bytes).map_err(|error| error.to_string())?;
    let (width, height) = header.info.size;
    Ok((width as u32, height as u32))
}

/// Decodes at `dw × dh` (already fitted to `max_dim`) into `dst`.
pub(crate) fn decode_into(
    bytes: &[u8],
    dst: &mut [u8],
    dw: u32,
    dh: u32,
    native: (u32, u32),
) -> Result<(), String> {
    let (sw, sh) = native;
    let stride = dw as usize * 4;
    let needed = stride * dh as usize;
    if dst.len() < needed {
        return Err(format!("buffer too small: {needed} > {}", dst.len()));
    }

    // Straight into `dst`: only for an unscaled colour image whose pixels are
    // exactly RGBA with nothing interleaved after them.
    if (dw, dh) == (sw, sh) && direct(bytes, &mut dst[..needed], dw, dh)? {
        return Ok(());
    }

    // Everything else: decode at native size, then sample into `dst`.
    let image = zenjxl_decoder::decode_with(bytes, JxlDecoderOptions::default())
        .map_err(|error| error.to_string())?;
    let (iw, ih) = (image.width as u32, image.height as u32);
    if (iw, ih) != (sw, sh) {
        // The decoder applies resolution-independent `intrinsic_size` itself;
        // if it ever disagrees with what `probe` promised the caller, the
        // buffer handed in is the wrong size.
        return Err(format!("decoded {iw}x{ih}, header said {sw}x{sh}"));
    }
    let pixels = match image.channels {
        4 => Pixels::Rgba8(&image.data),
        2 => Pixels::LumaA8(&image.data),
        other => return Err(format!("unexpected channel count {other}")),
    };
    sample::write_pixels(&pixels, iw, ih, &mut dst[..needed], dw, dh, stride);
    Ok(())
}

/// Renders into the caller's buffer, returning `false` when this file needs the
/// staging path instead (alpha, spot channels, grayscale).
fn direct(bytes: &[u8], dst: &mut [u8], dw: u32, dh: u32) -> Result<bool, String> {
    let mut input: &[u8] = bytes;
    let decoder = JxlDecoder::<states::Initialized>::new(JxlDecoderOptions::default());
    let mut decoder = match decoder
        .process(&mut input)
        .map_err(|error| error.to_string())?
    {
        ProcessingResult::Complete { result } => result,
        ProcessingResult::NeedsMoreInput { .. } => return Err("truncated header".to_owned()),
    };

    let info = decoder.basic_info().clone();
    if !info.extra_channels.is_empty() || decoder.current_pixel_format().color_type.is_grayscale() {
        return Ok(false);
    }
    if info.size != (dw as usize, dh as usize) {
        return Ok(false);
    }

    decoder.set_pixel_format(JxlPixelFormat {
        color_type: JxlColorType::Rgba,
        color_data_format: Some(JxlDataFormat::U8 { bit_depth: 8 }),
        extra_channel_format: Vec::new(),
    });

    let decoder = match decoder
        .process(&mut input)
        .map_err(|error| error.to_string())?
    {
        ProcessingResult::Complete { result } => result,
        ProcessingResult::NeedsMoreInput { .. } => return Err("truncated frame header".to_owned()),
    };

    let buffer = JxlOutputBuffer::new(dst, dh as usize, dw as usize * 4);
    let mut buffers = [buffer];
    match decoder
        .process(&mut input, &mut buffers)
        .map_err(|error| error.to_string())?
    {
        ProcessingResult::Complete { .. } => Ok(true),
        ProcessingResult::NeedsMoreInput { .. } => Err("truncated codestream".to_owned()),
    }
}
