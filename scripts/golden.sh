#!/bin/zsh
# The plugin against in-process MLXServeEngine: seeded jobs called on the signed bundle the way Gaea calls them
# (gaea-plugin-check: launch under the launch requirement, configure, prepare, run) and through ming-tts-inproc with the
# lane configuration, requests and seeding the worker uses. Each pair must be byte for byte the same WAV.
#
#   scripts/golden.sh <out-dir>     (after scripts/build-plugin.sh)
#   MODELS_ONLY="ming-3.0-tts-0.5b ming-omni-tts-0.5b ming-omni-tts-16.8b-a3b"  to run some models only
#
# Cases. Ming-3.0: its own voice; on ming-3.0-tts-0.5b-voices a built-in English voice with a pause and a built-in Chinese voice; a clone of
# scripts/fixtures/ref-en.wav, the clip's speaker with happy, slow and x-ming.pitch high, French by name, a voice
# described by emotion.description, two designed samples (seed 7 and 8) and the first cloned back with its text.
# Ming-omni: its own voice, a clone, a clone of scripts/fixtures/speechlike.wav that falls back to its speaker, the clip's speaker over a bird bed, a designed sample. The 16.8B: a clone of LARGE_REF, two 4 s
# sounds (seed 5 and 6), and a sound the model ends itself.
set -uo pipefail
ROOT=${0:A:h:h}
cd $ROOT
OUT=${1:?out dir}; mkdir -p $OUT
B=$ROOT/dist/ming-tts.gaeaplugin
REF=$ROOT/scripts/fixtures/ref-en.wav
REFTEXT='The morning train was late again, so I walked along the river and watched the boats come in.'
# The 16.8B clones silence from a synthetic reference (macOS say, or Ming-3.0's own US_Emma), whatever its length or rate,
# and clones a natural recording well; so its clone case reads a recorded voice kept outside this repo (LARGE_REF, with
# its transcript in LARGE_REF_TEXT or a refs.json beside it). Without one the case is skipped, and says so.
LARGE_REF=${LARGE_REF:-/Volumes/Satechi/Development/mlxengine-audio/WIP/dia-eval/cues/ref_s1.wav}
LARGE_REF_TEXT=${LARGE_REF_TEXT:-$(python3 -c "import json,sys,os; print(json.load(open(os.path.join(os.path.dirname(sys.argv[1]), 'refs.json')))['ref_s1']['text'])" $LARGE_REF 2>/dev/null)}
MODELS=${CHECK_MODELS_ROOT:-/Volumes/DEV_VOL1/Models}
ONLY=(${=MODELS_ONLY:-ming-3.0-tts-0.5b ming-omni-tts-0.5b ming-omni-tts-16.8b-a3b})
SWIFTPM=(-c release --build-system swiftbuild)
xcrun swift build $SWIFTPM --product ming-tts-inproc > /dev/null && xcrun swift build -c release --product gaea-plugin-check > /dev/null
INPROC=$(xcrun swift build $SWIFTPM --show-bin-path)/ming-tts-inproc; CHECK=$(xcrun swift build -c release --show-bin-path)/gaea-plugin-check
LOG=$OUT/golden.log; : > $LOG
pass=0; fail=0
say() { print -r -- "$*" | tee -a $LOG }
say "# Ming TTS golden check $(date -u +%FT%TZ): $(python3 -c "import json; m=json.load(open('$B/Contents/Resources/manifest.json')); print(m['id'], m['version'])")"
same() { # name, gpp wav, inproc wav: byte for byte, and audible (a silent take matching a silent take proves nothing)
  local a=$(shasum -a 256 $2 2>/dev/null | cut -c1-16) b=$(shasum -a 256 $3 2>/dev/null | cut -c1-16)
  local p=$(python3 -c "import wave,array,sys; w=wave.open(sys.argv[1]); a=array.array('h',w.readframes(w.getnframes())); print(max(map(abs,a)))" $2 2>/dev/null)
  if [[ -n $a && $a == $b ]] && (( ${p:-0} >= 1000 )); then pass=$((pass+1)); say "PASS  $1: byte-identical, sha256 $a…, peak $p"
  else fail=$((fail+1)); say "FAIL  $1: ${p:+peak $p, }sha256 $a… / $b…"; fi
}
outputs() { grep -o '"path":"[^"]*"' $1 | sed 's/"path":"//; s/"$//; s/\\\//\//g' }
lane() { [[ $1 == ming-omni-tts-16.8b-a3b ]] && print int4 || print bf16 }
V=ming-3.0-tts-0.5b-voices
gpp() { # name, model, operation, seed, params json, --text/--input args… → the job's outputs copied to <name>-gpp-<i>.wav
  local name=$1 model=$2 op=$3 seed=$4 params=$5; shift 5
  $CHECK $B --operation $op --model $model --lane $(lane $model) --params $params --seed $seed "$@" \
    --models-root "$MODELS" --budget 64000000000 --timeout 900 --session $OUT/$name.gpp > $OUT/$name-gpp.log 2>&1
  local i=0; for f in $(outputs $OUT/$name-gpp.log); do [[ -f $f ]] && cp $f $OUT/$name-gpp-$i.wav; i=$((i+1)); done
}
peak() { grep -o 'peak [0-9]* B' $OUT/$1-gpp.log | awk '{print $2}' | sort -n | tail -1 }
# speak <name> <model> <seed> <params json> <text> <gpp extra args (array name)> [inproc args…]
speak() {
  local name=$1 model=$2 seed=$3 params=$4 text=$5 extra=$6; shift 6
  gpp $name $model audio.speak $seed $params --text "text=$text" ${(P)extra}
  $INPROC speak --model $model --seed $seed --text "$text" --models-root "$MODELS" --out $OUT/$name-inproc.wav "$@" 2>> $LOG | tail -1 > $OUT/$name-inproc.json
  say "      $name: over GPP $(grep -o 'ran in [0-9.]* s' $OUT/$name-gpp.log | head -1); in-process $(cat $OUT/$name-inproc.json)"
  same $name $OUT/$name-gpp-0.wav $OUT/$name-inproc.wav
}
NONE=(); CLONE=(--input "voice_ref=$REF" --text "voice_ref_text=$REFTEXT"); SPEAKER=(--input "voice_ref=$REF")
EN='Gaea speaks. This sentence came from a signed plugin.'
DESC='一位四十多岁的女性，声音温暖低沉，语速从容，略带沙哑。'

