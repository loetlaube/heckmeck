export const WIDTH = 256
export const HEIGHT = 192
export const PACKED_HEIGHT = 344
export const FRAME_BYTES = WIDTH * PACKED_HEIGHT * 2
export const PREVIEW_FIRST_ROW = 196
export const PREVIEW_ROWS = HEIGHT / 2
export const DEVICE_MARKER_ROW = 193
export const SUMMARY_ROW = 340

const DEVICE_OFFSET = DEVICE_MARKER_ROW * WIDTH * 2
const LUMA_OFFSET = PREVIEW_FIRST_ROW * WIDTH * 2
const SUMMARY_OFFSET = SUMMARY_ROW * WIDTH * 2

export type Palette = 'iron' | 'gray'
export type Rotation = 0 | 1 | 2 | 3

export interface TemperatureReading {
  x?: number
  y?: number
  code: number
  codeRange?: [number, number]
}

export interface ThermalSummary {
  hot: TemperatureReading
  cold: TemperatureReading
}

export interface ThermalFrame {
  luma: Uint8Array
  summary?: ThermalSummary
  estimateTemperature?: (x: number, y: number) => number | undefined
}

function temperaturePoint(code: number, x: number, y: number) {
  if (x > 1000 || y > 1000) return
  return {
    x: Math.round(x * (WIDTH - 1) / 1000),
    y: Math.round(y * (HEIGHT - 1) / 1000),
    code,
  }
}

export function decodeSummary(words: ArrayLike<number>): ThermalSummary | undefined {
  if (words.length !== 8 || words[0] !== 0xffff || words[1] !== 0xeeee || words[2] === 0 || words[5] > words[2]) return
  const hot = temperaturePoint(words[2], words[3], words[4])
  const cold = temperaturePoint(words[5], words[6], words[7])
  if (hot && cold) return { hot, cold }
}

export function sensorRange(readCount: (index: number) => number, rowStep = 1): [number, number] | undefined {
  let low = 0xffff
  let high = 0
  for (let row = 0; row < HEIGHT; row++) {
    const start = row * WIDTH
    const first = readCount(start)
    let uniform = true
    const measure = row % rowStep === 0
    for (let x = 0; x < WIDTH; x++) {
      const count = readCount(start + x)
      if (measure) {
        low = Math.min(low, count)
        high = Math.max(high, count)
      }
      uniform &&= count === first
    }
    if (uniform && (first === 0 || first === 0x8080 || first === 0xffff)) return
  }
  if (low !== high) return [low, high]
}

export function decodeRawFrame(data: Uint8Array): ThermalFrame {
  if (data.byteLength !== FRAME_BYTES) throw new Error('Expected a 176,128-byte camera frame.')
  const bytes = new DataView(data.buffer, data.byteOffset, data.byteLength)
  if (bytes.getUint32(DEVICE_OFFSET, true) !== 0xaabbccdd ||
      bytes.getUint32(SUMMARY_OFFSET, true) !== 0xeeeeffff) {
    throw new Error('The frame is missing the Mini2Plus V2 metadata markers.')
  }

  const words = Array.from({ length: 8 }, (_, word) => bytes.getUint16(SUMMARY_OFFSET + word * 2, true))
  const summary = decodeSummary(words)
  let range: [number, number] | undefined
  let checkedRange = false
  return {
    luma: data.subarray(LUMA_OFFSET, LUMA_OFFSET + WIDTH * HEIGHT),
    summary,
    estimateTemperature(x, y) {
      if (!summary || x < 0 || x >= WIDTH || y < 0 || y >= HEIGHT) return
      if (!checkedRange) {
        range = sensorRange((index) => bytes.getUint16(index * 2, true))
        checkedRange = true
      }
      if (!range) return
      const [low, high] = range
      const count = bytes.getUint16((y * WIDTH + x) * 2, true)
      return temperatureFromSensor(summary, count, low, high)
    },
  }
}

export function celsius(code: number): number {
  return code / 64 - 50
}

export function temperatureFromSensor(summary: ThermalSummary, count: number, low: number, high: number): number {
  const fraction = Math.max(0, Math.min(1, (count - low) / (high - low)))
  return celsius(summary.cold.code + fraction * (summary.hot.code - summary.cold.code))
}

export function temperatureLabel(value: number): string {
  return `${value.toFixed(1)} °C`
}

export function readingLabel(reading: TemperatureReading): string {
  return `${reading.codeRange ? '≈ ' : ''}${temperatureLabel(celsius(reading.code))}`
}

// Each video row holds two thermal rows. The Y samples correspond to the even
// thermal columns. Browser conversion can resample the odd columns as chroma.
export function unpackWebcamLuma(
  readY: (row: number, column: number) => number,
  output = new Uint8Array(WIDTH * HEIGHT),
): Uint8Array {
  for (let row = 0; row < HEIGHT; row++) {
    const videoRow = Math.floor(row / 2)
    const start = row % 2 * (WIDTH / 2)
    for (let x = 0; x < WIDTH / 2; x++) {
      output[row * WIDTH + 2 * x] = readY(videoRow, start + x)
    }
    for (let x = 1; x < WIDTH - 1; x += 2) {
      output[row * WIDTH + x] = Math.round((output[row * WIDTH + x - 1] + output[row * WIDTH + x + 1]) / 2)
    }
    output[(row + 1) * WIDTH - 1] = output[(row + 1) * WIDTH - 2]
  }
  return output
}

const IRON_STOPS = [[0, 0, 0], [38, 11, 76], [114, 22, 111], [206, 54, 57], [255, 156, 42], [255, 255, 225]]
export const PALETTES = { iron: makePalette('iron'), gray: makePalette('gray') }

function makePalette(palette: Palette): Uint8Array {
  const colors = new Uint8Array(256 * 4)
  const segments = IRON_STOPS.length - 1
  for (let level = 0; level < 256; level++) {
    const scaled = level * segments / 255
    const stop = Math.min(Math.floor(scaled), segments - 1)
    const weight = scaled - stop
    for (let channel = 0; channel < 3; channel++) {
      colors[level * 4 + channel] = palette === 'gray' ? level :
        Math.round(IRON_STOPS[stop][channel] * (1 - weight) + IRON_STOPS[stop + 1][channel] * weight)
    }
    colors[level * 4 + 3] = 255
  }
  return colors
}

export function orientPoint(
  x: number, y: number, width: number, height: number, rotation: Rotation, mirror: boolean,
): [number, number] {
  let displayX: number
  let displayY: number
  switch (rotation) {
    case 0:
      [displayX, displayY] = [x, y]
      break
    case 1:
      [displayX, displayY] = [height - 1 - y, x]
      break
    case 2:
      [displayX, displayY] = [width - 1 - x, height - 1 - y]
      break
    case 3:
      [displayX, displayY] = [y, width - 1 - x]
      break
  }
  const displayWidth = rotation % 2 === 0 ? width : height
  return [mirror ? displayWidth - 1 - displayX : displayX, displayY]
}

export function sourcePoint(
  x: number, y: number, width: number, height: number, rotation: Rotation, mirror: boolean,
): [number, number] {
  const [displayWidth, displayHeight] = rotation % 2 === 0 ? [width, height] : [height, width]
  const inverse = ((4 - rotation) % 4) as Rotation
  return orientPoint(mirror ? displayWidth - 1 - x : x, y, displayWidth, displayHeight, inverse, false)
}
