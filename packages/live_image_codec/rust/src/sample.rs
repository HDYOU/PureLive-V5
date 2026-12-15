//! Turning a decoded picture into RGBA8 rows.
//!
//! Hot loop rules that made this fast (see `BENCHMARK.md`):
//!
//! * the layout is matched **once per row**, never per pixel: no trait
//!   objects, no virtual calls in the inner loop;
//! * an RGBA8 source is a plain `memcpy` per row (SSE2/AVX2 `rep movsb`);
//! * RGB→RGBA expands four pixels at a time through `u32` stores, which LLVM
//!   keeps in vector registers;
//! * rows are independent, so rayon hands one row per worker.
//!
//! Scaling is `fast_image_resize` (AVX2/SSE4.1/NEON convolution kernels), not a
//! hand-written loop: the decode path almost always ends in a 2.7x shrink, and
//! the library's box filter is both faster and free of the per-pixel division
//! this file used to do. The old row sampler survives as the fallback for
//! inputs `fast_image_resize` refuses (zero-sized target, odd stride).
use fast_image_resize as fir;
use image::DynamicImage;
use rayon::prelude::*;

/// A decoded picture's pixels, channel-interleaved, without conversion.
pub(crate) enum Pixels<'a> {
    /// 4 channels.
    Rgba8(&'a [u8]),
    /// 3 channels.
    Rgb8(&'a [u8]),
    /// 1 channel.
    Luma8(&'a [u8]),
    /// 2 channels.
    LumaA8(&'a [u8]),
}

impl Pixels<'_> {
    #[inline]
    fn channels(&self) -> usize {
        match self {
            Self::Rgba8(_) => 4,
            Self::Rgb8(_) => 3,
            Self::Luma8(_) => 1,
            Self::LumaA8(_) => 2,
        }
    }

    /// RGBA of one pixel, for the rare irregular paths.
    #[inline]
    fn rgba_at(&self, x: u32, y: u32, width: u32) -> [u8; 4] {
        let index = (y as usize * width as usize + x as usize) * self.channels();
        match self {
            Self::Rgba8(s) => [s[index], s[index + 1], s[index + 2], s[index + 3]],
            Self::Rgb8(s) => [s[index], s[index + 1], s[index + 2], 255],
            Self::Luma8(s) => {
                let v = s[index];
                [v, v, v, 255]
            }
            Self::LumaA8(s) => {
                let v = s[index];
                [v, v, v, s[index + 1]]
            }
        }
    }
}

/// Writes the whole picture into `dst`, `stride` bytes per row.
pub(crate) fn write(image: &DynamicImage, dst: &mut [u8], width: u32, height: u32, stride: usize) {
    let promoted;
    let pixels = match image {
        DynamicImage::ImageRgba8(buffer) => Pixels::Rgba8(buffer.as_raw()),
        DynamicImage::ImageRgb8(buffer) => Pixels::Rgb8(buffer.as_raw()),
        DynamicImage::ImageLuma8(buffer) => Pixels::Luma8(buffer.as_raw()),
        DynamicImage::ImageLumaA8(buffer) => Pixels::LumaA8(buffer.as_raw()),
        other => {
            // 16-bit and float layouts (HDR, EXR, TIFF): one conversion, then
            // the same fast RGBA8 row writer.
            promoted = other.to_rgba8();
            Pixels::Rgba8(promoted.as_raw())
        }
    };
    write_pixels(
        &pixels,
        image.width(),
        image.height(),
        dst,
        width,
        height,
        stride,
    );
}

/// Writes already-interleaved pixels into `dst`, `stride` bytes per row.
///
/// Split out from [`write`] so decoders that hand back their own buffer
/// (AVIF through `av1oxide`) share the same sampling path instead of
/// round-tripping through a `DynamicImage`.
pub(crate) fn write_pixels(
    pixels: &Pixels<'_>,
    sw: u32,
    sh: u32,
    dst: &mut [u8],
    width: u32,
    height: u32,
    stride: usize,
) {
    if width != sw || height != sh {
        if width <= sw && height <= sh && resize(pixels, sw, sh, dst, width, height, stride) {
            return;
        }
        dst.par_chunks_mut(stride)
            .take(height as usize)
            .enumerate()
            .for_each(|(y, row)| {
                let y = y as u32;
                if width <= sw && height <= sh {
                    shrink_row(pixels, y, row, sw, sh, width, height);
                } else {
                    nearest_row(pixels, y, row, sw, sh, width, height);
                }
            });
        return;
    }
    dst.par_chunks_mut(stride)
        .take(height as usize)
        .enumerate()
        .for_each(|(y, row)| copy_row(pixels, y as u32, row, sw, width));
}

/// Shrinks the whole picture with `fast_image_resize`, in place into `dst`.
///
/// Returns `false` when the library cannot take the input, so the caller falls
/// back to [`shrink_row`].
fn resize(
    pixels: &Pixels<'_>,
    sw: u32,
    sh: u32,
    dst: &mut [u8],
    width: u32,
    height: u32,
    stride: usize,
) -> bool {
    if width == 0 || height == 0 || sw == 0 || sh == 0 {
        return false;
    }
    let row_bytes = width as usize * 4;
    let needed = row_bytes * height as usize;
    if dst.len() < needed {
        return false;
    }
    // Non-RGBA layouts are expanded once into a contiguous buffer; RGBA8 is
    // read where it already is.
    let promoted = match pixels {
        Pixels::Rgba8(_) => None,
        other => {
            let mut buffer = vec![0u8; sw as usize * sh as usize * 4];
            buffer
                .par_chunks_mut(sw as usize * 4)
                .enumerate()
                .for_each(|(y, row)| {
                    copy_row(other, y as u32, row, sw, sw);
                });
            Some(buffer)
        }
    };
    let source: &[u8] = match &promoted {
        Some(buffer) => buffer,
        None => match pixels {
            Pixels::Rgba8(raw) => raw,
            _ => return false,
        },
    };
    if source.len() < sw as usize * sh as usize * 4 {
        return false;
    }
    let Some(src_image) = fir::images::Image::from_slice_u8(
        sw,
        sh,
        // `Resizer` only reads the source; the signature asks for `&mut` to
        // keep one `Image` type for both sides.
        unsafe { std::slice::from_raw_parts_mut(source.as_ptr() as *mut u8, source.len()) },
        fir::PixelType::U8x4,
    )
    .ok() else {
        return false;
    };
    let options =
        fir::ResizeOptions::new().resize_alg(fir::ResizeAlg::Convolution(fir::FilterType::Box));
    let mut resizer = fir::Resizer::new();
    if stride == row_bytes {
        let Some(mut dst_image) = fir::images::Image::from_slice_u8(
            width,
            height,
            &mut dst[..needed],
            fir::PixelType::U8x4,
        )
        .ok() else {
            return false;
        };
        return resizer.resize(&src_image, &mut dst_image, &options).is_ok();
    }
    // A padded stride: resize into a tight buffer, then hand each row over.
    let mut tight = vec![0u8; needed];
    let Some(mut dst_image) =
        fir::images::Image::from_slice_u8(width, height, &mut tight, fir::PixelType::U8x4).ok()
    else {
        return false;
    };
    if resizer
        .resize(&src_image, &mut dst_image, &options)
        .is_err()
    {
        return false;
    }
    dst.par_chunks_mut(stride)
        .take(height as usize)
        .zip(tight.par_chunks(row_bytes))
        .for_each(|(row, from)| row[..row_bytes].copy_from_slice(from));
    true
}

/// One row at the source's own width.
fn copy_row(pixels: &Pixels<'_>, y: u32, row: &mut [u8], sw: u32, width: u32) {
    let count = width as usize;
    let start = y as usize * count;
    match pixels {
        Pixels::Rgba8(source) => {
            let from = &source[start * 4..start * 4 + count * 4];
            row[..count * 4].copy_from_slice(from);
        }
        Pixels::Rgb8(source) => {
            let from = &source[start * 3..start * 3 + count * 3];
            let to = &mut row[..count * 4];
            let mut index = 0;
            // Four pixels (12 bytes) at a time: six 16-bit loads per pixel,
            // no per-channel slice bookkeeping.
            while index + 4 <= count {
                let bytes = &from[index * 3..index * 3 + 12];
                let base = index * 4;
                for pixel in 0..4 {
                    let offset = pixel * 3;
                    to[base + pixel * 4..base + pixel * 4 + 4].copy_from_slice(&[
                        bytes[offset],
                        bytes[offset + 1],
                        bytes[offset + 2],
                        255,
                    ]);
                }
                index += 4;
            }
            for x in index..count {
                let offset = x * 3;
                to[x * 4..x * 4 + 4].copy_from_slice(&[
                    from[offset],
                    from[offset + 1],
                    from[offset + 2],
                    255,
                ]);
            }
        }
        Pixels::Luma8(source) => {
            let from = &source[start..start + count];
            for (pixel, value) in row[..count * 4].as_chunks_mut::<4>().0.iter_mut().zip(from) {
                pixel.copy_from_slice(&[*value, *value, *value, 255]);
            }
        }
        Pixels::LumaA8(source) => {
            let from = &source[start * 2..start * 2 + count * 2];
            for (index, pixel) in row[..count * 4]
                .as_chunks_mut::<4>()
                .0
                .iter_mut()
                .enumerate()
            {
                let value = from[index * 2];
                pixel.copy_from_slice(&[value, value, value, from[index * 2 + 1]]);
            }
        }
    }
    let _ = sw;
}

/// One output row, box-filtered over the source rectangle of each pixel.
fn shrink_row(
    pixels: &Pixels<'_>,
    y: u32,
    row: &mut [u8],
    sw: u32,
    sh: u32,
    width: u32,
    height: u32,
) {
    let y0 = (y as u64 * sh as u64 / height as u64) as u32;
    let y1 = (((y as u64 + 1) * sh as u64).div_ceil(height as u64)).clamp(y0 as u64 + 1, sh as u64)
        as u32;
    let to = &mut row[..width as usize * 4];
    if let Pixels::Rgba8(source) = pixels {
        let stride = sw as usize * 4;
        for (x, out) in to.as_chunks_mut::<4>().0.iter_mut().enumerate() {
            let x0 = (x as u64 * sw as u64 / width as u64) as usize;
            let x1 = (((x as u64 + 1) * sw as u64).div_ceil(width as u64))
                .clamp(x0 as u64 + 1, sw as u64) as usize;
            if x1 == x0 + 1 && y1 == y0 + 1 {
                let index = y0 as usize * stride + x0 * 4;
                out.copy_from_slice(&source[index..index + 4]);
                continue;
            }
            let mut sum = [0u32; 4];
            for sy in y0..y1 {
                let base = sy as usize * stride;
                for sx in x0..x1 {
                    let index = base + sx * 4;
                    for (channel, value) in sum.iter_mut().enumerate() {
                        *value += source[index + channel] as u32;
                    }
                }
            }
            let count = ((x1 - x0) * (y1 - y0) as usize) as u32;
            let half = count / 2;
            for (channel, value) in out.iter_mut().enumerate() {
                *value = ((sum[channel] + half) / count) as u8;
            }
        }
        return;
    }
    for (x, out) in to.as_chunks_mut::<4>().0.iter_mut().enumerate() {
        let x0 = (x as u64 * sw as u64 / width as u64) as u32;
        let x1 = (((x as u64 + 1) * sw as u64).div_ceil(width as u64))
            .clamp(x0 as u64 + 1, sw as u64) as u32;
        let mut sum = [0u32; 4];
        for sy in y0..y1 {
            for sx in x0..x1 {
                let pixel = pixels.rgba_at(sx, sy, sw);
                for channel in 0..4 {
                    sum[channel] += pixel[channel] as u32;
                }
            }
        }
        let count = (x1 - x0) * (y1 - y0);
        let half = count / 2;
        for channel in 0..4 {
            out[channel] = ((sum[channel] + half) / count) as u8;
        }
    }
}

/// One output row, nearest neighbour (an enlargement, which no cover decode
/// asks for but a preview might).
fn nearest_row(
    pixels: &Pixels<'_>,
    y: u32,
    row: &mut [u8],
    sw: u32,
    sh: u32,
    width: u32,
    height: u32,
) {
    let sy = (y as u64 * sh as u64 / height as u64) as u32;
    for (x, out) in row[..width as usize * 4]
        .as_chunks_mut::<4>()
        .0
        .iter_mut()
        .enumerate()
    {
        let sx = (x as u64 * sw as u64 / width as u64) as u32;
        out.copy_from_slice(&pixels.rgba_at(sx, sy, sw));
    }
}
