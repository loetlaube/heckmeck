use heckmeck_core::{FRAME_BYTES, Frame, FrameError, HEIGHT, Palette, TemperaturePoint, WIDTH};

fn sample_payload() -> Vec<u8> {
    let mut bytes = vec![0; FRAME_BYTES];
    bytes[..4].copy_from_slice(&[0x5d, 0x14, 0x5a, 0x14]);
    bytes[0x18200..0x18204].copy_from_slice(&[0xdd, 0xcc, 0xbb, 0xaa]);
    bytes[0x18800..0x18802].copy_from_slice(&[0, 255]);
    let words: [u16; 8] = [0xffff, 0xeeee, 4619, 380, 602, 4283, 631, 921];
    for (field, word) in bytes[0x2a800..].chunks_exact_mut(2).zip(words) {
        field.copy_from_slice(&word.to_le_bytes());
    }
    bytes
}

#[test]
fn decodes_the_verified_frame_layout() {
    let payload = sample_payload();
    let frame = Frame::parse(&payload).unwrap();

    let mut counts = frame.sensor_counts();
    assert_eq!(counts.len(), WIDTH * HEIGHT);
    assert_eq!(counts.next(), Some(0x145d));
    assert_eq!(counts.next(), Some(0x145a));
    assert_eq!(frame.device_metadata().len(), 2048);
    assert_eq!(frame.summary_metadata().len(), 2048);
    assert_eq!(frame.preview_luma().len(), WIDTH * HEIGHT);

    let summary = frame.summary().unwrap();
    assert_eq!(
        summary.hot,
        TemperaturePoint {
            x: 97,
            y: 115,
            code: 4619
        }
    );
    assert_eq!(
        summary.cold,
        TemperaturePoint {
            x: 161,
            y: 176,
            code: 4283
        }
    );

    let gray = Palette::Gray.render(frame.preview_luma());
    assert_eq!(gray.len(), WIDTH * HEIGHT * 3);
    assert_eq!(&gray[..6], &[0, 0, 0, 255, 255, 255]);
    let iron = Palette::Iron.render(frame.preview_luma());
    assert_eq!(&iron[..6], &[0, 0, 0, 255, 255, 225]);
}

#[test]
fn rejects_truncated_frames_and_displaced_markers() {
    let mut payload = sample_payload();
    assert_eq!(
        Frame::parse(&payload[..FRAME_BYTES - 1]).unwrap_err(),
        FrameError::Length(FRAME_BYTES - 1)
    );

    payload[0x18200] = 0;
    assert_eq!(
        Frame::parse(&payload).unwrap_err(),
        FrameError::MissingDeviceMarker
    );

    payload[0x18200] = 0xdd;
    payload[0x2a800] = 0;
    assert_eq!(
        Frame::parse(&payload).unwrap_err(),
        FrameError::MissingSummaryMarker
    );
}

#[test]
fn unusable_summary_keeps_the_preview_available() {
    let mut payload = sample_payload();
    payload[0x2a806..0x2a808].copy_from_slice(&1001_u16.to_le_bytes());
    let frame = Frame::parse(&payload).unwrap();
    assert_eq!(frame.summary(), None);
    assert_eq!(&frame.preview_luma()[..2], &[0, 255]);
}

#[test]
fn identifies_fill_rows_even_when_both_markers_are_intact() {
    let mut payload = sample_payload();
    let row_bytes = WIDTH * 2;
    for pair in payload[..HEIGHT * row_bytes].chunks_exact_mut(2) {
        pair.copy_from_slice(&0x1300_u16.to_le_bytes());
    }
    assert!(!Frame::parse(&payload).unwrap().has_sensor_fill_rows());

    for fill in [0x00, 0x80, 0xff] {
        payload[20 * row_bytes..21 * row_bytes].fill(fill);
        assert!(Frame::parse(&payload).unwrap().has_sensor_fill_rows());
    }
}
