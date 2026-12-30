import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { estimateLiveSensor } from '../src/live-sensor.ts'
import { decodeLiveSummary } from '../src/live-thermal.ts'
import {
  celsius, decodeRawFrame, FRAME_BYTES, HEIGHT, orientPoint, PALETTES, sourcePoint, unpackWebcamLuma, WIDTH,
} from '../src/thermal.ts'

const raw = readFileSync(new URL('../../tests/fixtures/mini2plus-v2.raw', import.meta.url))

test('decodes both reference frames at their original offsets', () => {
  const first = decodeRawFrame(raw.subarray(0, FRAME_BYTES))
  const second = decodeRawFrame(raw.subarray(FRAME_BYTES))
  assert.deepEqual(first.summary, {
    hot: { x: 97, y: 115, code: 4619 },
    cold: { x: 161, y: 176, code: 4283 },
  })
  assert.deepEqual(second.summary, {
    hot: { x: 95, y: 115, code: 4557 },
    cold: { x: 161, y: 169, code: 4212 },
  })
  assert.deepEqual(first.luma, raw.subarray(0x18800, 0x24800))
  assert.notDeepEqual(first.luma, second.luma)
  const estimate = first.estimateTemperature(100, 100)
  assert.ok(estimate >= celsius(4283) && estimate <= celsius(4619))
})

test('rejects invalid raw markers and suppresses invalid temperature readings', () => {
  const bytes = Uint8Array.from(raw.subarray(0, FRAME_BYTES))
  assert.throws(() => decodeRawFrame(bytes.subarray(1)), /176,128-byte/)
  bytes[0x18200] ^= 0xff
  assert.throws(() => decodeRawFrame(bytes), /metadata markers/)
  bytes[0x18200] ^= 0xff
  bytes.fill(0, 0, WIDTH * 2)
  assert.equal(decodeRawFrame(bytes).estimateTemperature(1, 1), undefined)
  bytes.fill(0, 0x2a804, 0x2a806)
  assert.equal(decodeRawFrame(bytes).summary, undefined)
})

test('reconstructs both thermal rows separately from each browser luminance row', () => {
  const luma = decodeRawFrame(raw.subarray(0, FRAME_BYTES)).luma
  const recovered = unpackWebcamLuma((row, column) => luma[row * WIDTH * 2 + column * 2])
  for (let row = 0; row < HEIGHT; row++) {
    for (let x = 0; x < WIDTH; x += 2) {
      const offset = row * WIDTH + x
      const next = x + 2 < WIDTH ? luma[offset + 2] : luma[offset]
      assert.equal(recovered[offset], luma[offset])
      assert.equal(recovered[offset + 1], Math.round((luma[offset] + next) / 2))
    }
  }
})

test('recovers live temperature endpoints with their conversion uncertainty', () => {
  for (let frameIndex = 0; frameIndex < 2; frameIndex++) {
    const start = frameIndex * FRAME_BYTES
    const frame = raw.subarray(start, start + FRAME_BYTES)
    const native = decodeRawFrame(frame).summary
    const luma = Uint8Array.from({ length: 8 }, (_, word) => frame[0x2a800 + word * 2])
    const chroma = Uint8Array.from({ length: 8 }, (_, word) => frame[0x2a801 + word * 2])
    assert.deepEqual(decodeLiveSummary(luma, chroma, false)?.summary, native)
    assert.deepEqual(decodeLiveSummary(luma, chroma, true)?.summary, native)

    const macos = chroma.map((byte, word) => word < 2 ? byte : (chroma[word - 2] + 3 * byte + 2) >> 2)
    const vertical = chroma.map((byte) => (byte + 1) >> 1)
    for (const converted of [macos, vertical]) {
      const live = decodeLiveSummary(luma, converted, true)?.summary
      assert.ok(live)
      for (const endpoint of ['hot', 'cold']) {
        const [low, high] = live[endpoint].codeRange ?? [live[endpoint].code, live[endpoint].code]
        assert.ok(native[endpoint].code >= low && native[endpoint].code <= high)
        assert.ok(high - low <= 256)
        if (live[endpoint].x !== undefined) {
          assert.equal(live[endpoint].x, native[endpoint].x)
          assert.equal(live[endpoint].y, native[endpoint].y)
        }
      }
    }

    assert.equal(decodeLiveSummary(luma, new Uint8Array(8).fill(128), true), undefined)
    luma[0] = 0
    assert.equal(decodeLiveSummary(luma, macos, true), undefined)
  }
})

test('live pointer estimates track raw sensor counts through chroma conversion', () => {
  for (let frameIndex = 0; frameIndex < 2; frameIndex++) {
    const start = frameIndex * FRAME_BYTES
    const payload = raw.subarray(start, start + FRAME_BYTES)
    const frame = decodeRawFrame(payload)
    const low = (x, y) => payload[(y * WIDTH + x) * 2]
    const high = (x, y) => payload[(y * WIDTH + x) * 2 + 1]
    const macos = (x, row) => x < 2 ? high(x, row * 2) :
      (high(x - 2, row * 2) + 3 * high(x, row * 2) + 2) >> 2
    const vertical = (x, row) => (high(x, row * 2) + high(x, row * 2 + 1) + 1) >> 1
    const direct = estimateLiveSensor(frame.summary, low, high, 'direct', false)
    const horizontalFilter = estimateLiveSensor(frame.summary, low, macos, 'macos', true)
    const verticalFilter = estimateLiveSensor(frame.summary, low, vertical, 'vertical', true)

    for (const [x, y] of [[0, 0], [255, 191], [97, 115], [161, 176], [40, 20], [220, 121]]) {
      const native = frame.estimateTemperature(x, y)
      assert.equal(direct(x, y), native)
      assert.ok(Math.abs(horizontalFilter(x, y) - native) < 0.15)
      assert.ok(Math.abs(verticalFilter(x, y) - native) < 0.15)
    }

    const blank = estimateLiveSensor(frame.summary, () => 0, () => 0, 'direct', false)
    assert.equal(blank(10, 10), undefined)
  }
})

test('matches native palette stops', () => {
  assert.deepEqual(Array.from(PALETTES.iron.subarray(51 * 4, 52 * 4)), [38, 11, 76, 255])
  assert.deepEqual(Array.from(PALETTES.iron.subarray(255 * 4)), [255, 255, 225, 255])
})

test('mirrors the displayed image horizontally and reverses it for pointer readings', () => {
  assert.deepEqual(orientPoint(0, 0, WIDTH, HEIGHT, 1, false), [HEIGHT - 1, 0])
  for (const rotation of [0, 1, 2, 3]) {
    const displayWidth = rotation % 2 === 0 ? WIDTH : HEIGHT
    for (const point of [[0, 0], [255, 191], [97, 115], [161, 176]]) {
      const [x, y] = orientPoint(...point, WIDTH, HEIGHT, rotation, false)
      const reflected = orientPoint(...point, WIDTH, HEIGHT, rotation, true)
      assert.deepEqual(reflected, [displayWidth - 1 - x, y])
      assert.deepEqual(sourcePoint(x, y, WIDTH, HEIGHT, rotation, false), point)
      assert.deepEqual(sourcePoint(...reflected, WIDTH, HEIGHT, rotation, true), point)
    }
  }
})
