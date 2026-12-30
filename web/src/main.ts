import './style.css'
import sampleUrl from '../../tests/fixtures/mini2plus-v2.raw?url'
import {
  cameraError, openCamera, PackedPreviewReader, stopStream, videoDevices, type CameraFormat,
} from './camera.ts'
import { Preview, previewSize, type PreviewFrame, type ViewSettings } from './preview.ts'
import {
  celsius, decodeRawFrame, FRAME_BYTES, HEIGHT, PACKED_HEIGHT, readingLabel, sourcePoint, temperatureLabel, WIDTH,
  type Rotation, type ThermalFrame,
} from './thermal.ts'

function element<T extends HTMLElement>(id: string): T {
  return document.getElementById(id) as T
}

const canvas = element<HTMLCanvasElement>('preview')
const preview = new Preview(canvas)
const image = element('image')
const stageMessage = element('stage-message')
const stage = document.querySelector<HTMLElement>('.stage-inner')!
stage.tabIndex = -1
const imageTitle = element('image-title')
const imageDetail = element('image-detail')
const cameraAction = element<HTMLButtonElement>('camera-action')
const openRecording = element<HTMLButtonElement>('open-recording')
const fileInput = element<HTMLInputElement>('recording-file')
const sampleButton = element<HTMLButtonElement>('load-sample')
const device = element<HTMLSelectElement>('device')
const deviceNote = element('device-note')
const format = element<HTMLSelectElement>('camera-format')
const snapshot = element<HTMLButtonElement>('snapshot')
const timeline = element('timeline')
const frameIndex = element<HTMLInputElement>('frame-index')
const previous = element<HTMLButtonElement>('previous-frame')
const next = element<HTMLButtonElement>('next-frame')
const frameCount = element('frame-count')
const palette = document.querySelector<HTMLFieldSetElement>('.palette-controls')!
const mirror = element<HTMLInputElement>('mirror')
const scale = element<HTMLInputElement>('show-scale')
const pointer = element<HTMLInputElement>('show-pointer')
const rotate = element<HTMLButtonElement>('rotate')
const reading = element('pointer-reading')
const temperatures = element('temperatures')
const temperatureNote = element('temperature-note')
const sourceStatus = element('source-status')
const liveDetail = element('live-detail')
const notice = element('notice')
const hideControls = element<HTMLButtonElement>('hide-controls')
const restoreControls = element<HTMLButtonElement>('restore-controls')

type Mode = 'loading' | 'recording' | 'starting' | 'live' | 'disconnected' | 'idle'
interface Recording {
  file: Blob
  name: string
  sample: boolean
  index: number
}

interface Preferences extends ViewSettings {
  pointer: boolean
  format: CameraFormat
}

const preferenceKey = 'heckmeck.web.preferences'
function loadPreferences(): Preferences {
  let stored: Partial<Preferences> = {}
  try {
    stored = JSON.parse(localStorage.getItem(preferenceKey) ?? '{}') ?? {}
  } catch {
    // The preview also works when storage is disabled.
  }
  return {
    palette: stored.palette === 'gray' ? 'gray' : 'iron',
    rotation: [0, 1, 2, 3].includes(stored.rotation ?? -1) ? stored.rotation! : 0,
    mirror: stored.mirror === true,
    scale: stored.scale !== false,
    pointer: stored.pointer === true,
    format: stored.format === 'packed' || stored.format === 'webcam' ? stored.format : 'auto',
  }
}

const settings = loadPreferences()
function savePreferences() {
  try {
    localStorage.setItem(preferenceKey, JSON.stringify(settings))
  } catch {
    // Settings remain available for this session.
  }
}

let mode: Mode = 'loading'
let recording: Recording | undefined
let currentFrame: PreviewFrame | undefined
let sourceRequest = 0
let frameRequest = 0
let camera: AbortController | undefined
let connectedDevice = ''
let connectedLabel = ''
let reconnectingDevice = ''
let reconnectingLabel = ''
let deviceRequest = 0
let cameraWidth = 0
let cameraHeight = 0
let cameraName = ''
let liveMessage = ''
let pointerPosition: { x: number; y: number } | undefined
let cleanView = false
let revealTimer = 0
let snapshotTimer = 0

