export const FilesetResolver = { forVisionTasks: () => ({}) }
export const HolisticLandmarker = {
  createFromOptions(_, { baseOptions: { delegate }, outputFaceBlendshapes }) {
    if (!self.ModuleFactory) throw Error('ModuleFactory not set.')
    // MediaPipe consumes this global even though import() caches the loader module.
    self.ModuleFactory = undefined
    return {
      close() {},
      detectForVideo(_, time) {
        if (delegate === 'CPU' && time > 1) throw Error('CPU unavailable')
        return {
          poseWorldLandmarks: [], faceLandmarks: [], poseLandmarks: [], leftHandLandmarks: [], rightHandLandmarks: [],
          faceBlendshapes: outputFaceBlendshapes ? [{ categories: [{ categoryName: 'jawOpen', score: 0.25 }] }] : [],
        }
      },
    }
  },
}
