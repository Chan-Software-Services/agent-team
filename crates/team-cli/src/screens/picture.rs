use std::fmt;
use std::io::Cursor;

use png::{BitDepth, ColorType, Decoder, Encoder, Transformations};
use team_core::screens::Layout;

const MOST_PIXELS: u64 = 40_000_000;
const MOST_JOINED_PIXELS: u64 = 3 * MOST_PIXELS;
const GAP: usize = 24;
const GREY: u8 = 128;
const RGB: usize = 3;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PictureError {
    Unreadable { cause: String },
    TooLarge { width: u32, height: u32 },
    PairTooLarge,
    NotWritten { cause: String },
}

impl fmt::Display for PictureError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unreadable { cause } => {
                write!(formatter, "cannot be read as a PNG image: {cause}")
            }
            Self::TooLarge { width, height } => write!(
                formatter,
                "is {width} by {height} pixels, and a picture may have at most {MOST_PIXELS}"
            ),
            Self::PairTooLarge => write!(
                formatter,
                "is too large once its before and after are joined, over {MOST_JOINED_PIXELS} pixels"
            ),
            Self::NotWritten { cause } => {
                write!(formatter, "could not be joined into one PNG image: {cause}")
            }
        }
    }
}

impl std::error::Error for PictureError {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Picture {
    width: usize,
    height: usize,
    rgb: Vec<u8>,
}

impl Picture {
    fn rows(&self) -> impl Iterator<Item = &[u8]> {
        self.rgb.chunks_exact(self.width * RGB)
    }

    fn pixels(&self) -> u128 {
        area(self.width, self.height)
    }

