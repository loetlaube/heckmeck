import {
  celsius, HEIGHT, orientPoint, PALETTES, readingLabel, WIDTH,
  type Palette, type Rotation, type ThermalFrame, type ThermalSummary,
} from './thermal.ts'

export interface ViewSettings {
  palette: Palette
  rotation: Rotation
  mirror: boolean
  scale: boolean
}

export type PreviewFrame = ThermalFrame | { video: HTMLVideoElement }

const vertexSource = `#version 300 es
out vec2 uv;
const vec2 corners[3] = vec2[3](vec2(-1, -1), vec2(3, -1), vec2(-1, 3));
void main() {
  vec2 position = corners[gl_VertexID];
  uv = vec2(position.x + 1.0, 1.0 - position.y) * 0.5;
  gl_Position = vec4(position, 0, 1);
}
`

const fragmentSource = `#version 300 es
precision highp float;
uniform sampler2D luma;
uniform sampler2D palette;
in vec2 uv;
out vec4 color;
void main() {
  int level = int(round(texture(luma, uv).r * 255.0));
  color = texelFetch(palette, ivec2(level, 0), 0);
}
`

function compile(gl: WebGL2RenderingContext, kind: number, source: string): WebGLShader {
  const shader = gl.createShader(kind)
  if (!shader) throw new Error('Could not allocate a WebGL shader.')
  gl.shaderSource(shader, source)
  gl.compileShader(shader)
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader) ?? 'Shader compilation failed.')
  return shader
}

function gpuPalette(): ((luma: Uint8Array, palette: Palette) => HTMLCanvasElement | undefined) | undefined {
  const canvas = document.createElement('canvas')
  canvas.width = WIDTH
  canvas.height = HEIGHT
  const gl = canvas.getContext('webgl2', { alpha: false, antialias: false })
  if (!gl) return

  const program = gl.createProgram()
  if (!program) return
  const vertex = compile(gl, gl.VERTEX_SHADER, vertexSource)
  const fragment = compile(gl, gl.FRAGMENT_SHADER, fragmentSource)
  gl.attachShader(program, vertex)
  gl.attachShader(program, fragment)
  gl.linkProgram(program)
  gl.deleteShader(vertex)
  gl.deleteShader(fragment)
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program) ?? 'Shader linking failed.')
  gl.useProgram(program)
  gl.viewport(0, 0, WIDTH, HEIGHT)

  function texture(gl: WebGL2RenderingContext, unit: number, uniform: string) {
    gl.activeTexture(gl.TEXTURE0 + unit)
    gl.bindTexture(gl.TEXTURE_2D, gl.createTexture())
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
    gl.uniform1i(gl.getUniformLocation(program, uniform), unit)
  }

  texture(gl, 0, 'luma')
  gl.texStorage2D(gl.TEXTURE_2D, 1, gl.R8, WIDTH, HEIGHT)
  texture(gl, 1, 'palette')
  gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, 256, 1)

  let previousPalette: Palette | undefined
  let lost = false
  canvas.addEventListener('webglcontextlost', () => { lost = true })
  return (luma, palette) => {
    if (lost || gl.isContextLost()) return
    if (palette !== previousPalette) {
      gl.activeTexture(gl.TEXTURE1)
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 256, 1, gl.RGBA, gl.UNSIGNED_BYTE, PALETTES[palette])
      previousPalette = palette
    }
    gl.activeTexture(gl.TEXTURE0)
    gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, WIDTH, HEIGHT, gl.RED, gl.UNSIGNED_BYTE, luma)
    gl.drawArrays(gl.TRIANGLES, 0, 3)
    return canvas
  }
}

function cpuPalette() {
  const canvas = document.createElement('canvas')
  canvas.width = WIDTH
  canvas.height = HEIGHT
  const context = canvas.getContext('2d')!
  const image = context.createImageData(WIDTH, HEIGHT)
  const pixels = new Uint32Array(image.data.buffer)
  const colors = {
    iron: new Uint32Array(PALETTES.iron.buffer),
    gray: new Uint32Array(PALETTES.gray.buffer),
  }
  return (luma: Uint8Array, palette: Palette) => {
    for (let i = 0; i < pixels.length; i++) pixels[i] = colors[palette][luma[i]]
    context.putImageData(image, 0, 0)
    return canvas
  }
}

export function previewSize(frame: PreviewFrame, rotation: Rotation): [number, number] {
  const width = 'video' in frame ? frame.video.videoWidth : WIDTH
  const height = 'video' in frame ? frame.video.videoHeight : HEIGHT
  return rotation % 2 === 0 ? [width, height] : [height, width]
}

export class Preview {
  private readonly context: CanvasRenderingContext2D
  private readonly cpu = cpuPalette()
  private readonly gpu: ReturnType<typeof gpuPalette>

  constructor(private readonly canvas: HTMLCanvasElement) {
    this.context = canvas.getContext('2d', { alpha: false })!
    try {
      this.gpu = gpuPalette()
    } catch {
      this.gpu = undefined
    }
  }