function showNotice(message = '') {
  notice.textContent = message
  notice.hidden = !message
}

function showFrame(frame?: PreviewFrame) {
  currentFrame = frame
  image.hidden = !frame
  stageMessage.hidden = !!frame
  snapshot.disabled = !frame
  draw()
  syncTemperatures(frame && 'luma' in frame ? frame : undefined)
}

function draw() {
  if (currentFrame) preview.draw(currentFrame, settings)
  updatePointer()
}

function syncTemperatures(frame?: ThermalFrame) {
  const summary = frame?.summary
  temperatures.hidden = !summary
  temperatureNote.hidden = !!summary && mode !== 'live'
  scale.disabled = !summary
  pointer.disabled = !summary || !frame.estimateTemperature
  scale.checked = !scale.disabled && settings.scale
  pointer.checked = !pointer.disabled && settings.pointer
  if (summary) {
    for (const [id, point] of [['maximum', summary.hot], ['minimum', summary.cold]] as const) {
      const value = element(id)
      value.textContent = readingLabel(point)
      const range = point.codeRange?.map((code) => celsius(code).toFixed(1))
      value.title = range ? `Possible range ${range[0]}–${range[1]} °C` : ''
    }
    if (mode === 'live') {
      const estimated = !!summary.hot.codeRange || !!summary.cold.codeRange
      const rangeNote = estimated ? 'Video conversion adds up to ±2 °C of uncertainty to min/max.' : 'Camera-reported range.'
      const pointerNote = pointer.disabled ? 'This stream has no pointer readings.' : 'Pointer temperatures are estimated from sensor counts.'
      temperatureNote.textContent = `${rangeNote} ${pointerNote}`
    } else {
      temperatureNote.textContent = ''
    }
  } else if (mode === 'live') {
    temperatureNote.textContent = 'Temperature summary unavailable in this camera stream.'
  } else if (mode === 'recording') {
    temperatureNote.textContent = 'No temperature summary for this frame.'
  } else {
    temperatureNote.textContent = 'Open a raw recording for temperature readings.'
  }
}

function syncInterface() {
  const wantsCamera = mode === 'starting' || mode === 'live' || mode === 'disconnected'
  const inRecording = mode === 'recording' && recording
  const states: Record<Mode, string> = {
    loading: 'Loading sample',
    idle: 'Camera off',
    recording: recording?.sample ? 'Sample recording' : 'Recording',
    starting: 'Connecting',
    live: 'Live camera',
    disconnected: 'Disconnected',
  }
  sourceStatus.textContent = states[mode]
  sourceStatus.dataset.state = mode
  cameraAction.textContent = wantsCamera ? 'Stop camera' : 'Start camera'
  timeline.hidden = !inRecording
  liveDetail.hidden = mode !== 'live'
  sampleButton.hidden = !!inRecording && inRecording.sample
  palette.disabled = mode === 'live' && !!currentFrame && 'video' in currentFrame
  if (inRecording) {
    imageTitle.textContent = inRecording.name
    imageDetail.textContent = 'Mini2Plus V2 · Raw capture'
  } else if (mode === 'live') {
    imageTitle.textContent = cameraName
    imageDetail.textContent = currentFrame && 'luma' in currentFrame ? 'Mini2Plus V2 · Packed camera stream' : 'Standard webcam'
    liveDetail.textContent = liveMessage
  } else {
    imageTitle.textContent = 'Preview'
    imageDetail.textContent = 'Camera or raw recording'
    stageMessage.textContent = {
      loading: 'Loading the sample recording…',
      starting: 'Waiting for camera frames…',
      disconnected: 'Waiting for the camera to reconnect…',
      live: 'Waiting for camera frames…',
      recording: 'Loading frame…',
      idle: 'Start a camera or open a raw recording.',
    }[mode]
  }
}

