import type { LiveChroma } from './live-thermal.ts'
import { HEIGHT, sensorRange, temperatureFromSensor, WIDTH, type ThermalFrame, type ThermalSummary } from './thermal.ts'

type ReadByte = (x: number, y: number) => number

function byte(value: number): number {
  return Math.max(0, Math.min(255, value))
}

function nearestCount(low: number, reference: number): number {
  return low + 256 * byte(Math.round((reference - low) / 256))
}

function recoverRows(
  counts: Uint16Array, readLow: ReadByte, readHigh: ReadByte, chroma: 'direct' | 'macos', step: number,
): boolean {
  for (let y = 0; y < HEIGHT; y += step) {
    for (let x = 0; x < WIDTH; x++) {
      const index = y * WIDTH + x
      const low = readLow(x, y)
      const sample = readHigh(x, y / step)
      if (chroma === 'direct' || x < 2) {
        counts[index] = low | (sample << 8)
        continue
      }
      // Invert the horizontal filter within the same chroma channel. Use the
      // adjacent pixel's count to choose the nearest valid high byte.
      const previousHigh = counts[index - 2] >>> 8
      const least = Math.max(0, Math.ceil((4 * sample - previousHigh - 2) / 3))
      const most = Math.min(255, Math.floor((4 * sample - previousHigh + 1) / 3))
      if (least > most) return false
      const nearest = Math.round((counts[index - 1] - low) / 256)
      const high = Math.max(least, Math.min(most, nearest))
      counts[index] = low | (high << 8)
    }
  }

  if (step === 2) {
    for (let y = 1; y < HEIGHT; y += 2) {
      for (let x = 0; x < WIDTH; x++) {
        const index = y * WIDTH + x
        const above = counts[index - WIDTH]
        const below = y + 1 < HEIGHT ? counts[index + WIDTH] : above
        const low = readLow(x, y)
        const upper = nearestCount(low, above)
        const lower = nearestCount(low, below)
        counts[index] = Math.abs(upper - above) <= Math.abs(lower - below) ? upper : lower
      }
    }
  }
  return true
}

function recoverAveragedRows(counts: Uint16Array, readLow: ReadByte, readHigh: ReadByte) {
  for (let y = 0; y < HEIGHT; y += 2) {
    for (let x = 0; x < WIDTH; x++) {
      const upperLow = readLow(x, y)
      const lowerLow = readLow(x, y + 1)
      const average = readHigh(x, y / 2)
      // Keep the high-byte average valid and unwrap the lower row's low byte
      // to the nearest count in the upper row.
      const difference = Math.round((upperLow - lowerLow) / 256)
      const upperHigh = byte(average - Math.ceil(difference / 2))
      const lowerHigh = byte(average + Math.floor(difference / 2))
      counts[y * WIDTH + x] = upperLow | (upperHigh << 8)
      counts[(y + 1) * WIDTH + x] = lowerLow | (lowerHigh << 8)
    }
  }
}

export function estimateLiveSensor(
  summary: ThermalSummary, readLow: ReadByte, readHigh: ReadByte, chroma: LiveChroma, subsampled: boolean,
): NonNullable<ThermalFrame['estimateTemperature']> {
  const step = subsampled && chroma !== 'vertical' ? 2 : 1
  let counts: Uint16Array | undefined
  let range: [number, number] | undefined
  return (x, y) => {
    if (x < 0 || x >= WIDTH || y < 0 || y >= HEIGHT) return
    if (!counts) {
      counts = new Uint16Array(WIDTH * HEIGHT)
      if (chroma === 'vertical') recoverAveragedRows(counts, readLow, readHigh)
      else if (!recoverRows(counts, readLow, readHigh, chroma, step)) return
      const decoded = counts
      // In 4:2:0 modes that keep the upper row, exclude interpolated rows from
      // calibration so an estimate at an edge cannot expand the whole range.
      range = sensorRange((index) => decoded[index], step)
    }
    if (range) return temperatureFromSensor(summary, counts[y * WIDTH + x], ...range)
  }
}