  draw(frame: PreviewFrame, settings: ViewSettings) {
    const { rotation, mirror, palette } = settings
    const thermal = 'luma' in frame
    const width = thermal ? WIDTH : frame.video.videoWidth
    const height = thermal ? HEIGHT : frame.video.videoHeight
    const [outWidth, outHeight] = previewSize(frame, rotation)
    if (!outWidth || !outHeight) return

    const density = thermal ? 3 : 1
    const canvasWidth = outWidth * density
    const canvasHeight = outHeight * density
    if (this.canvas.width !== canvasWidth) this.canvas.width = canvasWidth
    if (this.canvas.height !== canvasHeight) this.canvas.height = canvasHeight
    this.canvas.parentElement?.style.setProperty('--image-ratio', String(outWidth / outHeight))

    const ctx = this.context
    const source = thermal ? this.gpu?.(frame.luma, palette) ?? this.cpu(frame.luma, palette) : frame.video
    ctx.setTransform(density, 0, 0, density, 0, 0)
    ctx.save()
    ctx.translate(outWidth / 2, outHeight / 2)
    if (mirror) ctx.scale(-1, 1)
    ctx.rotate(rotation * Math.PI / 2)
    ctx.imageSmoothingEnabled = true
    ctx.drawImage(source, -width / 2, -height / 2)
    ctx.restore()

    if (thermal && frame.summary) this.drawTemperatures(frame.summary, settings, outWidth, outHeight)
  }

  private drawTemperatures(summary: ThermalSummary, settings: ViewSettings, width: number, height: number) {
    const ctx = this.context
    ctx.font = '6.5px ui-monospace, monospace'
    ctx.textBaseline = 'middle'
    const markers = ([[summary.hot, '#ffd28c'], [summary.cold, '#a7e9f9']] as const).flatMap(([point, color]) => {
      if (point.x === undefined || point.y === undefined) return []
      const [x, y] = orientPoint(point.x, point.y, WIDTH, HEIGHT, settings.rotation, settings.mirror)
      const label = readingLabel(point)
      const labelWidth = ctx.measureText(label).width + 6
      const labelX = x + 7 + labelWidth <= width ? x + 7 : x - labelWidth - 7
      const labelY = Math.max(1, Math.min(height - 11, y - 5))
      return [{ x, y, color, label, labelX, labelY, labelWidth }]
    })

    if (settings.scale) {
      const positions = [[width - 123, height - 27], [5, height - 27], [width - 123, 5], [5, 5]]
      const [scaleX, scaleY] = positions.find(([left, top]) => markers.every((marker) => {
        const markerLeft = Math.min(marker.x - 5, marker.labelX)
        const markerRight = Math.max(marker.x + 5, marker.labelX + marker.labelWidth)
        const markerTop = Math.min(marker.y - 5, marker.labelY)
        const markerBottom = Math.max(marker.y + 5, marker.labelY + 10)
        return markerRight < left || markerLeft > left + 118 || markerBottom < top || markerTop > top + 22
      })) ?? positions[0]
      this.drawScale(summary, settings.palette, scaleX, scaleY)
    }

    for (const { x, y, color, label, labelX, labelY, labelWidth } of markers) {
      ctx.beginPath()
      ctx.moveTo(x - 4, y)
      ctx.lineTo(x + 4, y)
      ctx.moveTo(x, y - 4)
      ctx.lineTo(x, y + 4)
      ctx.strokeStyle = '#211726'
      ctx.lineWidth = 1.8
      ctx.stroke()
      ctx.strokeStyle = color
      ctx.lineWidth = 0.7
      ctx.stroke()

      ctx.fillStyle = '#1c1524e8'
      ctx.fillRect(labelX, labelY, labelWidth, 10)
      ctx.fillStyle = color
      ctx.fillText(label, labelX + 3, labelY + 5.5)
    }
  }

  private drawScale(summary: ThermalSummary, palette: Palette, x: number, y: number) {
    const ctx = this.context
    const rampWidth = 110
    const gradient = ctx.createLinearGradient(x + 4, 0, x + 4 + rampWidth, 0)
    const table = PALETTES[palette]
    for (let level = 0; level <= 255; level += 5) {
      const offset = level * 4
      gradient.addColorStop(level / 255, `rgb(${table[offset]}, ${table[offset + 1]}, ${table[offset + 2]})`)
    }
    ctx.fillStyle = '#191320ee'
    ctx.fillRect(x, y, rampWidth + 8, 22)
    ctx.fillStyle = gradient
    ctx.fillRect(x + 4, y + 4, rampWidth, 5)
    ctx.font = '6.5px ui-monospace, monospace'
    ctx.fillStyle = '#ffffff'
    ctx.textBaseline = 'middle'
    ctx.textAlign = 'left'
    ctx.fillText(scaleLabel(summary.cold), x + 4, y + 16)
    ctx.textAlign = 'center'
    ctx.fillText('≈ °C', x + 4 + rampWidth / 2, y + 16)
    ctx.textAlign = 'right'
    ctx.fillText(scaleLabel(summary.hot), x + 4 + rampWidth, y + 16)
    ctx.textAlign = 'left'
  }
}

function scaleLabel(reading: ThermalSummary['hot']): string {
  return `${reading.codeRange ? '≈' : ''}${celsius(reading.code).toFixed(1)}`
}