async function selectFrame(index: number) {
  if (mode !== 'recording' || !recording) return
  const request = ++frameRequest
  const selection = recording
  snapshot.disabled = true
  const count = selection.file.size / FRAME_BYTES
  selection.index = Math.min(count - 1, Math.max(0, index))
  frameIndex.max = String(count)
  frameIndex.value = String(selection.index + 1)
  frameIndex.disabled = count < 2
  frameIndex.setAttribute('aria-valuetext', `Frame ${selection.index + 1} of ${count}`)
  frameCount.textContent = `${selection.index + 1} / ${count}`
  previous.disabled = selection.index === 0
  next.disabled = selection.index === count - 1
  try {
    const start = selection.index * FRAME_BYTES
    const bytes = await selection.file.slice(start, start + FRAME_BYTES).arrayBuffer()
    if (request !== frameRequest || mode !== 'recording' || recording !== selection) return
    const frame = decodeRawFrame(new Uint8Array(bytes))
    showFrame(frame)
  } catch (error) {
    if (request !== frameRequest || mode !== 'recording' || recording !== selection) return
    showFrame()
    stageMessage.textContent = error instanceof Error ? error.message : 'This frame could not be read.'
  }
}

function openRaw(file: Blob, name: string, sample = false) {
  if (file.size === 0 || file.size % FRAME_BYTES !== 0) {
    showNotice('Choose a raw Mini2Plus V2 recording with complete 176,128-byte frames.')
    return
  }
  ++sourceRequest
  closeCamera()
  recording = { file, name, sample, index: 0 }
  restoreRecording()
}

function restoreRecording(message = '') {
  mode = recording ? 'recording' : 'idle'
  showFrame()
  syncInterface()
  stageMessage.textContent = recording ? 'Loading frame…' : 'Start a camera or open a raw recording.'
  showNotice(message)
  if (recording) void selectFrame(recording.index)
}

async function loadSample() {
  const request = ++sourceRequest
  showNotice()
  try {
    const response = await fetch(sampleUrl)
    if (!response.ok) throw new Error('The sample recording could not be loaded.')
    const file = await response.blob()
    if (request !== sourceRequest) return
    openRaw(file, 'Sample recording', true)
  } catch {
    if (request !== sourceRequest) return
    if (mode === 'loading') mode = 'idle'
    syncInterface()
    showNotice('The sample recording could not be loaded. Open a raw file or start a camera.')
  }
}

function closeCamera() {
  camera?.abort()
  camera = undefined
}

async function refreshDevices(): Promise<MediaDeviceInfo[]> {
  const request = ++deviceRequest
  const devices = await videoDevices().catch(() => [])
  if (request !== deviceRequest) return []
  const selected = device.value
  device.replaceChildren(new Option('Default camera', ''))
  for (const [index, input] of devices.entries()) {
    device.add(new Option(input.label || `Camera ${index + 1}`, input.deviceId))
  }
  deviceNote.hidden = devices.length > 0
  if (selected && devices.some((input) => input.deviceId === selected)) device.value = selected
  return devices
}

