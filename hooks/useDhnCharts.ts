import { useState, useEffect, useCallback, useRef } from 'react'
import NetInfo, { type NetInfoState } from '@react-native-community/netinfo'
import {
  fetchManifest,
  getVisibleCharts,
  type DhnManifest,
  type DhnChart,
} from '../lib/dhnManifest'
import { getMaxZoomForConnection, temAcessoDHN } from '../lib/tiles'

const DEBOUNCE_MS = 400
const MAX_VISIBLE_CHARTS = 10

export interface UseDhnChartsResult {
  manifest: DhnManifest | null
  visibleCharts: DhnChart[]
  loading: boolean
  connectionType: string
  maxZoomForConnection: number
  onViewportChange: (bounds: { minLon: number; minLat: number; maxLon: number; maxLat: number }, zoom: number) => void
}

/**
 * Hook que gerencia cartas DHN dinâmicas:
 * - Busca manifesto na montagem
 * - Monitora viewport via callback do MapCanvas
 * - Limita zoom conforme conexão
 * - Retorna apenas cartas visíveis e dentro do zoom permitido
 */
export function useDhnCharts(): UseDhnChartsResult {
  const [manifest, setManifest] = useState<DhnManifest | null>(null)
  const [visibleCharts, setVisibleCharts] = useState<DhnChart[]>([])
  const [loading, setLoading] = useState(true)
  const [connectionType, setConnectionType] = useState<string>('wifi')
  const debounceTimer = useRef<ReturnType<typeof setTimeout> | null>(null)
  const manifestRef = useRef<DhnManifest | null>(null)

  // 1. Buscar manifesto + observar conexão
  useEffect(() => {
    if (!temAcessoDHN()) {
      setLoading(false)
      return
    }

    fetchManifest().then(m => {
      manifestRef.current = m
      setManifest(m)
      setLoading(false)
    })

    const unsubscribe = NetInfo.addEventListener((state: NetInfoState) => {
      setConnectionType(state.type ?? 'unknown')
    })

    return () => unsubscribe()
  }, [])

  // 2. Callback chamado pelo MapCanvas quando a região muda
  const onViewportChange = useCallback((
    bounds: { minLon: number; minLat: number; maxLon: number; maxLat: number },
    zoom: number
  ) => {
    if (!manifestRef.current) return

    if (debounceTimer.current) clearTimeout(debounceTimer.current)
    debounceTimer.current = setTimeout(() => {
      const raw = getVisibleCharts(manifestRef.current!, bounds, zoom)
      const limited = raw.length > MAX_VISIBLE_CHARTS
        ? raw.slice(0, MAX_VISIBLE_CHARTS)
        : raw
      setVisibleCharts(limited)
    }, DEBOUNCE_MS)
  }, [])

  return {
    manifest,
    visibleCharts,
    loading,
    connectionType,
    maxZoomForConnection: getMaxZoomForConnection(connectionType),
    onViewportChange,
  }
}
