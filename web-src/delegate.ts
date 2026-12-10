export type DelegateState = { delegate: 'CPU' | 'GPU'; failures: number }
export type Outcome = 'initError' | 'detectError' | 'success'

export function nextDelegate(state: DelegateState, outcome: Outcome): DelegateState {
  if (state.delegate === 'GPU') return state
  if (outcome === 'initError' || (outcome === 'detectError' && state.failures >= 2)) {
    return { delegate: 'GPU', failures: 0 }
  }
  return { delegate: 'CPU', failures: outcome === 'success' ? 0 : state.failures + 1 }
}