async function startCamera(deviceId = device.value, reconnect = false) {
  ++sourceRequest
  closeCamera()
  const controller = new AbortController()
  const { signal } = controller
  camera = controller
  mode = 'starting'
  showFrame()
  syncInterface()
  showNotice()

  try {
    const input = await openCamera(deviceId, settings.format, signal)
    if (signal.aborted) {
      stopStream(input.stream)
      return
    }

    const video = document.createElement('video')
    video.muted = true
    video.playsInline = true
    video.srcObject = input.stream
    let cancelFrame = () => {}
    signal.addEventListener('abort', () => {
      cancelFrame()
      stopStream(input.stream)
      video.pause()
      video.srcObject = null
    }, { once: true })

    const track = input.stream.getVideoTracks()[0]
    connectedDevice = track.getSettings().deviceId || deviceId
    connectedLabel = track.label
    void refreshDevices()
    track.addEventListener('ended', () => {
      if (signal.aborted) return
      reconnectingDevice = connectedDevice
      reconnectingLabel = connectedLabel
      closeCamera()
      mode = 'disconnected'
      showFrame()
      syncInterface()
      void refreshDevices()
    }, { once: true })
    await video.play()
    if (signal.aborted) return

    cameraName = track.label || 'Camera'
    const reader = input.packed ? new PackedPreviewReader() : undefined
    let lastTime = -1
    let rendered = false
    const onFrame = async (timestamp: number) => {
      if (signal.aborted) return
      if (video.readyState >= HTMLMediaElement.HAVE_CURRENT_DATA) {
        try {
          const width = video.videoWidth
          const height = video.videoHeight
          if (reader && (width !== WIDTH || height !== PACKED_HEIGHT)) {
            throw new Error('The browser changed the packed camera resolution. Try Standard webcam.')
          }
          if (reader) {
            const frame = await reader.read(video, Math.round(timestamp * 1000))
            if (signal.aborted) return
            currentFrame = frame
          } else {
            currentFrame = { video }
          }
          if (!rendered || cameraWidth !== width || cameraHeight !== height) {
            rendered = true
            cameraWidth = width
            cameraHeight = height
            mode = 'live'
            liveMessage = reader ? '256 × 192 thermal preview · 256 × 344 camera input' :
              `${width} × ${height} camera input`
            if (input.thermalDevice && !reader) {
              showNotice('The browser did not expose the 256 × 344 packed mode. Showing standard video.')
            }
            showFrame(currentFrame)
            syncInterface()
          } else {
            draw()
            if ('luma' in currentFrame) syncTemperatures(currentFrame)
          }
        } catch (error) {
          closeCamera()
          restoreRecording(cameraError(error))
          return
        }
      }
      scheduleFrame()
    }
    const scheduleFrame = () => {
      if (typeof video.requestVideoFrameCallback === 'function') {
        const handle = video.requestVideoFrameCallback((_, metadata) => { void onFrame(metadata.mediaTime) })
        cancelFrame = () => video.cancelVideoFrameCallback(handle)
      } else {
        const handle = requestAnimationFrame(() => {
          if (video.currentTime === lastTime) {
            scheduleFrame()
          } else {
            lastTime = video.currentTime
            void onFrame(lastTime)
          }
        })
        cancelFrame = () => cancelAnimationFrame(handle)
      }
    }
    scheduleFrame()
  } catch (error) {
    if (signal.aborted) return
    closeCamera()
    if (reconnect && error instanceof DOMException && error.name === 'NotFoundError') {
      mode = 'disconnected'
      syncInterface()
    } else {
      restoreRecording(cameraError(error))
    }
  }
}

function updatePointer() {
  reading.hidden = true
  if (!settings.pointer || !pointerPosition || !currentFrame || !('luma' in currentFrame) ||
      !currentFrame.estimateTemperature || cleanView) return
  const { x, y } = pointerPosition
  const rect = canvas.getBoundingClientRect()
  if (x < rect.left || y < rect.top || x >= rect.right || y >= rect.bottom) return
  const [width, height] = previewSize(currentFrame, settings.rotation)
  const [sourceX, sourceY] = sourcePoint(
    Math.floor((x - rect.left) / rect.width * width),
    Math.floor((y - rect.top) / rect.height * height),
    WIDTH, HEIGHT, settings.rotation, settings.mirror,
  )
  const temperature = currentFrame.estimateTemperature(sourceX, sourceY)
  if (temperature === undefined) return
  reading.textContent = `≈ ${temperatureLabel(temperature)}`
  reading.hidden = false
  reading.style.left = `${Math.min(x - rect.left + 12, Math.max(0, rect.width - reading.offsetWidth - 4))}px`
  reading.style.top = `${Math.max(4, y - rect.top - reading.offsetHeight - 8)}px`
}

function revealControls() {
  if (!cleanView) return
  document.body.classList.add('controls-visible')
  clearTimeout(revealTimer)
  revealTimer = window.setTimeout(() => document.body.classList.remove('controls-visible'), 2400)
}

function setCleanView(enabled: boolean) {
  cleanView = enabled
  clearTimeout(revealTimer)
  document.body.classList.toggle('capture-view', enabled)
  document.body.classList.remove('controls-visible')
  restoreControls.hidden = !enabled
  hideControls.setAttribute('aria-expanded', String(!enabled))
  restoreControls.setAttribute('aria-expanded', String(!enabled))
  const focusTarget = enabled ? stage : hideControls
  focusTarget.focus({ preventScroll: true })
  requestAnimationFrame(updatePointer)
}

