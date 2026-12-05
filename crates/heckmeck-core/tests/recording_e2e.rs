use std::fs;
use std::path::PathBuf;
use std::process::{self, Command};
use std::time::{SystemTime, UNIX_EPOCH};

const FIXTURE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../tests/fixtures/mini2plus-v2.raw"
);
const PPM_HEADER: &[u8] = b"P6\n256 192\n255\n";

struct TestDirectory(PathBuf);

impl TestDirectory {
    fn new() -> Self {
        let timestamp = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
        let path = std::env::temp_dir().join(format!(
            "heckmeck-recording-{}-{}",
            process::id(),
            timestamp.as_nanos()
        ));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}

impl Drop for TestDirectory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn renders_two_captured_frames_with_both_palettes() {
    let directory = TestDirectory::new();
    let gray_path = directory.0.join("gray.ppm");
    let output = Command::new(env!("CARGO_BIN_EXE_heckmeck-render"))
        .arg(FIXTURE)
        .arg(&gray_path)
        .args(["gray", "0"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8(output.stdout).unwrap().trim(),
        "Frame 0: hot code 4619 at (97, 115), cold code 4283 at (161, 176)"
    );
    let gray = fs::read(gray_path).unwrap();
    let pixels = gray.strip_prefix(PPM_HEADER).unwrap();
    let fixture = fs::read(FIXTURE).unwrap();
    let luminance = &fixture[0x18800..0x24800];
    assert_eq!(pixels.len(), luminance.len() * 3);
    for (pixel, &level) in pixels.chunks_exact(3).zip(luminance) {
        assert_eq!(pixel, [level; 3]);
    }

    let iron_path = directory.0.join("iron.ppm");
    let output = Command::new(env!("CARGO_BIN_EXE_heckmeck-render"))
        .arg(FIXTURE)
        .arg(&iron_path)
        .args(["iron", "1"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8(output.stdout).unwrap().trim(),
        "Frame 1: hot code 4557 at (95, 115), cold code 4212 at (161, 169)"
    );
    let iron = fs::read(iron_path).unwrap();
    let pixels = iron.strip_prefix(PPM_HEADER).unwrap();
    assert_eq!(pixels.len(), 256 * 192 * 3);
    for (index, rgb) in [
        (0, [254, 154, 42]),
        (24512, [152, 35, 89]),
        (49151, [51, 13, 82]),
    ] {
        assert_eq!(pixels[index * 3..][..3], rgb);
    }
}

#[test]
fn rejects_an_out_of_range_frame_before_creating_output() {
    let directory = TestDirectory::new();
    let path = directory.0.join("out-of-range.ppm");
    let output = Command::new(env!("CARGO_BIN_EXE_heckmeck-render"))
        .arg(FIXTURE)
        .arg(&path)
        .args(["gray", "2"])
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert_eq!(
        String::from_utf8(output.stderr).unwrap().trim(),
        "frame index 2 is outside the 2-frame input"
    );
    assert!(!path.exists());
}