if (( ${ONLY[(I)ming-3.0-tts-0.5b]} )); then
  M=ming-3.0-tts-0.5b
  speak m3-default $M 42 '{}' "$EN" NONE
  speak m3-preset $V 3 '{"voice":"US_Emma"}' 'Good morning. [pause 0.5s] The kettle is on, and the post has come.' NONE --voice US_Emma
  speak m3-preset-zh $V 4 '{"voice":"ling-xiaorou"}' '今天天气很好，我们去公园散步吧。' NONE --voice ling-xiaorou
  speak m3-clone $M 9 '{}' "$EN" CLONE --ref $REF --ref-text "$REFTEXT"
  speak m3-control $M 9 '{"emotion":{"label":"happy"},"speed":0.7,"x-ming.pitch":"high"}' "$EN" SPEAKER --ref $REF --emotion happy --speed 0.7 --pitch high
  speak m3-french $M 11 '{"language":"fr"}' 'Bonjour, je vous lis cette phrase en français.' NONE --language fr
  speak m3-described $M 5 '{"emotion":{"description":"a deep, slow male voice, like a late-night radio host"}}' 'Good evening, and welcome back.' NONE --emotion-description 'a deep, slow male voice, like a late-night radio host'
  gpp m3-design $M audio.design_voice 7 '{"count":2,"language":"en"}' --text "description=$DESC"
  $INPROC design --model $M --description "$DESC" --count 2 --language en --seed 7 --models-root "$MODELS" --out-dir $OUT/m3-design-inproc 2>> $LOG | tail -1 > $OUT/m3-design-inproc.json
  say "      m3-design: over GPP $(grep -o 'ran in [0-9.]* s' $OUT/m3-design-gpp.log | head -1); in-process $(cat $OUT/m3-design-inproc.json)"
  same "m3 design sample 0 (seed 7)" $OUT/m3-design-gpp-0.wav $OUT/m3-design-inproc/samples-0.wav
  same "m3 design sample 1 (seed 8)" $OUT/m3-design-gpp-1.wav $OUT/m3-design-inproc/samples-1.wav
  SAMPLETEXT=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['text'])" $OUT/m3-design-inproc.json)
  DESIGNED=(--input "voice_ref=$OUT/m3-design-gpp-0.wav" --text "voice_ref_text=$SAMPLETEXT")
  speak m3-designed-clone $M 13 '{}' 'The clone reads a new line now, in the voice it was given.' DESIGNED --ref $OUT/m3-design-gpp-0.wav --ref-text "$SAMPLETEXT"
  say "      Ming-3.0 worker peak (phys_footprint, host read): $(peak m3-clone) bytes"
fi

