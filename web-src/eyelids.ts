// Raw eyeBlink scores for open, half shut and shut. animovi reads 0.3 as open and 0.5 as shut,
// and every reading between moved the lids, so noise on an open eye made them twitch.
const LEVELS = [0.3, 0.4, 0.5]
// A score has to pass the midpoint between two levels by this much to change level.
const MARGIN = 0.03

/** Snaps the eyelids to three levels; a level holds until the score clearly leaves it. */
export class Eyelids {
  private levels: Record<string, number> = {}

  apply(blendshapes: Record<string, number>) {
    for (const key of ['eyeBlinkLeft', 'eyeBlinkRight']) {
      const raw = blendshapes[key]
      if (raw === undefined) continue
      let level = this.levels[key] ?? 0
      while (level < 2 && raw > (LEVELS[level] + LEVELS[level + 1]) / 2 + MARGIN) level++
      while (level > 0 && raw < (LEVELS[level - 1] + LEVELS[level]) / 2 - MARGIN) level--
      this.levels[key] = level
      blendshapes[key] = LEVELS[level]
    }
  }
}
