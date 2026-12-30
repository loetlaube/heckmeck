import assert from 'node:assert/strict'
import test from 'node:test'
import { openCamera } from '../src/camera.ts'

function mockCamera(t, getUserMedia) {
  const descriptor = Object.getOwnPropertyDescriptor(globalThis, 'navigator')
  Object.defineProperty(globalThis, 'navigator', {
    configurable: true,
    value: { mediaDevices: { getUserMedia, enumerateDevices: async () => [] } },
  })
  t.after(() => Object.defineProperty(globalThis, 'navigator', descriptor))
}

function stream(width, height) {
  return {
    getVideoTracks: () => [{
      label: 'UVC Camera',
      getSettings: () => ({ width, height }),
    }],
  }
}

test('auto-detect requests the native packed mode before opening an unnamed camera', async (t) => {
  const requests = []
  const packed = stream(256, 344)
  mockCamera(t, async ({ video }) => {
    requests.push(video)
    return packed
  })

  const input = await openCamera('', 'auto', new AbortController().signal)
  assert.equal(input.stream, packed)
  assert.equal(input.packed, true)
  assert.equal(requests.length, 1)
  assert.deepEqual(requests[0].width, { exact: 256 })
  assert.deepEqual(requests[0].height, { exact: 344 })
  assert.deepEqual(requests[0].resizeMode, { exact: 'none' })
})

test('auto-detect falls back to webcam constraints when the packed mode is unavailable', async (t) => {
  const requests = []
  const webcam = stream(1280, 720)
  mockCamera(t, async ({ video }) => {
    requests.push(video)
    if (video.height.exact === 344) throw new DOMException('Unsupported height', 'OverconstrainedError')
    return webcam
  })

  const input = await openCamera('chosen-device', 'auto', new AbortController().signal)
  assert.equal(input.stream, webcam)
  assert.equal(input.packed, false)
  assert.equal(requests.length, 2)
  assert.deepEqual(requests[1].deviceId, { exact: 'chosen-device' })
  assert.ok(requests[1].height.min > 16)
})

test('auto-detect preserves a camera permission denial', async (t) => {
  let requests = 0
  mockCamera(t, async () => {
    requests++
    throw new DOMException('Permission denied', 'NotAllowedError')
  })

  await assert.rejects(openCamera('', 'auto', new AbortController().signal), { name: 'NotAllowedError' })
  assert.equal(requests, 1)
})
