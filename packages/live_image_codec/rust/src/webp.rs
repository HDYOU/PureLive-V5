//! WebP, decoded by [`wpd`](https://github.com/halidecx/wpd).
//!
//! `image`'s own WebP decoder (`image-webp`) is roughly three times slower
//! than this one on lossy files and cannot scale while decoding. wpd decodes
//! straight into the caller's RGBA8 buffer, so the WebP path never allocates
//! an intermediate picture, and a cover can be decoded at its final size (the
//! VP8 scaler works on blocks, not on the finished frame).
use wpd::api::{Decoder, Format, Options};

use crate::Error;

/// Whether `bytes` is a RIFF/WEBP container.
pub(crate) fn is_webp(bytes: &[u8]) -> bool {
    bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP"
}

/// Decodes the first frame of `bytes` into `dst` as RGBA8, `width × height`.
/// `native` is the file's own size: asking for it keeps wpd's untransformed
/// path, which can use `dst` as the decoding canvas.
pub(crate) fn decode_into(
    bytes: &[u8],
    dst: &mut [u8],
    width: u32,
    height: u32,
    native: (u32, u32),
) -> Result<(), Error> {
    let stride = width as usize * 4;
    let needed = stride * height as usize;
    if dst.len() < needed {
        return Err(Error::TooSmall {
            needed,
            got: dst.len(),
        });
    }
    let mut decoder = Decoder::new();
    decoder
        .set_format(Format::Rgba)
        .map_err(|error| Error::Decode(format!("webp format: {error}")))?;
    let scaled = Options {
        scale: Some((width as i32, height as i32)),
        ..Options::default()
    };
    if (width, height) != native {
        decoder
            .set_options(scaled)
            .map_err(|error| Error::Decode(format!("webp scale: {error}")))?;
    }
    decoder
        .open(bytes)
        .map_err(|error| Error::Decode(format!("webp: {error}")))?;
    let picture = decoder
        .next_frame_into(&mut dst[..needed], stride)
        .map_err(|error| Error::Decode(format!("webp frame: {error}")))?
        .ok_or_else(|| Error::Decode("webp: no frame".to_owned()))?;
    if picture.width() as u32 != width || picture.height() as u32 != height {
        return Err(Error::Decode(format!(
            "webp: asked for {width}x{height}, got {}x{}",
            picture.width(),
            picture.height()
        )));
    }
    Ok(())
}
