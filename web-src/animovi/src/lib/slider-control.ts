export interface SliderControl<K extends string> {
  key: K
  label: string
  min: number
  max: number
  step: number
  initial: number
  unit: string
}

export function restoreControls<K extends string>(controls: readonly SliderControl<K>[], saved?: Partial<Record<K, number>>) {
  return Object.fromEntries(controls.map(({ key, min, max, step, initial }) => {
    const value = saved?.[key]
    const valid = typeof value === 'number' && value >= min && value <= max
      && value === Math.round(value / step) / (1 / step)
    return [key, valid ? value : initial]
  })) as Record<K, number>
}