if (( ${ONLY[(I)ming-omni-tts-0.5b]} )); then
  M=ming-omni-tts-0.5b
  speak omni-default $M 42 '{}' "$EN" NONE
  speak omni-clone $M 9 '{}' "$EN" CLONE --ref $REF --ref-text "$REFTEXT"
  # A clip that isn't speech, with a transcript it doesn't say (the conformance suite's kind): the clone can't finish,
  # so the worker speaks in the clip's speaker instead (0.1.1).
  FALLBACK=(--input "voice_ref=$ROOT/scripts/fixtures/speechlike.wav" --text "voice_ref_text=Hello from the reference clip.")
  speak omni-fallback $M 1 '{}' 'Hello from the conformance suite.' FALLBACK --ref $ROOT/scripts/fixtures/speechlike.wav --ref-text 'Hello from the reference clip.'
  if grep -q voice_ref_text_ignored $OUT/omni-fallback-gpp.log && grep -q '"voice":"speaker"' $OUT/omni-fallback-inproc.json; then pass=$((pass+1)); say "PASS  omni-fallback: the clone fell back to the speaker, with voice_ref_text_ignored"
  else fail=$((fail+1)); say "FAIL  omni-fallback: no fallback reported"; fi
  speak omni-bed $M 21 '{"x-ming.ambience":{"description":"Birds chirping"}}' "$EN" SPEAKER --ref $REF --ambience 'Birds chirping'
  gpp omni-design $M audio.design_voice 7 '{"language":"zh"}' --text "description=$DESC"
  $INPROC design --model $M --description "$DESC" --language zh --seed 7 --models-root "$MODELS" --out-dir $OUT/omni-design-inproc 2>> $LOG | tail -1 > $OUT/omni-design-inproc.json
  same "omni design sample 0 (seed 7)" $OUT/omni-design-gpp-0.wav $OUT/omni-design-inproc/samples-0.wav
  say "      Ming-omni worker peak (phys_footprint, host read): $(peak omni-clone) bytes"
fi

if (( ${ONLY[(I)ming-omni-tts-16.8b-a3b]} )); then
  M=ming-omni-tts-16.8b-a3b
  if [[ -f $LARGE_REF && -n $LARGE_REF_TEXT ]]; then
    LCLONE=(--input "voice_ref=$LARGE_REF" --text "voice_ref_text=$LARGE_REF_TEXT")
    speak large-clone $M 9 '{}' "$EN" LCLONE --ref $LARGE_REF --ref-text "$LARGE_REF_TEXT"
  else say "SKIP  large-clone: no recorded reference (LARGE_REF)"; fi
  gpp large-sound $M audio.generate 5 '{"duration_s":4,"count":2}' --text "prompt=A dog barking"
  $INPROC sound --model $M --prompt 'A dog barking' --duration 4 --count 2 --seed 5 --models-root "$MODELS" --out-dir $OUT/large-sound-inproc 2>> $LOG | tail -1 > $OUT/large-sound-inproc.json
  say "      large-sound: over GPP $(grep -o 'ran in [0-9.]* s' $OUT/large-sound-gpp.log | head -1); in-process $(cat $OUT/large-sound-inproc.json)"
  same "large sound 0 (seed 5, 4 s)" $OUT/large-sound-gpp-0.wav $OUT/large-sound-inproc/sounds-0.wav
  same "large sound 1 (seed 6, 4 s)" $OUT/large-sound-gpp-1.wav $OUT/large-sound-inproc/sounds-1.wav
  gpp large-sound-free $M audio.generate 8 '{}' --text "prompt=Thunder rumbling in the distance"
  $INPROC sound --model $M --prompt 'Thunder rumbling in the distance' --seed 8 --models-root "$MODELS" --out-dir $OUT/large-sound-free-inproc 2>> $LOG | tail -1 > $OUT/large-sound-free-inproc.json
  same "large sound the model ended (seed 8)" $OUT/large-sound-free-gpp-0.wav $OUT/large-sound-free-inproc/sounds-0.wav
  say "      16.8B worker peak (phys_footprint, host read): $(peak large-sound) bytes"
fi

for s in $OUT/*.gpp; do
  if python3 ${GAEA_SPEC_ROOT:-$ROOT/../gaea-mes-media-server}/tools/validate.py --transcript $s >> $LOG 2>&1; then pass=$((pass+1)); say "PASS  ${s:t} passes validate.py"
  else fail=$((fail+1)); say "FAIL  ${s:t} fails validate.py"; fi
done
say "== $pass passed, $fail failed"
exit $(( fail > 0 ))