    fn lay(&mut self, picture: &Picture, left: usize, top: usize) {
        let place = left * RGB..(left + picture.width) * RGB;
        let rows = self.rgb.chunks_exact_mut(self.width * RGB).skip(top);
        for (row, source) in rows.zip(picture.rows()) {
            if let Some(target) = row.get_mut(place.clone()) {
                target.copy_from_slice(source);
            }
        }
    }
}

fn area(width: usize, height: usize) -> u128 {
    width as u128 * height as u128
}

fn unreadable(cause: impl fmt::Display) -> PictureError {
    PictureError::Unreadable {
        cause: cause.to_string(),
    }
}

pub fn decode(bytes: &[u8]) -> Result<Picture, PictureError> {
    let mut decoder = Decoder::new(Cursor::new(bytes));
    decoder.set_transformations(Transformations::normalize_to_color8());
    let (width, height) = decoder.read_header_info().map_err(unreadable)?.size();
    if u64::from(width) * u64::from(height) > MOST_PIXELS {
        return Err(PictureError::TooLarge { width, height });
    }

    let mut reader = decoder.read_info().map_err(unreadable)?;
    let size = reader
        .output_buffer_size()
        .ok_or_else(|| unreadable("its size is out of range"))?;
    let mut samples = vec![0; size];
    let frame = reader.next_frame(&mut samples).map_err(unreadable)?;
    reader.finish().map_err(unreadable)?;
    if (frame.width, frame.height) != (width, height) {
        return Err(unreadable("its first frame is smaller than the image"));
    }

    let rgb = match frame.color_type {
        ColorType::Rgb => samples,
        ColorType::Rgba => over_white(&samples, 4),
        ColorType::Grayscale => samples.iter().flat_map(|grey| [*grey; RGB]).collect(),
        ColorType::GrayscaleAlpha => over_white(&samples, 2)
            .into_iter()
            .flat_map(|grey| [grey; RGB])
            .collect(),
        ColorType::Indexed => return Err(unreadable("its palette was not applied")),
    };
    Ok(Picture {
        width: width as usize,
        height: height as usize,
        rgb,
    })
}

fn over_white(samples: &[u8], channels: usize) -> Vec<u8> {
    samples
        .chunks_exact(channels)
        .filter_map(<[u8]>::split_last)
        .flat_map(|(alpha, colours)| {
            let alpha = u32::from(*alpha);
            colours.iter().map(move |colour| {
                let mixed = (u32::from(*colour) * alpha + 255 * (255 - alpha) + 127) / 255;
                u8::try_from(mixed).unwrap_or(u8::MAX)
            })
        })
        .collect()
}

pub fn parts_per_million_changed(before: &Picture, after: &Picture) -> Option<u32> {
    if before == after {
        return None;
    }
    let shared_width = before.width.min(after.width);
    let shared = area(shared_width, before.height.min(after.height));
    let differing: usize = before
        .rows()
        .zip(after.rows())
        .filter(|(old, new)| old != new)
        .map(|(old, new)| {
            old.as_chunks::<RGB>()
                .0
                .iter()
                .zip(new.as_chunks::<RGB>().0)
                .filter(|(old, new)| old != new)
                .count()
        })
        .sum();
    let changed = before.pixels() + after.pixels() - 2 * shared + differing as u128;
    let canvas = area(
        before.width.max(after.width),
        before.height.max(after.height),
    );
    Some(u32::try_from(changed * 1_000_000 / canvas).unwrap_or(u32::MAX))
}

pub fn layout(before: &Picture, after: &Picture) -> Layout {
    let wider = before.width.max(after.width);
    Layout::of_width(u32::try_from(wider).unwrap_or(u32::MAX))
}

pub fn join(before: &Picture, after: &Picture, layout: Layout) -> Result<Picture, PictureError> {
    let (width, height, left, top) = match layout {
        Layout::SideBySide => (
            before.width + GAP + after.width,
            before.height.max(after.height),
            before.width + GAP,
            0,
        ),
        Layout::Stacked => (
            before.width.max(after.width),
            before.height + GAP + after.height,
            0,
            before.height + GAP,
        ),
    };
    if area(width, height) > u128::from(MOST_JOINED_PIXELS) {
        return Err(PictureError::PairTooLarge);
    }
    let mut joined = Picture {
        width,
        height,
        rgb: vec![GREY; width * height * RGB],
    };
    joined.lay(before, 0, 0);
    joined.lay(after, left, top);
    Ok(joined)
}

pub fn encode(picture: &Picture) -> Result<Vec<u8>, PictureError> {
    let not_written = |cause: String| PictureError::NotWritten { cause };
    let side =
        |length: usize| u32::try_from(length).map_err(|error| not_written(error.to_string()));
    let mut bytes = Vec::new();
    let mut encoder = Encoder::new(&mut bytes, side(picture.width)?, side(picture.height)?);
    encoder.set_color(ColorType::Rgb);
    encoder.set_depth(BitDepth::Eight);
    let mut writer = encoder
        .write_header()
        .map_err(|error| not_written(error.to_string()))?;
    writer
        .write_image_data(&picture.rgb)
        .map_err(|error| not_written(error.to_string()))?;
    writer
        .finish()
        .map_err(|error| not_written(error.to_string()))?;
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    const RED: [u8; 3] = [255, 0, 0];
    const BLUE: [u8; 3] = [0, 0, 255];
    const FILL: [u8; 3] = [128, 128, 128];

    type Case = (&'static str, Vec<u8>, &'static [[u8; 3]]);

    fn plain(width: usize, height: usize, colour: [u8; 3]) -> Picture {
        Picture {
            width,
            height,
            rgb: colour.repeat(width * height),
        }
    }

    fn at(picture: &Picture, x: usize, y: usize) -> [u8; 3] {
        let start = (y * picture.width + x) * RGB;
        [
            picture.rgb[start],
            picture.rgb[start + 1],
            picture.rgb[start + 2],
        ]
    }

    fn png(color: ColorType, depth: BitDepth, width: u32, data: &[u8]) -> Vec<u8> {
        let mut bytes = Vec::new();
        let mut encoder = Encoder::new(&mut bytes, width, 1);
        encoder.set_color(color);
        encoder.set_depth(depth);
        if color == ColorType::Indexed {
            encoder.set_palette(vec![255, 0, 0, 0, 0, 255]);
            encoder.set_trns(vec![255, 0]);
        }
        let mut writer = encoder.write_header().expect("header");
        writer.write_image_data(data).expect("data");
        writer.finish().expect("end");
        bytes
    }

    #[test]
    fn equal_pictures_have_not_changed() {
        let picture = plain(3, 2, RED);
        assert_eq!(parts_per_million_changed(&picture, &picture.clone()), None);
    }

    #[test]
    fn the_share_is_of_the_pixels_that_differ() {
        let before = plain(4, 2, RED);
        let mut after = before.clone();
        after.rgb[2] = 9;
        assert_eq!(parts_per_million_changed(&before, &after), Some(125_000));
    }

    #[test]
    fn one_pixel_of_very_many_is_a_change_of_0_parts() {
        let before = plain(2000, 1000, RED);
        let mut after = before.clone();
        after.rgb[0] = 9;
        assert_eq!(parts_per_million_changed(&before, &after), Some(0));
    }

    #[test]
    fn a_pixel_only_one_picture_has_differs() {
        let short = plain(2, 1, RED);
        let tall = plain(2, 4, RED);
        assert_eq!(parts_per_million_changed(&short, &tall), Some(750_000));
        assert_eq!(parts_per_million_changed(&tall, &short), Some(750_000));
    }

    #[test]
    fn a_pixel_neither_picture_has_does_not_differ() {
        let wide = plain(2, 1, RED);
        let tall = plain(1, 2, RED);
        assert_eq!(parts_per_million_changed(&wide, &tall), Some(500_000));
    }

    #[test]
    fn a_pair_side_by_side_pixel_by_pixel() {
        let joined = join(&plain(2, 3, RED), &plain(1, 1, BLUE), Layout::SideBySide).expect("join");
        assert_eq!((joined.width, joined.height), (27, 3));
        for y in 0..3 {
            for x in 0..27 {
                let colour = match (x, y) {
                    (0 | 1, _) => RED,
                    (26, 0) => BLUE,
                    _ => FILL,
                };
                assert_eq!(at(&joined, x, y), colour, "{x},{y}");
            }
        }
    }

    #[test]
    fn a_stacked_pair_pixel_by_pixel() {
        let joined = join(&plain(1, 1, RED), &plain(3, 2, BLUE), Layout::Stacked).expect("join");
        assert_eq!((joined.width, joined.height), (3, 27));
        for y in 0..27 {
            for x in 0..3 {
                let colour = match (x, y) {
                    (0, 0) => RED,
                    (_, 25 | 26) => BLUE,
                    _ => FILL,
                };
                assert_eq!(at(&joined, x, y), colour, "{x},{y}");
            }
        }
    }

    #[test]
    fn the_wider_picture_gives_the_layout() {
        let phone = plain(640, 1, RED);
        let computer = plain(641, 1, RED);
        assert_eq!(layout(&phone, &phone), Layout::SideBySide);
        assert_eq!(layout(&phone, &computer), Layout::Stacked);
        assert_eq!(layout(&computer, &phone), Layout::Stacked);
    }

    #[test]
    fn a_pair_too_large_to_join_is_refused() {
        let wide = plain(6_000_000, 1, RED);
        let error = join(&wide, &plain(1, 1, RED), Layout::Stacked).expect_err("refused");
        assert_eq!(error, PictureError::PairTooLarge);
    }

    #[test]
    fn every_colour_type_is_read_as_rgb_over_white() {
        let cases: [Case; 7] = [
            (
                "rgb",
                png(ColorType::Rgb, BitDepth::Eight, 2, &[1, 2, 3, 4, 5, 6]),
                &[[1, 2, 3], [4, 5, 6]],
            ),
            (
                "rgb of 16 bits",
                png(ColorType::Rgb, BitDepth::Sixteen, 1, &[1, 0, 2, 0, 3, 0]),
                &[[1, 2, 3]],
            ),
            (
                "rgba",
                png(
                    ColorType::Rgba,
                    BitDepth::Eight,
                    3,
                    &[9, 9, 9, 0, 1, 2, 3, 255, 0, 100, 255, 51],
                ),
                &[[255, 255, 255], [1, 2, 3], [204, 224, 255]],
            ),
            (
                "grey",
                png(ColorType::Grayscale, BitDepth::Eight, 2, &[7, 200]),
                &[[7, 7, 7], [200, 200, 200]],
            ),
            (
                "grey of 1 bit",
                png(ColorType::Grayscale, BitDepth::One, 2, &[0b0100_0000]),
                &[[0, 0, 0], [255, 255, 255]],
            ),
            (
                "grey with alpha",
                png(
                    ColorType::GrayscaleAlpha,
                    BitDepth::Eight,
                    2,
                    &[7, 255, 0, 51],
                ),
                &[[7, 7, 7], [204, 204, 204]],
            ),
            (
                "a palette with alpha",
                png(ColorType::Indexed, BitDepth::Eight, 2, &[0, 1]),
                &[RED, [255, 255, 255]],
            ),
        ];
        for (name, bytes, pixels) in cases {
            let picture = decode(&bytes).expect(name);
            assert_eq!((picture.width, picture.height), (pixels.len(), 1), "{name}");
            assert_eq!(picture.rgb, pixels.concat(), "{name}");
        }
    }

    #[test]
    fn a_picture_encoded_and_decoded_is_the_same() {
        let mut picture = plain(5, 4, BLUE);
        picture.rgb[7] = 77;
        assert_eq!(decode(&encode(&picture).expect("encode")), Ok(picture));
    }

    #[test]
    fn bytes_that_are_no_whole_png_are_unreadable() {
        let whole = encode(&plain(40, 40, RED)).expect("encode");
        for cut in [0, 20, whole.len() - 20, whole.len() - 12] {
            let error = decode(&whole[..cut]).expect_err("refused");
            assert!(matches!(error, PictureError::Unreadable { .. }), "{cut}");
        }
        let error = decode(b"not a picture at all").expect_err("refused");
        assert!(matches!(error, PictureError::Unreadable { .. }));
    }

    #[test]
    fn over_40_million_pixels_is_refused_by_the_header_alone() {
        let mut bytes = Vec::new();
        drop(
            Encoder::new(&mut bytes, 40_000_001, 1)
                .write_header()
                .expect("header"),
        );
        assert_eq!(
            decode(&bytes),
            Err(PictureError::TooLarge {
                width: 40_000_001,
                height: 1
            })
        );
    }
}
