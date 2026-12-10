export const FilesetResolver = { forVisionTasks: () => ({}) }
export const HolisticLandmarker = {
  createFromOptions(_, { baseOptions: { delegate }, outputFaceBlendshapes }) {
    if (!self.ModuleFactory) throw Error('ModuleFactory not set.')
    // MediaPipe consumes this global even though import() caches the loader module.
    self.ModuleFactory = undefined
    return {
      close() {},
      detectForVideo() {
        if (delegate === 'CPU') throw Error('CPU unavailable')
        return {
          faceLandmarks: [], poseLandmarks: [], leftHandLandmarks: [], rightHandLandmarks: [],
          faceBlendshapes: outputFaceBlendshapes ? [{ categories: [{ categoryName: 'jawOpen', score: 0.25 }] }] : [],
        }
      },
    }
  },
}
