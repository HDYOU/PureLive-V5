// Compares our JPEG path (libjpeg-turbo-rs) with the `image` crate's (zune-jpeg)
// on the corpus, so a decoder swap cannot quietly change what users see.
use image::ImageReader;

fn main() {
    let dir = std::env::args().nth(1).unwrap();
    for entry in std::fs::read_dir(&dir).unwrap() {
        let path = entry.unwrap().path();
        let bytes = std::fs::read(&path).unwrap();
        if bytes.len() < 3 || bytes[..3] != [0xFF, 0xD8, 0xFF] {
            continue;
        }
        let (w, h) = live_image_codec::probe(&bytes).unwrap();
        let mut ours = vec![0u8; (w * h * 4) as usize];
        if live_image_codec::decode_into(&bytes, &mut ours, 0).is_err() {
            println!(
                "{:<28} skipped (turbo path declined)",
                path.file_name().unwrap().to_string_lossy()
            );
            continue;
        }
        let reference = ImageReader::new(std::io::Cursor::new(&bytes))
            .with_guessed_format()
            .unwrap()
            .decode()
            .unwrap()
            .to_rgba8();
        assert_eq!((reference.width(), reference.height()), (w, h));
        let mut max = 0i32;
        let mut sum = 0u64;
        for (a, b) in ours.iter().zip(reference.as_raw()) {
            let d = (*a as i32 - *b as i32).abs();
            max = max.max(d);
            sum += d as u64;
        }
        println!(
            "{:<28} {:>5}x{:<5} max diff {:>3}  mean {:.2}",
            path.file_name().unwrap().to_string_lossy(),
            w,
            h,
            max,
            sum as f64 / ours.len() as f64
        );
    }
}
