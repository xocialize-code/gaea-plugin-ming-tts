# Changelog

## 0.1.1 (2026-12-04)

- **Ming-3.0's 228 built-in voices are a model of their own, `ming-3.0-tts-0.5b-voices`** (named-only, `audio.speak`
  only). It offers exactly what a built-in voice takes: no emotion, speed, extension or reference clip. `ming-3.0-tts-0.5b`
  keeps its own voice, cloning, the controls and `audio.design_voice`, and no longer lists voices. MES gates each offer's
  parameters on their own, so 0.1.0's one offer promised a built-in voice with an emotion, which the model refuses (MES
  conformance AUDIO-006). The two ids share the weights but load separately: both resident cost a second 3.4 GB.
- **A clone the model can't finish falls back to the clip's speaker.** If the transcript doesn't match the clip, or the
  clip isn't clear speech, the model runs out of steps. The worker then draws the whole take again in control mode from
  the clip's speaker. It warns `voice_ref_text_ignored` (the voice is near the clip's, not a clone of it) and reports
  `x-ming.clone_fallback: true`. 0.1.0 failed the job. The failed clone uses up its step budget first, so such a take
  is slow (about 40 s for a short line on Ming-omni 0.5B).
- The checks require every take to be audible, and the 16.8B's clone case reads a recorded voice, because the 16.8B
  clones silence from synthetic references (reported to mlx-ming-tts-swift).

## 0.1.0 (2026-12-04)

The first release: Ming-3.0, Ming-omni and Ming-omni 16.8B-A3B on MES Audio 0.1, named-only (AB-A-0356).
