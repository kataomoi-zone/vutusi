import { solveFace, type FaceLandmarks, type FaceResult } from './face-solver'
import { solvePose, type PoseLandmarks, type PoseResult } from './pose-solver'
import { solveHand, type HandLandmarks, type HandResult } from './hand-solver'

export interface HolisticLandmarks {
  face: FaceLandmarks
  pose: PoseLandmarks
  // MediaPipe poseWorldLandmarks, in meters. Without them, solvePose estimates
  // spine yaw from normalized z.
  poseWorld?: PoseLandmarks
  leftHand: HandLandmarks
  rightHand: HandLandmarks
}

export interface HolisticResult {
  face: FaceResult | null
  pose: PoseResult | null
  leftHand: HandResult | null
  rightHand: HandResult | null
}

// Pose landmark indices of the wrists, and the hand landmark of the wrist.
const LEFT_WRIST = 15
const RIGHT_WRIST = 16
const HAND_WRIST = 0

/**
 * An arm follows the camera only while its hand is detected. The pose model alone
 * guesses wrists it cannot see, often with high visibility: below the image for hands
 * on a keyboard, or on the shoulder or the chair's edge, which raised the avatar's arm.
 * A hand in view is found by the hand model, which looks where the pose puts the wrist.
 *
 * The hand also places its wrist better: the pose model can put the wrist of a hand
 * raised to the face below the image. So the hand's wrist replaces the pose's in the
 * image plane; z stays the pose's, as the hand's z is relative to its own wrist.
 */
function withHandWrists(landmarks: HolisticLandmarks): PoseLandmarks {
  const pose = [...landmarks.pose]
  for (const [index, hand] of [[LEFT_WRIST, landmarks.leftHand], [RIGHT_WRIST, landmarks.rightHand]] as const) {
    if (!pose[index]) continue
    const wrist = hand[HAND_WRIST]
    pose[index] = wrist
      ? { ...pose[index], x: wrist.x, y: wrist.y, visibility: 1 }
      : { ...pose[index], visibility: 0 }
  }
  return pose
}

export function solveHolistic(landmarks: HolisticLandmarks): HolisticResult {
  return {
    face: solveFace(landmarks.face),
    pose: solvePose(withHandWrists(landmarks), landmarks.poseWorld),
    leftHand: solveHand(landmarks.leftHand, 'left'),
    rightHand: solveHand(landmarks.rightHand, 'right'),
  }
}
