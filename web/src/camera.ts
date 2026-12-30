import {
  PACKED_HEIGHT, PREVIEW_FIRST_ROW, PREVIEW_ROWS,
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
  private planarBuffer = new Uint8Array(0)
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
      if (!visible || visible.width !== WIDTH || visible.height !== PACKED_HEIGHT ||
          !['I420', 'I420A', 'I422', 'I444', 'NV12'].includes(frame.format ?? '')) return
      const options = {
        rect: { x: visible.x, y: visible.y + PREVIEW_FIRST_ROW, width: WIDTH, height: PREVIEW_ROWS },
      }
      const size = frame.allocationSize(options)
      if (this.planarBuffer.length < size) this.planarBuffer = new Uint8Array(size)
      const [plane] = await frame.copyTo(this.planarBuffer, options)
      const luma = unpackWebcamLuma(
        (row, column) => this.planarBuffer[plane.offset + row * plane.stride + column],
        this.luma,
      )
      return { luma }
    } finally {
      frame.close()
    }
  }
}
