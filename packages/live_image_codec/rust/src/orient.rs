//! EXIF orientation.
//!
//! Phone cameras store landscape pixels and an orientation tag; a viewer that
//! ignores the tag shows the picture on its side. JPEG is the format that
//! carries it in practice (and `libjpeg-turbo-rs` reads the tag from APP1
//! without decoding pixels), so that is where we apply it.
//!
//! The tag is honoured by swapping the reported size ([`swap`]) and rotating
//! the decoded pixels ([`apply`]); everything else in the library keeps working
//! in display space and never needs to know.

use rayon::prelude::*;

/// The EXIF orientation of `bytes` (1-8), or 1 when there is none.
pub(crate) fn of(bytes: &[u8]) -> u8 {
    if !crate::jpeg::is_jpeg(bytes) {
        return 1;
    }
    match libjpeg_turbo_rs::probe(bytes) {
        Ok(info) => info.exif_orientation.unwrap_or(1).clamp(1, 8),
        Err(_) => 1,
    }
}

/// True when the orientation turns the picture a quarter turn, so the stored
/// width and height are the display height and width.
pub(crate) const fn swaps(orientation: u8) -> bool {
    matches!(orientation, 5..=8)
}

/// `width × height` as displayed.
pub(crate) const fn swap(orientation: u8, width: u32, height: u32) -> (u32, u32) {
    if swaps(orientation) {
        (height, width)
    } else {
        (width, height)
    }
}

/// Reads a `sw × sh` RGBA8 picture and writes it into `dst` as displayed at
/// `dw × dh` (which is `(sh, sw)` when the orientation turns the picture).
#[allow(clippy::too_many_arguments)] // every one is a dimension or a buffer
pub(crate) fn apply(
    src: &[u8],
    sw: u32,
    sh: u32,
    dst: &mut [u8],
    dw: u32,
    dh: u32,
    stride: usize,
    orientation: u8,
) {
    let row_bytes = dw as usize * 4;
    let src_stride = sw as usize * 4;
    dst.par_chunks_mut(stride)
        .take(dh as usize)
        .enumerate()
        .for_each(|(y, row)| {
            let y = y as u32;
            let to = &mut row[..row_bytes];
            if orientation == 1 {
                let from = y as usize * src_stride;
                to.copy_from_slice(&src[from..from + row_bytes]);
                return;
            }
            for (x, pixel) in to.as_chunks_mut::<4>().0.iter_mut().enumerate() {
                let (sx, sy) = source_of(x as u32, y, sw, sh, orientation);
                let index = sy as usize * src_stride + sx as usize * 4;
                pixel.copy_from_slice(&src[index..index + 4]);
            }
        });
}

/// Which stored pixel lands at display position `(x, y)`.
#[inline]
fn source_of(x: u32, y: u32, sw: u32, sh: u32, orientation: u8) -> (u32, u32) {
    let (w, h) = (sw - 1, sh - 1);
    match orientation {
        2 => (w - x, y),     // mirrored horizontally
        3 => (w - x, h - y), // upside down
        4 => (x, h - y),     // mirrored vertically
        5 => (y, x),         // transposed
        6 => (y, h - x),     // 90° clockwise
        7 => (w - y, h - x), // transversed
        8 => (w - y, x),     // 90° counter-clockwise
        _ => (x, y),
    }
}
