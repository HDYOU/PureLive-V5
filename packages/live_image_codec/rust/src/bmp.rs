//! BMP through `oxideav-bmp`, a pure-Rust decoder.
//!
//! What this buys over `image`'s BMP reader:
//!
//! * **The file's native layout.** `image` always materialises an
//!   `RgbaImage`, so a 24 bpp bitmap pays a full RGB→RGBA expansion into a
//!   fresh buffer; here the decoder hands back tightly packed BGR / BGRA rows
//!   and we swizzle them straight into the caller's buffer, four pixels at a
//!   time.
//! * **Every header generation and compression.** OS/2 `BITMAPCOREHEADER`
//!   through `BITMAPV5HEADER`, 1/2/4/8 bpp `BI_RGB` + `BI_RLE4`/`BI_RLE8`,
//!   16 bpp 5-5-5 and 5-6-5, arbitrary `BI_BITFIELDS` masks, bottom-up and
//!   top-down rows.
//!
//! BMP is uncompressed, so decoding it is a memory-bandwidth problem: the
//! interesting part is doing the byte shuffle once, in parallel, without an
//! intermediate RGBA copy.

use oxideav_bmp::{BmpImage, PixelFormat};
use rayon::prelude::*;

use crate::sample::{self, Pixels};

/// True for a BMP stream (`BM` file header, or `BA`/`CI`/`CP`/`IC`/`PT`).
pub(crate) fn is_bmp(bytes: &[u8]) -> bool {
    oxideav_bmp::probe(bytes)
}

/// Width and height from the header, without decoding pixels.
pub(crate) fn dimensions(bytes: &[u8]) -> Result<(u32, u32), String> {
    oxideav_bmp::info(bytes)
        .map(|info| (info.width, info.height))
        .map_err(|error| format!("bmp: {error}"))
}

/// Decodes `bytes` and samples it into `dst` at `dw × dh`.
pub(crate) fn decode_into(
    bytes: &[u8],
    dst: &mut [u8],
    dw: u32,
    dh: u32,
    native: (u32, u32),
) -> Result<(), String> {
    let image = oxideav_bmp::decode(bytes).map_err(|error| format!("bmp: {error}"))?;
    let (sw, sh) = (image.width, image.height);
    if (sw, sh) != native {
        return Err(format!(
            "bmp: header says {native:?}, decoder read {sw}x{sh}"
        ));
    }
    let stride = dw as usize * 4;
    let needed = stride * dh as usize;
    if dst.len() < needed {
        return Err(format!("bmp: need {needed} bytes, got {}", dst.len()));
    }

    // Native size and a layout we can swizzle: write straight into `dst`.
    if (dw, dh) == (sw, sh) && write_direct(&image, dst, stride) {
        return Ok(());
    }

    // Anything else (a scaled BMP, a palette, a packed 16-bit layout) goes
    // through one RGBA8 buffer and the shared resizer.
    let rgba = image.to_rgba8();
    sample::write_pixels(&Pixels::Rgba8(&rgba), sw, sh, dst, dw, dh, stride);
    Ok(())
}

/// Writes a native-size picture into `dst`, or returns `false` when the layout
/// needs the generic path.
fn write_direct(image: &BmpImage, dst: &mut [u8], stride: usize) -> bool {
    let Some(plane) = image.planes.first() else {
        return false;
    };
    let (width, height) = (image.width as usize, image.height as usize);
    let row_bytes = width * 4;
    match image.format {
        // Already RGBA in memory: a row copy.
        PixelFormat::Rgba => {
            if plane.stride < width * 4 || plane.data.len() < plane.stride * height {
                return false;
            }
            dst.par_chunks_mut(stride)
                .take(height)
                .enumerate()
                .for_each(|(y, row)| {
                    let from = y * plane.stride;
                    row[..row_bytes].copy_from_slice(&plane.data[from..from + row_bytes]);
                });
            true
        }
        // Packed RGB: the shared row writer expands three channels to four.
        PixelFormat::Rgb24 => {
            if plane.stride < width * 3 || plane.data.len() < plane.stride * height {
                return false;
            }
            if plane.stride != width * 3 {
                return false;
            }
            sample::write_pixels(
                &Pixels::Rgb8(&plane.data[..width * 3 * height]),
                width as u32,
                height as u32,
                dst,
                width as u32,
                height as u32,
                stride,
            );
            true
        }
        // BMP's own byte orders: swap red and blue on the way out.
        PixelFormat::Bgra => {
            if plane.stride < width * 4 || plane.data.len() < plane.stride * height {
                return false;
            }
            dst.par_chunks_mut(stride)
                .take(height)
                .enumerate()
                .for_each(|(y, row)| {
                    let from = y * plane.stride;
                    swizzle_bgra(&plane.data[from..from + row_bytes], &mut row[..row_bytes]);
                });
            true
        }
        PixelFormat::Bgr24 => {
            if plane.stride < width * 3 || plane.data.len() < plane.stride * height {
                return false;
            }
            dst.par_chunks_mut(stride)
                .take(height)
                .enumerate()
                .for_each(|(y, row)| {
                    let from = y * plane.stride;
                    swizzle_bgr(&plane.data[from..from + width * 3], &mut row[..row_bytes]);
                });
            true
        }
        _ => false,
    }
}

/// `BGR(A)` → `RGBA`, four pixels at a time so the copies land in vector
/// registers instead of one byte at a time.
fn swizzle_bgra(src: &[u8], dst: &mut [u8]) {
    let mut index = 0;
    while index + 4 <= src.len() / 4 {
        let base = index * 4;
        let bytes = &src[base..base + 16];
        for pixel in 0..4 {
            let from = pixel * 4;
            let to = base + from;
            dst[to] = bytes[from + 2];
            dst[to + 1] = bytes[from + 1];
            dst[to + 2] = bytes[from];
            dst[to + 3] = bytes[from + 3];
        }
        index += 4;
    }
    for pixel in index..src.len() / 4 {
        let from = pixel * 4;
        let to = from;
        dst[to] = src[from + 2];
        dst[to + 1] = src[from + 1];
        dst[to + 2] = src[from];
        dst[to + 3] = src[from + 3];
    }
}

/// `BGR` → `RGBA` (alpha opaque), four pixels at a time.
fn swizzle_bgr(src: &[u8], dst: &mut [u8]) {
    let pixels = src.len() / 3;
    let mut index = 0;
    while index + 4 <= pixels {
        let bytes = &src[index * 3..index * 3 + 12];
        for pixel in 0..4 {
            let from = pixel * 3;
            let to = (index + pixel) * 4;
            dst[to] = bytes[from + 2];
            dst[to + 1] = bytes[from + 1];
            dst[to + 2] = bytes[from];
            dst[to + 3] = 255;
        }
        index += 4;
    }
    for pixel in index..pixels {
        let from = pixel * 3;
        let to = pixel * 4;
        dst[to] = src[from + 2];
        dst[to + 1] = src[from + 1];
        dst[to + 2] = src[from];
        dst[to + 3] = 255;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn swizzles_bgr_and_bgra() {
        let mut rgba = [0u8; 8];
        swizzle_bgr(&[1, 2, 3, 4, 5, 6], &mut rgba);
        assert_eq!(rgba, [3, 2, 1, 255, 6, 5, 4, 255]);

        let mut with_alpha = [0u8; 8];
        swizzle_bgra(&[1, 2, 3, 4, 5, 6, 7, 8], &mut with_alpha);
        assert_eq!(with_alpha, [3, 2, 1, 4, 7, 6, 5, 8]);
    }
}
