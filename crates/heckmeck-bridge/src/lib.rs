use std::ffi::c_int;
use std::{ptr, slice};

use heckmeck_core::{FRAME_BYTES, Frame, FrameError, HEIGHT, Palette, WIDTH};

#[repr(C)]
#[derive(Default)]
pub struct HikmicroPoint {
    code: u16,
    x: u16,
    y: u16,
}

#[repr(C)]
#[derive(Default)]
pub struct HikmicroSummary {
    available: u16,
    hot: HikmicroPoint,
    cold: HikmicroPoint,
}

#[repr(i32)]
enum Status {
    Ok = 0,
    InvalidArgument = 1,
    FrameSize = 2,
    DeviceMarker = 3,
    SummaryMarker = 4,
}

fn decode_palette(code: u32) -> Option<Palette> {
    match code {
        0 => Some(Palette::Gray),
        1 => Some(Palette::Iron),
        _ => None,
    }
}

/// Writes the palette from lowest to highest intensity as tightly packed RGB8.
/// # Safety
/// `output` must address `output_len` writable bytes for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hikmicro_render_palette(
    palette: u32,
    output: *mut u8,
    output_len: usize,
) -> c_int {
    let Some(palette) = decode_palette(palette) else {
        return Status::InvalidArgument as c_int;
    };
    if output.is_null() || output_len != 256 * 3 {
        return Status::InvalidArgument as c_int;
    }

    let levels: [u8; 256] = std::array::from_fn(|level| level as u8);
    let pixels = palette.render(&levels);
    unsafe { ptr::copy_nonoverlapping(pixels.as_ptr(), output, pixels.len()) };
    Status::Ok as c_int
}

/// Checks the payload markers and rejects known sensor fill rows.
///
/// # Safety
/// `input` must address `input_len` readable bytes for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hikmicro_check_live_frame(input: *const u8, input_len: usize) -> bool {
    if input.is_null() || input_len != FRAME_BYTES {
        return false;
    }
    // The caller supplies a readable frame and keeps it alive for this call.
    let bytes = unsafe { slice::from_raw_parts(input, input_len) };
    Frame::parse(bytes).is_ok_and(|frame| !frame.has_sensor_fill_rows())
}

/// Estimates a temperature code at source pixel coordinates, or returns NaN if unavailable.
/// # Safety
/// `input` must address `input_len` readable bytes for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hikmicro_estimate_temperature_code(
    input: *const u8,
    input_len: usize,
    x: usize,
    y: usize,
) -> f64 {
    if input.is_null() || input_len != FRAME_BYTES {
        return f64::NAN;
    }
    let bytes = unsafe { slice::from_raw_parts(input, input_len) };
    Frame::parse(bytes)
        .ok()
        .and_then(|frame| frame.estimated_temperature_code(x, y))
        .unwrap_or(f64::NAN)
}

/// Decodes one payload and writes tightly packed RGB8 and the camera summary.
///
/// # Safety
/// `input` must address `input_len` readable bytes. `output` must address
/// `output_len` writable bytes. `summary` must be aligned and writable. The
/// regions must not overlap. The function holds the pointers only for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hikmicro_render_frame(
    input: *const u8,
    input_len: usize,
    palette: u32,
    output: *mut u8,
    output_len: usize,
    summary: *mut HikmicroSummary,
) -> c_int {
    if input_len != FRAME_BYTES {
        return Status::FrameSize as c_int;
    }
    if input.is_null() || output.is_null() || summary.is_null() || output_len != WIDTH * HEIGHT * 3
    {
        return Status::InvalidArgument as c_int;
    }
    let Some(palette) = decode_palette(palette) else {
        return Status::InvalidArgument as c_int;
    };

    // The caller supplies a readable frame and keeps it alive for this call.
    let bytes = unsafe { slice::from_raw_parts(input, input_len) };
    let frame = match Frame::parse(bytes) {
        Ok(frame) => frame,
        Err(FrameError::Length(_)) => return Status::FrameSize as c_int,
        Err(FrameError::MissingDeviceMarker) => return Status::DeviceMarker as c_int,
        Err(FrameError::MissingSummaryMarker) => return Status::SummaryMarker as c_int,
    };
    let pixels = palette.render(frame.preview_luma());
    let mut result = HikmicroSummary::default();
    if let Some(summary) = frame.summary() {
        result = HikmicroSummary {
            available: 1,
            hot: HikmicroPoint {
                code: summary.hot.code,
                x: summary.hot.x,
                y: summary.hot.y,
            },
            cold: HikmicroPoint {
                code: summary.cold.code,
                x: summary.cold.x,
                y: summary.cold.y,
            },
        };
    }

    // The caller provides nonoverlapping output storage with the required size.
    unsafe {
        ptr::copy_nonoverlapping(pixels.as_ptr(), output, pixels.len());
        ptr::write(summary, result);
    }
    Status::Ok as c_int
}
