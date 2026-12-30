import { estimateLiveSensor } from './live-sensor.ts'
import { decodeLiveSummary } from './live-thermal.ts'
import {
  DEVICE_MARKER_ROW, PACKED_HEIGHT, PREVIEW_FIRST_ROW, PREVIEW_ROWS, SUMMARY_ROW,
  unpackWebcamLuma, WIDTH, type ThermalFrame,
} from './thermal.ts'

export type CameraFormat = 'auto' | 'webcam' | 'packed'
export interface CameraInput {
  stream: MediaStream
  packed: boolean
  thermalDevice: boolean
}

export function thermalLabel(label: string): boolean {
  return /hik\s*camera|hikmicro|mini\s*2\s*plus|2bdf[: -]?0102/i.test(label)
}

export async function videoDevices(): Promise<MediaDeviceInfo[]> {
  const devices = await navigator.mediaDevices?.enumerateDevices() ?? []
  return devices.filter((device) => device.kind === 'videoinput' && device.deviceId)
}

export function stopStream(stream?: MediaStream): void {
  stream?.getTracks().forEach((track) => track.stop())
}

export async function openCamera(
  deviceId: string, format: CameraFormat, signal: AbortSignal,
): Promise<CameraInput> {
  const media = navigator.mediaDevices
  if (!media?.getUserMedia) throw new Error('Camera access requires HTTPS or localhost in a supported browser.')

  let stream: MediaStream | undefined
  try {
    const exactDevice = (id: string) => id ? { deviceId: { exact: id } } : {}
    const packed = (id: string) => {
      const video: MediaTrackConstraints & { resizeMode: ConstrainDOMString } = {
        ...exactDevice(id),
        width: { exact: WIDTH },
        height: { exact: PACKED_HEIGHT },
        frameRate: { ideal: 25 },
        resizeMode: { exact: 'none' },
      }
      return media.getUserMedia({ audio: false, video })
    }
    const normal = (id: string) => media.getUserMedia({
      audio: false,
      video: {
        ...exactDevice(id),
        width: { ideal: 1280 },
        // The Mini2Plus also advertises a 5521×16 mode that crashes Firefox.
        height: { min: 64, ideal: 720 },
      },
    })

    if (format === 'auto' && !deviceId) {
      const known = (await videoDevices().catch(() => [])).find((device) => thermalLabel(device.label))
      signal.throwIfAborted()
      if (known) deviceId = known.deviceId
    }

    if (format !== 'webcam') {
      try {
        stream = await packed(deviceId)
        signal.throwIfAborted()
      } catch (error) {
        signal.throwIfAborted()
        const unsupported = error instanceof DOMException &&
          (error.name === 'OverconstrainedError' || error.name === 'NotFoundError')
        if (format === 'packed' || !unsupported) throw error
      }
      if (stream) {
        const { width, height } = stream.getVideoTracks()[0].getSettings()
        if (format === 'packed' || width === undefined || height === undefined ||
            (width === WIDTH && height === PACKED_HEIGHT)) {
          return { stream, packed: true, thermalDevice: true }
        }
        stopStream(stream)
        stream = undefined
      }
    }

    stream = await normal(deviceId)
    signal.throwIfAborted()
    const track = stream.getVideoTracks()[0]
    const { width, height } = track.getSettings()
    const packedSize = format === 'auto' && width === WIDTH && height === PACKED_HEIGHT
    return {
      stream,
      packed: packedSize,
      thermalDevice: format === 'auto' && (packedSize || thermalLabel(track.label)),
    }
  } catch (error) {
    stopStream(stream)
    throw error
  }
}

export function cameraError(error: unknown): string {
  if (error instanceof DOMException) {
    switch (error.name) {
      case 'NotAllowedError':
      case 'SecurityError':
        return 'Camera access was denied. Check this site’s camera permission and the browser’s camera access in system settings.'
      case 'NotFoundError':
        return 'No camera was found. Connect a camera and try again.'
      case 'NotReadableError':
      case 'AbortError':
        return 'The camera could not start. Close other camera apps and try again.'
      case 'OverconstrainedError':
        return 'This camera did not offer the requested format. Try Auto-detect or Standard webcam.'
    }
  }
  return error instanceof Error ? error.message : 'The camera could not start.'
}