function downloadSnapshot() {
  if (!currentFrame) return
  const source = mode === 'recording' && recording ? `frame-${recording.index + 1}` : 'camera'
  canvas.toBlob((blob) => {
    if (!blob) {
      showNotice('The snapshot could not be saved.')
      return
    }
    const url = URL.createObjectURL(blob)
    const link = document.createElement('a')
    link.href = url
    link.download = `heckmeck-${source}-${new Date().toISOString().replaceAll(':', '-')}.png`
    link.click()
    window.setTimeout(() => URL.revokeObjectURL(url), 1000)
    snapshot.textContent = 'PNG saved'
    clearTimeout(snapshotTimer)
    snapshotTimer = window.setTimeout(() => { snapshot.textContent = 'Save PNG' }, 1600)
  }, 'image/png')
}

document.querySelector<HTMLInputElement>(`[name="palette"][value="${settings.palette}"]`)!.checked = true
mirror.checked = settings.mirror
format.value = settings.format
element('angle').textContent = `${settings.rotation * 90}°`

palette.addEventListener('change', (event) => {
  const value = (event.target as HTMLInputElement).value
  settings.palette = value === 'gray' ? 'gray' : 'iron'
  savePreferences()
  draw()
})
for (const [input, key] of [[mirror, 'mirror'], [scale, 'scale'], [pointer, 'pointer']] as const) {
  input.addEventListener('change', () => {
    settings[key] = input.checked
    savePreferences()
    draw()
  })
}
rotate.addEventListener('click', () => {
  settings.rotation = ((settings.rotation + 1) % 4) as Rotation
  element('angle').textContent = `${settings.rotation * 90}°`
  savePreferences()
  draw()
})
image.addEventListener('pointermove', (event) => {
  pointerPosition = { x: event.clientX, y: event.clientY }
  updatePointer()
})
image.addEventListener('pointerleave', () => {
  pointerPosition = undefined
  updatePointer()
})
format.addEventListener('change', () => {
  settings.format = format.value as CameraFormat
  savePreferences()
  if (camera || mode === 'disconnected') void startCamera()
})
device.addEventListener('change', () => {
  if (camera || mode === 'disconnected') void startCamera()
})
cameraAction.addEventListener('click', () => {
  if (camera || mode === 'disconnected') {
    ++sourceRequest
    closeCamera()
    restoreRecording()
  } else {
    void startCamera()
  }
})
navigator.mediaDevices?.addEventListener('devicechange', async () => {
  const devices = await refreshDevices()
  if (mode !== 'disconnected') return
  const returning = devices.find((input) => input.deviceId === reconnectingDevice) ??
    devices.find((input) => reconnectingLabel && input.label === reconnectingLabel)
  if (returning) void startCamera(returning.deviceId, true)
})
document.addEventListener('visibilitychange', () => {
  if (!document.hidden) void refreshDevices()
})
openRecording.addEventListener('click', () => fileInput.click())
fileInput.addEventListener('change', () => {
  const file = fileInput.files?.[0]
  if (file) openRaw(file, file.name)
  fileInput.value = ''
})
sampleButton.addEventListener('click', () => { void loadSample() })
previous.addEventListener('click', () => { if (recording) void selectFrame(recording.index - 1) })
next.addEventListener('click', () => { if (recording) void selectFrame(recording.index + 1) })
frameIndex.addEventListener('input', () => { void selectFrame(frameIndex.valueAsNumber - 1) })
snapshot.addEventListener('click', downloadSnapshot)
hideControls.addEventListener('click', () => setCleanView(true))
restoreControls.addEventListener('click', () => setCleanView(false))
for (const event of ['pointermove', 'pointerdown'] as const) {
  document.addEventListener(event, revealControls, { passive: true })
}
document.addEventListener('keydown', (event) => {
  if (cleanView && event.key === 'Escape') setCleanView(false)
})
window.addEventListener('pagehide', () => {
  if (!camera && mode !== 'disconnected') return
  closeCamera()
  restoreRecording()
})

syncInterface()
void refreshDevices()
void loadSample()
