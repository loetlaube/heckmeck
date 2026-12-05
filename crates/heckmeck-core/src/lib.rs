#![forbid(unsafe_code)]

mod frame;
mod palette;

pub use frame::{FRAME_BYTES, Frame, FrameError, HEIGHT, TemperaturePoint, ThermalSummary, WIDTH};
pub use palette::Palette;
