export interface CameraFraming {
  azimuth: number
  polar: number
  distance: number
  offset: [number, number, number]
}

export const MIN_DISTANCE = 0.8
export const DEFAULT_FRAMING: CameraFraming = {
  azimuth: 0,
  polar: Math.PI / 2,
  distance: 3.4,
  offset: [0, 0.2, 0],
}

export function validFraming(value: unknown): value is CameraFraming {
  if (!value || typeof value !== 'object') return false
  const f = value as Partial<CameraFraming>
  return (
    Number.isFinite(f.azimuth) &&
    typeof f.polar === 'number' &&
    f.polar > 0 &&
    f.polar < Math.PI &&
    typeof f.distance === 'number' &&
    Number.isFinite(f.distance) &&
    f.distance > 0 &&
    Array.isArray(f.offset) &&
    f.offset.length === 3 &&
    f.offset.every(Number.isFinite)
  )
}
