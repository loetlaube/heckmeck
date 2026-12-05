#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Palette {
    Gray,
    Iron,
}

impl Palette {
    /// Maps camera preview intensities to packed RGB8 pixels in row order.
    pub fn render(self, luma: &[u8]) -> Vec<u8> {
        let lookup: [[u8; 3]; 256] = std::array::from_fn(|level| self.color(level as u8));
        luma.iter()
            .flat_map(|&level| lookup[usize::from(level)])
            .collect()
    }

    fn color(self, level: u8) -> [u8; 3] {
        if self == Self::Gray {
            return [level; 3];
        }

        const STOPS: [[u8; 3]; 6] = [
            [0, 0, 0],
            [38, 11, 76],
            [114, 22, 111],
            [206, 54, 57],
            [255, 156, 42],
            [255, 255, 225],
        ];
        const SEGMENTS: usize = STOPS.len() - 1;
        let scaled = usize::from(level) * SEGMENTS;
        let stop = (scaled / 255).min(SEGMENTS - 1);
        let weight = (scaled - stop * 255) as u32;
        std::array::from_fn(|channel| {
            let low = u32::from(STOPS[stop][channel]);
            let high = u32::from(STOPS[stop + 1][channel]);
            ((low * (255 - weight) + high * weight + 127) / 255) as u8
        })
    }
}
