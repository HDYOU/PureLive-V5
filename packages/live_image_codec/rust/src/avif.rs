//! AVIF through `av1oxide`, decoding only.
//!
//! `av1oxide` reimplements dav1d in stable Rust and parses the HEIF container
//! itself, so this costs no C dependency and no `libavif`. We call the plain
//! decode entry points (never the `capi` libdav1d ABI) and hand the resulting
//! RGBA buffer to the shared row writer, so AVIF never allocates a
//! `DynamicImage`.

use av1oxide::avif::{decode_with, parse_info, probe, AvifDecodeConfig};

use crate::sample::{self, Pixels};

/// True when `bytes` starts like an AVIF/AVIS file (`ftyp` with an AVIF brand).
pub(crate) fn is_avif(bytes: &[u8]) -> bool {
    probe(bytes)
}

/// Width and height of the final (after `clap`/`irot`/`imir`) picture.
pub(crate) fn dimensions(bytes: &[u8]) -> Result<(u32, u32), String> {
    parse_info(bytes)
        .map(|info| (info.width, info.height))
        .map_err(|error| format!("avif: {error}"))
}

/// Decodes `bytes` at its native size and samples it into `dst`, scaled to
/// `dw × dh`.
pub(crate) fn decode_into(
    bytes: &[u8],
    dst: &mut [u8],
    dw: u32,
    dh: u32,
    native: (u32, u32),
) -> Result<(), String> {
    // Grain synthesis is the most expensive optional stage in AV1 and a cover
    // is decorative, so it stays off; threads follow the rayon pool.
    let config = AvifDecodeConfig {
        n_threads: rayon::current_num_threads(),
        apply_grain: false,
        ..AvifDecodeConfig::default()
    };
    let image = decode_with(bytes, &config).map_err(|error| format!("avif: {error}"))?;
    let packed = image.to_rgba8().map_err(|error| format!("avif: {error}"))?;
    let (sw, sh) = (packed.width, packed.height);
    if (sw, sh) != native {
        return Err(format!(
            "avif: header says {native:?}, decoder produced {sw}x{sh}"
        ));
    }
    if sw == 0 || sh == 0 {
        return Err("avif: empty picture".to_owned());
    }
    let stride = dw as usize * 4;
    let needed = stride * dh as usize;
    if dst.len() < needed {
        return Err(format!("avif: need {needed} bytes, got {}", dst.len()));
    }
    sample::write_pixels(
        &Pixels::Rgba8(&packed.pixels),
        sw,
        sh,
        &mut dst[..needed],
        dw,
        dh,
        stride,
    );
    Ok(())
}
