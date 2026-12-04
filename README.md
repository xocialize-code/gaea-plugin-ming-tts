# gaea-plugin-ming-tts

Ant Group's Ming TTS family as a [Gaea](https://github.com/xocialize-code/gaea) plugin on MES Audio 0.1. It has four
models on three engine packages from [mlx-ming-tts-swift](https://github.com/xocialize/mlx-ming-tts-swift) 0.2.0,
run through MLXEngine on GaeaPluginKit. **Every model is named-only**: a request reaches one only if it names the model.

Install it in Gaea 1.13.0 or later with `gaea plugins add https://github.com/xocialize-code/gaea-plugin-ming-tts`.

## The models

| Model | Operations | Lane | Licence |
|---|---|---|---|
| `ming-3.0-tts-0.5b` (Ming-3.0) | `audio.speak`, `audio.design_voice` | `bf16`, 3.4 GB + 2.8 GB while running | MIT |
| `ming-3.0-tts-0.5b-voices` (Ming-3.0's 228 built-in voices) | `audio.speak` | `bf16`, 3.4 GB + 2.8 GB | MIT |
| `ming-omni-tts-0.5b` (Ming-omni) | `audio.speak`, `audio.design_voice` | `bf16`, 3.4 GB + 2.8 GB | Apache-2.0 |
| `ming-omni-tts-16.8b-a3b` (Ming-omni 16.8B-A3B, mixture of experts) | `audio.speak`, `audio.design_voice`, `audio.generate` | `int4`, 10.6 GB + 2.0 GB | Apache-2.0 |

The two Ming-3.0 ids share the weights but load separately, so having both resident costs a second 3.4 GB; Gaea charges
each on its own. They're split because a built-in voice takes no control, and MES gates each offer's parameters on their
own: one offer listing both voices and emotions would promise a pair the model refuses (0.1.1).

Every output is 16-bit mono WAV at 44.1 kHz. Gaea converts it to whatever format the request asks for. A seeded request
is reproducible, because each package seeds MLX's random state itself.

## `audio.speak`

**Languages.** Ming-3.0 speaks zh, en, de, es, fr, ja and ko. Name the language for de, es and fr; the text decides for
the others. Ming-omni and the 16.8B speak zh and en.

**Voice.** Ming takes a request in one of two modes, and the worker picks the mode from the request:

- **Clone.** You send `voice_ref` with `voice_ref_text` and no control. The clip is an acoustic prompt of at most 12 s,
  and this is the closest clone.
- **Control.** This covers every other request. The voice is one of three:
  - the clip's speaker: `voice_ref` without its transcript, up to 30 s, where a longer clip is trimmed;
  - a voice described by `emotion.description`, on Ming-3.0 only;
  - the model's own.
- **Built-in voices**, on `ming-3.0-tts-0.5b-voices` only: one of **228**, chosen with `voice`, with ids in toneless
  pinyin such as `ling-xiaorou` (many carry an emotion, such as `ling-xinyuan-happy`), plus `US_Emma`, `UK_George` and
  `UK_Charlotte`. Any length of text. That offer takes no emotion, speed, extension or reference clip.

**Controls.** Controls apply in control mode:
- an emotion label: neutral, happy, sad, angry, afraid, disgusted, surprised, calm or melancholic;
- `speed`, in three steps: 0.85 or less is slow, 1.15 or more is fast, and anything else runs at the natural pace. A
  value that isn't one of the three steps warns `param_adjusted`;
- `emotion.description` on Ming-3.0, which directs the delivery in words;
- three extensions declared in the offer's `params` and sent under the request's `extensions`:
  - `x-ming.pitch` and `x-ming.volume`, each `low`, `medium` or `high`;
  - `x-ming.ambience` (`{description, snr_db}`), a sound bed under the speech in the same pass, on Ming-omni and the 16.8B.

**Transcript set aside.** A transcript sent with a control runs in control mode, and the transcript is set aside with
`voice_ref_text_ignored`, because the model ignores controls when it has one. A clone reference over 12 s is handled the
same way.

**A clone that can't finish.** When the model can't finish a clone (the transcript doesn't match the clip, or the clip
isn't clear speech), the worker draws the whole take again from the clip's speaker alone. It warns `voice_ref_text_ignored`,
saying the voice is near the clip's but not a clone, and reports `x-ming.clone_fallback` in `effective` (0.1.1). The failed clone uses up its step budget first, so such a
take is slow: about 40 s for a short line on Ming-omni 0.5B.

**Refused before anything runs**, each with its MES code:
- a control on the model's own voice, which needs a speaker to hold;
- `emotion.description` combined with speed, pitch or volume;
- more than one sentence (24 words or Chinese characters) in the model's own voice or a described voice, because the
  voice would change between sentences. This one is `out_of_limits`.

**Other rules.** `[pause Ns]` adds silence. Numbers are read as written, so spell them out. There's no intensity
(`emotion_intensity_ignored`). The limit is 1,000 characters.

**Clone from a recording.** The 16.8B returns a near-silent take, with no error, when it clones from a synthetic voice
(macOS `say`, or Ming-3.0's own built-in voices). It clones a recorded voice well. Ming-omni 0.5B did the same once in
three seeds from `say`. Using the clip for its speaker alone (no transcript) works with both. This is reported to the
package (mlx-ming-tts-swift); the plugin passes on what the package returns.

## `audio.design_voice`

Describe a voice in words (Chinese descriptions work best) and get 1 to 4 samples at seed + i. Without `text`, each
sample is a fixed sentence in the request's language. Keep the sample you like as an asset, then clone it through
`audio.speak` with `voice_ref` and `voice_ref_text`.

## `audio.generate` (the 16.8B)

Sound effects from a short English description of one event or ambience, 2 to 10 s long, 1 to 4 at seed + i. Without
`duration_s` the model ends the sound itself, at about 10.5 s, and the job reports the length as
`effective.duration_s`. There's no negative prompt and no steps. It lands about two prompts in three.

## What isn't here

- **The 16.8B's two-speaker scenes.** Scenes have no MES operation yet; Audio §7 lists `audio.speak_dialog` as later
  work. The shape was asked of mlx-apps, and the scenes will be added to `ming-omni-tts-16.8b-a3b` once the operation
  lands.
- **The package's thirteen character-imitation voices.** They're left out on purpose.

## Building and checking

```
swift test
scripts/build-plugin.sh                 # the worker, manifest.json (validated), the signed bundle and its zip in dist/
scripts/check-plugin.sh                 # drive the bundle over GPP with every .build hidden, plus the metallib control
scripts/golden.sh <out-dir>             # seeded cases over GPP against ming-tts-inproc, byte for byte
tools/acceptance-ming-tts.sh <out-dir>  # through Gaea, installed from GitHub
```

The checks read the weights from `CHECK_MODELS_ROOT`, which defaults to `/Volumes/DEV_VOL1/Models`, and never download
anything. `scripts/fixtures/ref-en.wav` is the reference clip they clone, made with macOS's `say`. The 16.8B's clone case needs a
recorded voice instead (see above): `LARGE_REF`, with its transcript in `LARGE_REF_TEXT`, kept outside this repo. Every
take must also be audible (peak at least 1000), so a silent take can't pass by matching a silent take.
`ming-tts-inproc speak|design|sound …` runs the same packages in-process with the worker's requests and seeding, for
comparison. `tools/make-voices.swift` regenerates `Sources/MingTTSPlugin/Voices.swift` from the package's voice names.

`Package.swift` names the fleet's mlx-swift fork, `xocialize/mlx-swift`. It pins mlx-engine-swift below 0.85.0, because
Gaea 1.13.0 is on 0.83.0.

## Releasing

Push a `v<version>` tag that matches the manifest's version. CI (`.github/workflows/release.yml`, on the `xcode-27`
runner) builds, signs, notarizes and publishes the zip, its sha256 and `manifest.json`.

CI needs four secrets, which are organization secrets on xocialize-code:
- `DEVELOPER_ID_P12_BASE64`
- `DEVELOPER_ID_P12_PASSWORD`
- `NOTARY_APPLE_ID`
- `NOTARY_APP_PASSWORD`

## Licence

The plugin is MIT. The weights are MIT (Ming-3.0) and Apache-2.0 (Ming-omni, both sizes). Clone a voice only with its
owner's consent.
