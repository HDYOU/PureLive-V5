//! SVG through `resvg`.
//!
//! SVG is the one format here that is not decoded but **rendered**, and that
//! changes what "fast" means: there is no native pixel buffer, so a target size
//! is not a resample but the size the vectors are rasterised at. A 512 px logo
//! rendered for a 720 px tile costs the same as the same logo at 128 px — the
//! cost scales with the number of output pixels, not with the file.
//!
//! `resvg::render` takes a `tiny_skia::PixmapMut`, and `PixmapMut::from_bytes`
//! borrows an existing slice, so the caller's RGBA8 buffer *is* the render
//! target: no intermediate pixmap, no copy, no resample. tiny-skia works in
//! premultiplied alpha (which is what Flutter's `PixelFormat.rgba8888` expects,
//! so the bytes are also correct for `ui.ImageDescriptor.raw`).
//!
//! Deliberate limits:
//!
//! * no font database — `usvg` is compiled without `text`/`system-fonts`, so a
//!   `<text>` element renders as nothing. Loading system fonts would add a
//!   font scan to every first decode and a few MB of code; station logos and
//!   icons are paths and shapes. A file we can render without its text beats
//!   today's behaviour, which is failing to decode at all.
//! * raster images embedded in the SVG (`<image href="data:...">`) do render:
//!   the `raster-images` feature is on.
//! * one thread: layers can overlap, so tiling the render would need
//!   compositing, and a 1024 px logo finishes in a millisecond anyway.

use tiny_skia::{Color, PixmapMut, Transform};
use usvg::{Options, Resolvers, Tree};

/// Longest prefix searched for the `<svg` element, past the XML declaration and
/// a DOCTYPE.
const SNIFF: usize = 1024;

/// Whether these bytes start like an SVG document.
///
/// Only a guess, in the same spirit as the other `is_*` helpers: real parsing
/// happens afterwards, and a wrong guess costs one failed parse.
pub(crate) fn is_svg(bytes: &[u8]) -> bool {
    let body = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
    let head = &body[..body.len().min(SNIFF)];
    let start = head.iter().position(|byte| !byte.is_ascii_whitespace());
    match start {
        Some(at) if head[at] == b'<' => head
            .windows(4)
            .any(|window| window.eq_ignore_ascii_case(b"<svg")),
        _ => false,
    }
}

fn parse(bytes: &[u8]) -> Result<Tree, String> {
    Tree::from_data(bytes, &Options::default(), &Resolvers::default())
        .map_err(|error| format!("svg: {error}"))
}

/// The document's own size, the number of pixels it is defined at.
pub(crate) fn dimensions(bytes: &[u8]) -> Result<(u32, u32), String> {
    let tree = parse(bytes)?;
    size_of(&tree)
}

fn size_of(tree: &Tree) -> Result<(u32, u32), String> {
    let size = tree.size().to_int_size();
    if size.width() == 0 || size.height() == 0 {
        return Err("svg: zero-sized document".to_owned());
    }
    Ok((size.width(), size.height()))
}

/// Parses once and rasterises at the fitted size: the whole decode, with a
/// single usvg parse rather than one per question asked about the document.
pub(crate) fn decode(
    bytes: &[u8],
    dst: &mut [u8],
    max_dim: u32,
) -> Result<crate::PliImageInfo, crate::Error> {
    let tree = parse(bytes).map_err(crate::Error::Decode)?;
    let (sw, sh) = size_of(&tree).map_err(crate::Error::Decode)?;
    let (dw, dh) = crate::fit(sw, sh, max_dim);
    let needed = dw as usize * 4 * dh as usize;
    if dst.len() < needed {
        return Err(crate::Error::TooSmall {
            needed,
            got: dst.len(),
        });
    }
    render(&tree, &mut dst[..needed], dw, dh).map_err(crate::Error::Decode)?;
    Ok(crate::PliImageInfo {
        width: dw,
        height: dh,
        stride: dw * 4,
        format: crate::FORMAT_RGBA8,
    })
}

/// Rasterises the document at exactly `dw × dh`, straight into `dst`.
fn render(tree: &Tree, dst: &mut [u8], dw: u32, dh: u32) -> Result<(), String> {
    let size = tree.size();
    let needed = dw as usize * 4 * dh as usize;
    if dst.len() < needed {
        return Err(format!("buffer too small: {needed} > {}", dst.len()));
    }
    let mut pixmap = PixmapMut::from_bytes(&mut dst[..needed], dw, dh)
        .ok_or_else(|| "svg: unusable target size".to_owned())?;
    // `from_bytes` borrows whatever the caller left there; the render only
    // covers the shapes, so the rest has to be transparent, not garbage.
    pixmap.fill(Color::TRANSPARENT);
    let transform = Transform::from_scale(
        dw as f32 / size.width().max(1.0),
        dh as f32 / size.height().max(1.0),
    );
    resvg::render(tree, transform, &mut pixmap);
    Ok(())
}
