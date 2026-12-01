import { getManifestUrl } from './tiles'
import { getConfig, setConfig } from './db'

export interface DhnChart {
  id: string
  name: string
  bbox: [number, number, number, number] // [minLon, minLat, maxLon, maxLat]
  minZoom: number
  maxZoom: number
}

export interface DhnManifest {
  version: number
  generatedAt: string
  chartCount: number
  charts: DhnChart[]
}

const CACHE_KEY = 'dhn_manifest_cache'
const CACHE_TTL_MS = 24 * 60 * 60 * 1000 // 24h

let manifestCache: DhnManifest | null = null

/**
 * Busca o manifesto de cartas DHN do servidor.
 * Usa cache em SQLite (24h) + cache em memória para a sessão.
 */
export async function fetchManifest(): Promise<DhnManifest | null> {
  // 1. Cache em memória
  if (manifestCache) return manifestCache

  // 2. Cache em SQLite
  const cached = getConfig(CACHE_KEY)
  if (cached) {
    try {
      const parsed: DhnManifest = JSON.parse(cached)
      if (Date.now() - new Date(parsed.generatedAt).getTime() < CACHE_TTL_MS) {
        manifestCache = parsed
        return parsed
      }
    } catch {
      // cache corrompido — ignora
    }
  }

  // 3. Buscar do servidor
  const url = getManifestUrl()
  if (!url) return null

  try {
    const res = await fetch(url, { signal: AbortSignal.timeout(10000) })
    if (!res.ok) return null

    const data: DhnManifest = await res.json()
    if (!data.charts || !Array.isArray(data.charts)) return null

    manifestCache = data
    setConfig(CACHE_KEY, JSON.stringify(data))
    return data
  } catch {
    // sem conexão — retorna cache mesmo que expirado
    if (cached) {
      try { manifestCache = JSON.parse(cached) } catch { /* ignore */ }
    }
    return manifestCache
  }
}

/**
 * Retorna manifesto cacheado (síncrono). Útil para UI que já carregou.
 */
export function getCachedManifest(): DhnManifest | null {
  return manifestCache
}

/**
 * Calcula quais cartas são visíveis no viewport atual.
 * Retorna apenas cartas cujo bbox intersecta com os bounds do mapa.
 */
export function getVisibleCharts(
  manifest: DhnManifest,
  bounds: { minLon: number; minLat: number; maxLon: number; maxLat: number },
  zoom: number
): DhnChart[] {
  return manifest.charts.filter(chart => {
    // Verificar zoom
    if (zoom < chart.minZoom || zoom > chart.maxZoom) return false

    // Verificar intersection de bbox
    // Dois retângulos intersectam se nenhum está completamente ao lado do outro
    const noOverlap =
      chart.bbox[2] < bounds.minLon ||  // chart.maxLon < bounds.minLon
      chart.bbox[0] > bounds.maxLon ||  // chart.minLon > bounds.maxLon
      chart.bbox[3] < bounds.minLat ||  // chart.maxLat < bounds.minLat
      chart.bbox[1] > bounds.maxLat     // chart.minLat > bounds.maxLat

    return !noOverlap
  })
}

/**
 * Limpa cache (útil no logout).
 */
export function clearManifestCache(): void {
  manifestCache = null
}
