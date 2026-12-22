use std::fmt;

pub const WIDTH: usize = 256;
pub const HEIGHT: usize = 192;
pub const FRAME_BYTES: usize = 0x2b000;

const SENSOR_BYTES: usize = WIDTH * HEIGHT * 2;
const DEVICE_MARKER_OFFSET: usize = 0x18200;
const DEVICE_MARKER: [u8; 4] = [0xdd, 0xcc, 0xbb, 0xaa];
const LUMA_OFFSET: usize = 0x18800;
const LUMA_END: usize = LUMA_OFFSET + WIDTH * HEIGHT;
const SUMMARY_OFFSET: usize = 0x2a800;
const SUMMARY_MARKER: [u8; 4] = [0xff, 0xff, 0xee, 0xee];

/// A borrowed 256×344 payload from the Mini2Plus V2.
#[derive(Debug)]
pub struct Frame<'a> {
    bytes: &'a [u8],
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum FrameError {
    Length(usize),
    MissingDeviceMarker,
    MissingSummaryMarker,
}

impl fmt::Display for FrameError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Length(actual) => write!(f, "expected {FRAME_BYTES} frame bytes, got {actual}"),
            Self::MissingDeviceMarker => write!(f, "missing device metadata marker at 0x18200"),
            Self::MissingSummaryMarker => write!(f, "missing thermal summary marker at 0x2a800"),
        }
    }
}

impl std::error::Error for FrameError {}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct TemperaturePoint {
    pub x: u16,
    pub y: u16,
    /// Camera-reported temperature code from the summary block.
    pub code: u16,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ThermalSummary {
    pub hot: TemperaturePoint,
    pub cold: TemperaturePoint,
}

impl<'a> Frame<'a> {
    /// Verifies the payload size and both metadata markers.
    pub fn parse(bytes: &'a [u8]) -> Result<Self, FrameError> {
        if bytes.len() != FRAME_BYTES {
            return Err(FrameError::Length(bytes.len()));
        }
        if !bytes[DEVICE_MARKER_OFFSET..].starts_with(&DEVICE_MARKER) {
            return Err(FrameError::MissingDeviceMarker);
        }
        if !bytes[SUMMARY_OFFSET..].starts_with(&SUMMARY_MARKER) {
            return Err(FrameError::MissingSummaryMarker);
        }
        Ok(Self { bytes })
    }

    /// The sensor plane in row order, in raw counts.
    pub fn sensor_counts(&self) -> impl ExactSizeIterator<Item = u16> + 'a {
        self.bytes[..SENSOR_BYTES]
            .chunks_exact(2)
            .map(|pair| u16::from_le_bytes([pair[0], pair[1]]))
    }

    /// Detects the uniform fill rows observed in damaged macOS video buffers.
    pub fn has_sensor_fill_rows(&self) -> bool {
        self.bytes[..SENSOR_BYTES]
            .chunks_exact(WIDTH * 2)
            .any(|row| {
                let fill = row[0];
                matches!(fill, 0x00 | 0x80 | 0xff) && row.iter().all(|&byte| byte == fill)
            })
    }

    pub fn preview_luma(&self) -> &'a [u8] {
        &self.bytes[LUMA_OFFSET..LUMA_END]
    }

    pub fn device_metadata(&self) -> &'a [u8] {
        &self.bytes[SENSOR_BYTES..LUMA_OFFSET]
    }

    pub fn summary_metadata(&self) -> &'a [u8] {
        &self.bytes[SUMMARY_OFFSET..]
    }

    /// The camera's last available summary, which it updates slower than the video.
    pub fn summary(&self) -> Option<ThermalSummary> {
        let metadata = self.summary_metadata();
        let hot = temperature_point(&metadata[4..10])?;
        let cold = temperature_point(&metadata[10..16])?;
        if hot.code == 0 || cold.code > hot.code {
            return None;
        }
        Some(ThermalSummary { hot, cold })
    }

    /// Estimates a pixel's temperature code by mapping the sensor range to the summary range.
    pub fn estimated_temperature_code(&self, x: usize, y: usize) -> Option<f64> {
        if x >= WIDTH || y >= HEIGHT || self.has_sensor_fill_rows() {
            return None;
        }
        let summary = self.summary()?;
        let code = self.sensor_counts().nth(y * WIDTH + x)?;
        let (minimum, maximum) = self
            .sensor_counts()
            .fold((u16::MAX, u16::MIN), |(low, high), count| {
                (low.min(count), high.max(count))
            });
        if minimum == maximum {
            return None;
        }
        let fraction = f64::from(code - minimum) / f64::from(maximum - minimum);
        Some(
            f64::from(summary.cold.code)
                + fraction * f64::from(summary.hot.code - summary.cold.code),
        )
    }
}

fn temperature_point(bytes: &[u8]) -> Option<TemperaturePoint> {
    let code = u16::from_le_bytes([bytes[0], bytes[1]]);
    let x = u16::from_le_bytes([bytes[2], bytes[3]]);
    let y = u16::from_le_bytes([bytes[4], bytes[5]]);
    if x > 1000 || y > 1000 {
        return None;
    }
    Some(TemperaturePoint {
        x: ((usize::from(x) * (WIDTH - 1) + 500) / 1000) as u16,
        y: ((usize::from(y) * (HEIGHT - 1) + 500) / 1000) as u16,
        code,
    })
}
