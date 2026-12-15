export const followControls = [
  { key: 'positionSmoothing', label: 'Position smoothing', min: 0, max: 1, step: 0.05, initial: 0.30, unit: ' s' },
  { key: 'angleSmoothing', label: 'Angle smoothing', min: 0, max: 2, step: 0.05, initial: 0.80, unit: ' s' },
] as const

export type FollowSmoothing = Record<typeof followControls[number]['key'], number>

export const cameraFollowModes = ['off', 'position', 'position-and-angle'] as const
export type CameraFollow = (typeof cameraFollowModes)[number]

export const DEFAULT_CAMERA_FOLLOW: CameraFollow = 'position'
