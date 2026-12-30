import { decodeSummary, type TemperatureReading, type ThermalSummary } from './thermal.ts'

export type LiveChroma = 'direct' | 'macos' | 'vertical'
type ChromaFilter = Exclude<LiveChroma, 'direct'>

function isCoordinate(word: number): boolean {
  return word === 3 || word === 4 || word === 6 || word === 7
}

function channelWords(
  luma: Uint8Array, chroma: Uint8Array, first: number, filter: ChromaFilter,
): number[][] {
  let sequences = [[first === 0 ? 0xffff : 0xeeee]]
  for (let word = first + 2; word < 8; word += 2) {
    const sample = chroma[word]
    sequences = sequences.flatMap((sequence) => {
      // macOS keeps the upper row and blends adjacent samples in each chroma
      // channel: round((previous + 3 * current) / 4). The alternate 4:2:0
      // conversion averages the two rows, with zeros in the padding row.
      const previous = sequence.at(-1)! >>> 8
      const low = filter === 'macos' ? Math.ceil((4 * sample - previous - 2) / 3) : 2 * sample - 1
      const high = filter === 'macos' ? Math.floor((4 * sample - previous + 1) / 3) : 2 * sample
      const candidates: number[][] = []
      for (let byte = Math.max(0, low); byte <= Math.min(255, high); byte++) {
        const value = luma[word] | (byte << 8)
        if (!isCoordinate(word) || value <= 1000) candidates.push([...sequence, value])
      }
      return candidates
    })
  }
  return sequences
}

function combineReadings(readings: TemperatureReading[]): TemperatureReading {
  const first = readings[0]
  const codes = readings.map((reading) => reading.code)
  const low = Math.min(...codes)
  const high = Math.max(...codes)
  const result: TemperatureReading = { code: (low + high) / 2 }
  if (low !== high) result.codeRange = [low, high]
  if (readings.every((reading) => reading.x === first.x && reading.y === first.y)) {
    result.x = first.x
    result.y = first.y
  }
  return result
}

export function decodeLiveSummary(
  luma: Uint8Array, chroma: Uint8Array, subsampled: boolean,
): { summary: ThermalSummary; chroma: LiveChroma } | undefined {
  if (luma.length < 8 || chroma.length < 8 || luma[0] !== 255 || luma[1] !== 238) return

  if (chroma[0] === 255 && chroma[1] === 238 && (!subsampled || chroma[3] <= 3)) {
    const summary = decodeSummary(Array.from(chroma.subarray(0, 8), (byte, word) => luma[word] | (byte << 8)))
    if (summary) return { summary, chroma: 'direct' }
    return
  }

  let filter: ChromaFilter
  if (subsampled && chroma[0] === 255 && chroma[1] === 238 && chroma[3] >= 60 && chroma[3] <= 62) {
    // The 0xee marker contributes a quarter of the next V sample. A normalized
    // x coordinate has a high byte of 0–3, so unfiltered data cannot match.
    filter = 'macos'
  } else if (subsampled && chroma[0] === 128 && chroma[1] === 119) {
    filter = 'vertical'
  } else {
    return
  }

  const evenWords = channelWords(luma, chroma, 0, filter)
  const oddWords = channelWords(luma, chroma, 1, filter)
  const summaries: ThermalSummary[] = []
  for (const even of evenWords) {
    for (const odd of oddWords) {
      const summary = decodeSummary([0xffff, 0xeeee, even[1], odd[1], even[2], odd[2], even[3], odd[3]])
      if (summary) summaries.push(summary)
    }
  }
  if (summaries.length) {
    return {
      summary: {
        hot: combineReadings(summaries.map((summary) => summary.hot)),
        cold: combineReadings(summaries.map((summary) => summary.cold)),
      },
      chroma: filter,
    }
  }
}
