use std::env;
use std::error::Error;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write};
use std::process::ExitCode;

use heckmeck_core::{FRAME_BYTES, Frame, HEIGHT, Palette, WIDTH};

const USAGE: &str = "Usage: heckmeck-render INPUT.raw OUTPUT.ppm [gray|iron] [FRAME_INDEX]";

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<(), Box<dyn Error>> {
    let args: Vec<_> = env::args_os().skip(1).collect();
    if !(2..=4).contains(&args.len()) {
        return Err(USAGE.into());
    }
    let palette = match args.get(2) {
        None => Palette::Iron,
        Some(value) if value == "iron" => Palette::Iron,
        Some(value) if value == "gray" => Palette::Gray,
        Some(_) => return Err("palette must be gray or iron".into()),
    };
    let frame_index = match args.get(3) {
        None => 0,
        Some(value) => value
            .to_str()
            .ok_or("frame index must be a nonnegative integer")?
            .parse::<u64>()
            .map_err(|_| "frame index must be a nonnegative integer")?,
    };

    let mut input = File::open(&args[0])?;
    let file_size = input.metadata()?.len();
    let frame_bytes = FRAME_BYTES as u64;
    if file_size == 0 || file_size % frame_bytes != 0 {
        return Err(format!("input must contain whole {FRAME_BYTES}-byte frames").into());
    }
    let frame_count = file_size / frame_bytes;
    if frame_index >= frame_count {
        return Err(
            format!("frame index {frame_index} is outside the {frame_count}-frame input").into(),
        );
    }

    input.seek(SeekFrom::Start(frame_index * frame_bytes))?;
    let mut bytes = vec![0; FRAME_BYTES];
    input.read_exact(&mut bytes)?;
    let frame = Frame::parse(&bytes)?;
    let rgb = palette.render(frame.preview_luma());

    let mut output = File::create_new(&args[1])?;
    write!(output, "P6\n{WIDTH} {HEIGHT}\n255\n")?;
    output.write_all(&rgb)?;

    if let Some(summary) = frame.summary() {
        println!(
            "Frame {frame_index}: hot code {} at ({}, {}), cold code {} at ({}, {})",
            summary.hot.code,
            summary.hot.x,
            summary.hot.y,
            summary.cold.code,
            summary.cold.x,
            summary.cold.y
        );
    } else {
        println!("Frame {frame_index}: thermal summary unavailable");
    }
    Ok(())
}
