import { clamp, inverseLerp } from 'three/src/math/MathUtils.js'
import type { FaceFrame } from '../solver/face-frame'

export type Face = Pick<NonNullable<FaceFrame['face']>, 'blendshapes' | 'gaze'>
const blinkRange = { open: 0.3, closed: 0.5 }
function blink(raw: number | undefined) {
  return raw === undefined ? undefined : clamp(inverseLerp(blinkRange.open, blinkRange.closed, raw), 0, 1)
}

function joy(face: Face) {
  // Mouth smile separates laughs from neutral blinks; eye squint is high in both.
  const mean = ((face.blendshapes.mouthSmileLeft ?? 0) + (face.blendshapes.mouthSmileRight ?? 0)) / 2
  return clamp(inverseLerp(0.3, 0.6, mean), 0, 1)
}

const sides = ['Left', 'Right'] as const
export const blendshapeNames = [
  'browInnerUp',
  'cheekPuff',
  'jawForward',
  'jawOpen',
  'mouthClose',
  'mouthFunnel',
  'mouthPucker',
  'mouthRollLower',
  'mouthRollUpper',
  'mouthShrugLower',
  'mouthShrugUpper',
  ...[
    'browDown',
    'browOuterUp',
    'cheekSquint',
    'eyeBlink',
    'eyeLookDown',
    'eyeLookIn',
    'eyeLookOut',
    'eyeLookUp',
    'eyeSquint',
    'eyeWide',
    'jaw',
    'mouth',
    'mouthDimple',
    'mouthFrown',
    'mouthLowerDown',
    'mouthPress',
    'mouthSmile',
    'mouthStretch',
    'mouthUpperUp',
    'noseSneer',
  ].flatMap((stem) => sides.map((side) => stem + side)),
]

type RouteKind = 'custom' | 'customGaze' | 'smilingBlink' | 'presetBlink' | 'presetVowel' | 'presetGaze'

interface Target {
  readonly type: 'preset' | 'custom'
  readonly name: string
}

export interface Bindings {
  presets: readonly string[]
  customs: readonly string[]
  lookAt: 'bone' | 'expression' | 'none' | 'unavailable'
}

export interface ExpressionFrame {
  /** Indexed by targets; consume before the next update reuses this array. */
  weights: readonly (number | undefined)[]
  gaze: { pitch: number; yaw: number } | undefined
}

interface Route {
  target: Target
  read(face: Face, left: number | undefined, right: number | undefined): number | undefined
  kind: RouteKind
  active?: boolean
}

export class ExpressionRouterCore {
  readonly capabilities
  readonly targets: readonly Target[]
  private readonly routes: Route[] = []
  private readonly weights: (number | undefined)[] = []
  private eyesActive = false

  constructor({ presets, customs, lookAt }: Bindings) {
    const custom = new Map(
      customs.map((name) => [
        name.toLowerCase().replace(/^blendshape\./, ''),
        { name, type: 'custom' } as const,
      ]),
    )
    const preset = (name: string): Target | undefined =>
      presets.includes(name) ? { name, type: 'preset' } : undefined
    const add = (target: Target, kind: RouteKind, read: Route['read']) => {
      this.routes.push({ target, kind, read })
    }
    const combinedSides = new Set<string>()
    for (const channel of blendshapeNames) {
      const eyeLook = channel.startsWith('eyeLook')
      if (eyeLook && lookAt !== 'none') continue
      const leftSide = channel.endsWith('Left')
      const match = custom.get(channel.toLowerCase())
      if (channel.startsWith('eyeBlink')) {
        const target = match ?? preset(leftSide ? 'blinkLeft' : 'blinkRight')
        if (!target) {
          combinedSides.add(channel)
          continue
        }
        const smile = custom.get(leftSide ? 'eyeblinksmileleft' : 'eyeblinksmileright')
        add(target, match ? 'custom' : 'presetBlink', (f, l, r) => {
          const b = leftSide ? l : r
          return smile && b !== undefined ? b * (1 - joy(f)) : b
        })
        if (smile)
          add(smile, 'smilingBlink', (f, l, r) => {
            const b = leftSide ? l : r
            return b === undefined ? undefined : b * joy(f)
          })
        continue
      }
      let read: Route['read'] = (f) => f.blendshapes[channel]
      if (channel.startsWith('eyeSquint'))
        read = (f, l, r) => {
          const raw = f.blendshapes[channel]
          return raw === undefined ? undefined : raw * (1 - ((leftSide ? l : r) ?? 0))
        }
      if (match) {
        add(match, eyeLook ? 'customGaze' : 'custom', read)
      } else {
        const vowel = { jawOpen: 'aa', mouthPucker: 'ou', mouthFunnel: 'oh' }[channel]
        const target = vowel && preset(vowel)
        if (target)
          add(target, 'presetVowel', (f) => {
            const raw = f.blendshapes[channel]
            return raw === undefined ? undefined : raw * (vowel === 'aa' ? 1 : (f.blendshapes.jawOpen ?? 0))
          })
      }
    }
    const both = preset('blink')
    if (both && combinedSides.size) {
      const left = combinedSides.has('eyeBlinkLeft'),
        right = combinedSides.has('eyeBlinkRight')
      add(both, 'presetBlink', (_, l, r) => {
        const a = left ? l : undefined,
          b = right ? r : undefined
        return a === undefined && b === undefined ? undefined : ((a ?? 0) + (b ?? 0)) / 2
      })
    }
    if (lookAt === 'expression') {
      for (const [name, axis, sign] of [
        ['lookLeft', 'x', 1],
        ['lookRight', 'x', -1],
        ['lookUp', 'y', 1],
        ['lookDown', 'y', -1],
      ] as const) {
        const e = preset(name)
        if (e) add(e, 'presetGaze', (f) => Math.max(0, sign * f.gaze[axis]))
      }
    }
    this.targets = this.routes.map((r) => r.target)
    const kinds = this.routes.map((r) => r.kind)
    this.capabilities = {
      perfectSync: kinds.filter((k) => k === 'custom' || k === 'customGaze').length,
      presetBlink: kinds.includes('presetBlink'),
      presetMouth: kinds.includes('presetVowel'),
      smilingBlink: kinds.includes('smilingBlink'),
      gaze:
        lookAt === 'bone'
          ? 'bone'
          : kinds.includes('presetGaze')
            ? 'preset'
            : kinds.includes('customGaze')
              ? 'custom'
              : 'none',
    } as const
  }

  update(face: Face | null): ExpressionFrame {
    const left = blink(face?.blendshapes.eyeBlinkLeft),
      right = blink(face?.blendshapes.eyeBlinkRight)
    let vowelSum = 0
    for (let i = 0; i < this.routes.length; i++) {
      const route = this.routes[i]
      this.weights[i] = face ? route.read(face, left, right) : undefined
      if (route.kind === 'presetVowel') vowelSum += this.weights[i] ?? 0
    }
    for (let i = 0; i < this.routes.length; i++) {
      const route = this.routes[i]
      const weight = this.weights[i]
      if (weight !== undefined) {
        if (route.kind === 'presetVowel') this.weights[i] = weight / Math.max(1, vowelSum)
        route.active = true
      } else if (route.active) {
        this.weights[i] = 0
        route.active = false
      }
    }
    const gain = Math.PI / 6
    const gaze =
      this.capabilities.gaze === 'bone' && (face || this.eyesActive)
        ? { pitch: (face?.gaze.y ?? 0) * gain, yaw: (face?.gaze.x ?? 0) * gain }
        : undefined
    this.eyesActive = !!face
    return { weights: this.weights, gaze }
  }
}