export class PackedPreviewReader {
  private readonly luma = new Uint8Array(WIDTH * PREVIEW_ROWS * 2)
  private readonly planarBuffers = [new Uint8Array(0), new Uint8Array(0)]
  private nextBuffer = 0
  private usePlanar = typeof VideoFrame !== 'undefined'
  private readonly context: CanvasRenderingContext2D

  constructor() {
    const canvas = document.createElement('canvas')
    canvas.width = WIDTH
    canvas.height = PREVIEW_ROWS
    this.context = canvas.getContext('2d', { willReadFrequently: true })!
  }

  async read(video: HTMLVideoElement, timestamp: number): Promise<ThermalFrame> {
    if (this.usePlanar) {
      try {
        const result = await this.readPlanar(video, timestamp)
        if (result) return result
      } catch {
        // Some browser/OS combinations expose an RGB or opaque frame.
      }
      this.usePlanar = false
    }

    this.context.drawImage(video, 0, PREVIEW_FIRST_ROW, WIDTH, PREVIEW_ROWS, 0, 0, WIDTH, PREVIEW_ROWS)
    const rgba = this.context.getImageData(0, 0, WIDTH, PREVIEW_ROWS).data
    const luma = unpackWebcamLuma((row, column) => {
      const i = (row * WIDTH + column) * 4
      return Math.round(0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2])
    }, this.luma)
    return { luma }
  }

  private async readPlanar(video: HTMLVideoElement, timestamp: number) {
    const frame = new VideoFrame(video, { timestamp })
    try {
      const visible = frame.visibleRect
      const format = frame.format
      if (!visible || visible.width !== WIDTH || visible.height !== PACKED_HEIGHT ||
          !['I420', 'I420A', 'I422', 'I444', 'NV12'].includes(format ?? '')) return
      const options = {
        rect: { x: visible.x, y: visible.y, width: WIDTH, height: SUMMARY_ROW + 2 },
      }
      const size = frame.allocationSize(options)
      // The displayed frame can still answer pointer events while the next
      // asynchronous copy is filling this reader's other buffer.
      const slot = this.nextBuffer
      this.nextBuffer = (slot + 1) % this.planarBuffers.length
      let buffer = this.planarBuffers[slot]
      if (buffer.length < size) buffer = this.planarBuffers[slot] = new Uint8Array(size)
      const [y, u, v] = await frame.copyTo(buffer, options)
      const readLow = (x: number, row: number) => buffer[y.offset + row * y.stride + x]
      const luma = unpackWebcamLuma(
        (row, column) => readLow(column, PREVIEW_FIRST_ROW + row),
        this.luma,
      )
      if (format === 'I444' || readLow(0, DEVICE_MARKER_ROW) !== 0xdd || readLow(1, DEVICE_MARKER_ROW) !== 0xbb) {
        return { luma }
      }

      const readHigh = format === 'NV12'
        ? (x: number, row: number) => buffer[u.offset + row * u.stride + x]
        : (x: number, row: number) => {
          const plane = x % 2 === 0 ? u : v
          return buffer[plane.offset + row * plane.stride + (x >> 1)]
        }
      const subsampled = format !== 'I422'
      const chromaRow = subsampled ? SUMMARY_ROW / 2 : SUMMARY_ROW
      const low = Uint8Array.from({ length: 8 }, (_, x) => readLow(x, SUMMARY_ROW))
      const high = Uint8Array.from({ length: 8 }, (_, x) => readHigh(x, chromaRow))
      if (high[0] === 128 && high[1] === 119) {
        const padding = y.offset + (SUMMARY_ROW + 1) * y.stride
        if (buffer.subarray(padding, padding + 8).some((value) => value !== 0)) return { luma }
      }
      const decoded = decodeLiveSummary(low, high, subsampled)
      if (!decoded) return { luma }
      const { summary, chroma } = decoded
      return { luma, summary, estimateTemperature: estimateLiveSensor(summary, readLow, readHigh, chroma, subsampled) }
    } finally {
      frame.close()
    }
  }
}
