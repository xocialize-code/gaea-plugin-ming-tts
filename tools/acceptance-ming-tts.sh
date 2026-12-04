#!/bin/zsh
# AB-A-0356's acceptance: gaea-plugin-ming-tts (Ant Group's Ming TTS) through Gaea, installed from GitHub beside
# gaea-plugin-kokoro, on MES Audio 0.1.
#
#   1. the offers: audio.speak lists the three Ming models named-only beside kokoro-82m, with their supports; audio.speak
#      declares the x-ming extensions; Ming-3.0's 228 built-in voices are their own model (0.1.1), listed by ASCII id; design_voice lists all three; audio.generate the 16.8B;
#   2. speak on Ming-3.0: its own voice, a built-in voice with a pause, a built-in Chinese voice, a clone, the clip's
#      speaker with happy, slow and a high pitch, French by name, a described voice; facts checked on their own (44.1 kHz
#      mono 16-bit, the pause's silence, slow longer than fast, the speed snapped with param_adjusted, a transcript set
#      aside beside a control); Ming-omni: its own voice, a clone, a bird bed (the bytes differ from the same take without
#      it); the 16.8B: a clone;
#   3. design_voice: two samples at seed 7 and 8 with effective seed and text; the first kept as an asset clones back
#      with its text, the same WAV twice; deleting the asset sends asset_removed;
#   4. generate on the 16.8B: two 4 s sounds, exact to the frame, seeds 5 and 6; one the model ends itself, its length
#      reported; 12 s is 422 at submit; a negative prompt is refused;
#   5. routing: speak with no model named goes to kokoro-82m, never to a Ming model; design_voice and generate with no
#      model named are refused (no default offer);
#   6. reference formats: 24-bit, float and FLAC accepted; stereo mixed down; 40 s trimmed to 30 s; a 20 s clip with its
#      transcript gives its speaker only (voice_ref_text_ignored);
#   7. refusals at submit (MESKit's gates) and at run (the worker's, before the model runs);
#   8. every case byte for byte against ming-tts-inproc; every recorded GPP session passes the validator.
#
#   tools/acceptance-ming-tts.sh <short-work-dir> <evidence-dir>
#
# Needs: APP (default /Applications/Gaea.app); GAEA_SPEC (default ../gaea-mes-media-server) for tools/validate.py; this
# repo's fixture and ming-tts-inproc (release, --build-system swiftbuild); the Ming weights in MODELS (default
# /Volumes/DEV_VOL1/Models), which Gaea uses as its models root. REPO_FROM=standin with STANDIN=<url> installs from a
# local stand-in for GitHub's Releases API instead (tools/release-standin.py).
set -uo pipefail
ROOT=${0:A:h:h}
cd $ROOT
WORK=${1:?work dir}; OUT=${2:?evidence dir}
APP=${APP:-/Applications/Gaea.app}
GAEA="$APP/Contents/MacOS/Gaea"; CLI="$APP/Contents/Helpers/gaea"
SPEC=${GAEA_SPEC:-$ROOT/../gaea-mes-media-server}
MODELS=${MODELS:-/Volumes/DEV_VOL1/Models}
INPROC=${MING_INPROC:-$(xcrun swift build -c release --build-system swiftbuild --show-bin-path)/ming-tts-inproc}
REF=$ROOT/scripts/fixtures/ref-en.wav
REFTEXT='The morning train was late again, so I walked along the river and watched the boats come in.'
# The 16.8B clones silence from a synthetic reference such as REF (see scripts/golden.sh), so its clone reads a recorded
# voice kept outside this repo: LARGE_REF, its transcript in LARGE_REF_TEXT or a refs.json beside it.
LARGE_REF=${LARGE_REF:-/Volumes/Satechi/Development/mlxengine-audio/WIP/dia-eval/cues/ref_s1.wav}
LARGE_REF_TEXT=${LARGE_REF_TEXT:-$(python3 -c "import json,sys,os; print(json.load(open(os.path.join(os.path.dirname(sys.argv[1]), 'refs.json')))['ref_s1']['text'])" $LARGE_REF)}
M3=ming-3.0-tts-0.5b; V=ming-3.0-tts-0.5b-voices; OMNI=ming-omni-tts-0.5b; LARGE=ming-omni-tts-16.8b-a3b
mkdir -p "$OUT"; rm -rf "$WORK"; mkdir -p "$WORK"
LOG="$OUT/acceptance.log"; : > "$LOG"
pass=0; fail=0
say() { print -r -- "$*" | tee -a "$LOG" }
check() { local name=$1; shift; if "$@" >> "$LOG" 2>&1; then pass=$((pass+1)); say "PASS  $name"; else fail=$((fail+1)); say "FAIL  $name"; fi }
mes() { curl -s -H 'MES-Version: 0.1' "$@" }
post() { mes -X POST "http://127.0.0.1:$P/mes/v0/jobs" -H 'Content-Type: application/json' -d "$1" }
settle() {
  local j
  for _ in {1..120}; do
    j=$(mes "http://127.0.0.1:$P/mes/v0/jobs/$1?wait=10")
    print -r -- "$j" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)["state"] in ("holding","purged") else 1)' && { print -r -- "$j"; return }
  done
  print -r -- "$j"
}
job() { local r id; r=$(post "$1"); id=$(print -r -- "$r" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id", ""))'); [[ -n $id ]] && settle $id || print -r -- "$r" }
fetch() { # job file, prefix → <prefix>-<i>.wav for every output
  python3 -c "import json,sys; [print(o['href']) for o in json.load(open(sys.argv[1]))['result']['outputs']]" "$1" |
    { i=0; while read href; do mes -o "$2-$i.wav" "http://127.0.0.1:$P$href"; i=$((i+1)); done }
}
start() { GAEA_HOME=$1 "$GAEA" --headless --port $2 --no-advertise --models-root "$MODELS" > "$1.out" 2>&1 &; for _ in {1..50}; do [[ -S $1/operator.sock ]] && return; sleep 0.2; done; say "Gaea didn't start"; }
stop() { pkill -TERM -f "$GAEA --headless --port $1" ; sleep 1 }
py() { python3 -c "$1" }
refused() { py "import json; e=json.load(open('$1')).get('error', {}); assert (e.get('code'), e.get('param')) == ('$3', '$4'), e" && grep -q "^$2\$" "$1.status" }
refuse() { mes -o "$2" -w '%{http_code}' -X POST "http://127.0.0.1:$P/mes/v0/jobs" -H 'Content-Type: application/json' -d "$1" > "$2.status" }
ok() { py "import json; j=json.load(open('$1')); assert j.get('outcome') == 'succeeded', j" }
failedwith() { py "import json; j=json.load(open('$1')); e=j.get('error') or {}; assert j.get('outcome') == 'failed' and e.get('code') == '$2' and e.get('param') == '$3', j" }
warned() { py "import json; j=json.load(open('$1')); assert '$2' in [w['code'] for w in j.get('warnings', [])], j.get('warnings')" }
eff() { py "import json; print(json.load(open('$1'))['result']['effective'].get('$2'))" }
model() { py "import json; print(json.load(open('$1'))['result']['provenance']['model']['id'])" }
asset() { mes -X POST "http://127.0.0.1:$P/mes/v0/assets?ttl_s=3600" -H "Content-Type: $2" --data-binary @"$1" | py "import json,sys; print(json.load(sys.stdin)['asset_id'])" }
upload() { mes -X POST "http://127.0.0.1:$P/mes/v0/uploads" -H "Content-Type: $2" --data-binary @"$1" | py "import json,sys; print(json.load(sys.stdin)['upload_id'])" }
body() { # operation, inputs JSON, params JSON, [model], [extensions JSON]
  python3 -c "
import json,sys
b = {'operation': sys.argv[1], 'inputs': json.loads(sys.argv[2]), 'params': json.loads(sys.argv[3])}
if len(sys.argv) > 4 and sys.argv[4]: b['model'] = sys.argv[4]
if len(sys.argv) > 5 and sys.argv[5]: b['extensions'] = json.loads(sys.argv[5])
print(json.dumps(b))" "$@"
}
jtext() { python3 -c "import json,sys; print(json.dumps(sys.argv[1]))" "$1" }
frames() { py "import wave; print(wave.open('$1').getnframes())" }
wavfacts() { py "import wave; w=wave.open('$1'); assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (44100, 1, 2), (w.getframerate(), w.getnchannels(), w.getsampwidth())" }
# The longest run of near-silence (|x| < 64) in a WAV, in seconds.
longest_silence() { py "
import wave, array; w = wave.open('$1'); a = array.array('h', w.readframes(w.getnframes())); run = best = 0
for x in a:
    run = run + 1 if abs(x) < 64 else 0; best = max(best, run)
print(best / w.getframerate())" }

say "# Ming TTS acceptance (AB-A-0356) $(date -u +%FT%TZ): Gaea $(defaults read "${APP:A}/Contents/Info" CFBundleShortVersionString), ming-tts from ${REPO_FROM:-github}"
say "host: $(sysctl -n hw.model) $(sysctl -n machdep.cpu.brand_string), $(( $(sysctl -n hw.memsize) / 1073741824 )) GB, macOS $(sw_vers -productVersion)"
unset GH_TOKEN GITHUB_TOKEN
[[ ${REPO_FROM:-github} == standin ]] && export GAEA_GITHUB_API=${STANDIN:?STANDIN=http://127.0.0.1:<port>} || unset GAEA_GITHUB_API
H=$WORK/main; P=${PORT:-17693}
start $H $P
export GAEA_HOME=$H
for r in kokoro ming-tts; do
  check "add by repo URL installs $r" zsh -c "$CLI plugins add https://github.com/xocialize-code/gaea-plugin-$r | tee -a $LOG | grep -q Installed"
done
say "      ming-tts $($CLI plugins | awk '/com.xocialize.gaea.ming-tts/ {print $3}')"
$CLI models > "$OUT/models.txt"

# 1. The offers.
mes "http://127.0.0.1:$P/mes/v0/operations" > "$OUT/operations.json"
check "audio.speak lists the four Ming models, named-only, beside kokoro-82m" py "
import json; ops = {o['operation']: o for o in json.load(open('$OUT/operations.json'))['operations']}
m = {x['id']: x for x in ops['audio.speak']['models']}; assert {'kokoro-82m', '$M3', '$V', '$OMNI', '$LARGE'} <= set(m), m.keys()
for i in ('$M3', '$V', '$OMNI', '$LARGE'): assert m[i].get('named_only') is True, m[i]
s = m['$M3']['supports']
assert s['default_voice'] and s['voice_ref'] and s['voice_ref_text'] == 'optional' and s['speed'] is True, s
assert len(s['languages']) == 7 and not s.get('voices') and s['emotion_description'] is True and s['sample_rate'] == 44100, s
b = m['$V']['supports']
assert b['voices'] == 228 and len(b['languages']) == 7 and not b.get('voice_ref') and not b.get('default_voice') and not b.get('emotions') and not b.get('speed'), b
assert 'second 3.4 GB' in m['$V']['notes'] and 'second 3.4 GB' in m['$M3']['notes'], m['$V']['notes']
o = m['$OMNI']['supports']; assert o['languages'] == ['zh', 'en'] and not o.get('emotion_description') and not o.get('voices'), o
assert m['$M3']['limits']['max_voice_ref_s'] == 30, m['$M3']['limits']"
check "the extensions are declared on audio.speak (MES lists them per operation): x-ming.pitch, x-ming.volume, x-ming.ambience" py "
import json; ops = {o['operation']: o for o in json.load(open('$OUT/operations.json'))['operations']}
x = {e['name']: e for e in ops['audio.speak'].get('extensions', [])}
assert {'x-ming.pitch', 'x-ming.volume', 'x-ming.ambience'} <= set(x), sorted(x)
assert x['x-ming.pitch']['schema']['enum'] == ['low', 'medium', 'high'] and 'description' in x['x-ming.ambience']['schema']['properties'], x"
check "design_voice lists all three; generate lists the 16.8B, 2 to 10 s" py "
import json; ops = {o['operation']: o for o in json.load(open('$OUT/operations.json'))['operations']}
d = {x['id'] for x in ops['audio.design_voice']['models']}; assert {'$M3', '$OMNI', '$LARGE'} <= d and '$V' not in d, d
g = {x['id']: x for x in ops['audio.generate']['models']}['$LARGE']
assert (g['limits']['min_duration_s'], g['limits']['max_duration_s'], g['limits']['max_count']) == (2, 10, 4), g['limits']"
mes "http://127.0.0.1:$P/mes/v0/operations/audio.speak/models/$V/voices" > "$OUT/voices.json"
check "Ming-3.0's 228 voices on $V, by ASCII id, with the Chinese name in the title" py "
import json, re; v = json.load(open('$OUT/voices.json'))['voices']; assert len(v) == 228, len(v)
assert all(re.fullmatch(r'[A-Za-z0-9_.:-]+', x['id']) for x in v)
by = {x['id']: x for x in v}; assert by['ling-xiaorou']['title'].startswith('灵小柔') and by['US_Emma']['languages'] == ['en'], by['ling-xiaorou']"

# 2. Speak.
EN='Gaea speaks. This sentence came from a signed plugin.'
U() { print -r -- '{"upload":"'$(upload "${1:-$REF}" audio/wav)'"}' }
t0=$(py 'import time; print(time.time())')
job "$(body audio.speak '{"text":'"$(jtext "$EN")"'}' '{"seed":42}' $M3)" > "$OUT/job-m3-default.json"
say "      m3-default, cold: $(py "import time; print(round(time.time()-$t0, 2))") s from submit to settled (launch, prepare, speak)"
job "$(body audio.speak '{"text":"Good morning. [pause 0.5s] The kettle is on, and the post has come."}' '{"seed":3,"voice":"US_Emma"}' $V)" > "$OUT/job-m3-preset.json"
job "$(body audio.speak '{"text":"今天天气很好，我们去公园散步吧。"}' '{"seed":4,"voice":"ling-xiaorou"}' $V)" > "$OUT/job-m3-preset-zh.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"',"voice_ref":'"$(U)"',"voice_ref_text":'"$(jtext "$REFTEXT")"'}' '{"seed":9}' $M3)" > "$OUT/job-m3-clone.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"',"voice_ref":'"$(U)"'}' '{"seed":9,"emotion":{"label":"happy"},"speed":0.7}' $M3 '{"x-ming.pitch":"high"}')" > "$OUT/job-m3-control.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"',"voice_ref":'"$(U)"'}' '{"seed":9,"speed":1.5}' $M3)" > "$OUT/job-m3-fast.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"',"voice_ref":'"$(U)"',"voice_ref_text":'"$(jtext "$REFTEXT")"'}' '{"seed":9,"emotion":{"label":"happy","intensity":0.5}}' $M3)" > "$OUT/job-m3-textcontrol.json"
job "$(body audio.speak '{"text":"Bonjour, je vous lis cette phrase en français."}' '{"seed":11,"language":"fr"}' $M3)" > "$OUT/job-m3-french.json"
job "$(body audio.speak '{"text":"Good evening, and welcome back."}' '{"seed":5,"emotion":{"description":"a deep, slow male voice, like a late-night radio host"}}' $M3)" > "$OUT/job-m3-described.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"'}' '{"seed":42}' $OMNI)" > "$OUT/job-omni-default.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"',"voice_ref":'"$(U)"',"voice_ref_text":'"$(jtext "$REFTEXT")"'}' '{"seed":9}' $OMNI)" > "$OUT/job-omni-clone.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"',"voice_ref":'"$(U)"'}' '{"seed":21}' $OMNI '{"x-ming.ambience":{"description":"Birds chirping"}}')" > "$OUT/job-omni-bed.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"',"voice_ref":'"$(U)"'}' '{"seed":21}' $OMNI)" > "$OUT/job-omni-speaker.json"
SL=$ROOT/scripts/fixtures/speechlike.wav
job "$(body audio.speak '{"text":"Hello from the conformance suite.","voice_ref":'"$(U "$SL")"',"voice_ref_text":"Hello from the reference clip."}' '{"seed":1}' $OMNI)" > "$OUT/job-omni-fallback.json"
job "$(body audio.speak '{"text":'"$(jtext "$EN")"',"voice_ref":'"$(U "$LARGE_REF")"',"voice_ref_text":'"$(jtext "$LARGE_REF_TEXT")"'}' '{"seed":9}' $LARGE)" > "$OUT/job-large-clone.json"
SPEAK=(m3-default m3-preset m3-preset-zh m3-clone m3-control m3-fast m3-textcontrol m3-french m3-described omni-default omni-clone omni-bed omni-speaker omni-fallback large-clone)
for n in $SPEAK; do check "$n succeeds" ok "$OUT/job-$n.json"; fetch "$OUT/job-$n.json" "$OUT/gaea-$n"; done
check "m3-default: a 44.1 kHz mono 16-bit WAV in its own voice, seed 42" zsh -c "$(typeset -f py wavfacts); wavfacts $OUT/gaea-m3-default-0.wav && py \"import json; e = json.load(open('$OUT/job-m3-default.json'))['result']['effective']; assert e['x-ming.voice'] == 'default' and e['seed'] == 42 and e['language'] == 'en', e\""
check "provenance names the built-in voice" py "
import json; p = json.load(open('$OUT/job-m3-preset.json'))['result']['provenance']; assert p.get('voice') in ('US_Emma', {'id': 'US_Emma'}) or 'US_Emma' in json.dumps(p.get('voice')), p"
check "the pause is at least 0.4 s of silence" test $(py "print(int($(longest_silence $OUT/gaea-m3-preset-0.wav) >= 0.4))") = 1
check "the clone, the control and the described voice report their mode" py "
import json; v = lambda n: json.load(open('$OUT/job-' + n + '.json'))['result']['effective']['x-ming.voice']
assert (v('m3-clone'), v('m3-control'), v('m3-described'), v('omni-bed')) == ('clone', 'speaker', 'described', 'speaker')"
check "speed 0.7 runs slow with param_adjusted, and is longer than 1.5 (fast)" zsh -c "$(typeset -f py warned frames); warned $OUT/job-m3-control.json param_adjusted && test \$(frames $OUT/gaea-m3-control-0.wav) -gt \$(frames $OUT/gaea-m3-fast-0.wav)"
check "a transcript beside an emotion is set aside (voice_ref_text_ignored); intensity warns" zsh -c "$(typeset -f py warned); warned $OUT/job-m3-textcontrol.json voice_ref_text_ignored && warned $OUT/job-m3-textcontrol.json emotion_intensity_ignored"
check "French by name reports fr" test "$(eff $OUT/job-m3-french.json language)" = fr
check "a clone the model can't finish falls back to the clip's speaker, and says so (voice_ref_text_ignored, x-ming.clone_fallback)" py "
import json; j = json.load(open('$OUT/job-omni-fallback.json')); e = j['result']['effective']
assert e['x-ming.voice'] == 'speaker' and e.get('x-ming.clone_fallback') is True, e
w = [x for x in j['warnings'] if x['code'] == 'voice_ref_text_ignored']; assert w and 'not a clone' in w[0]['message'], j['warnings']"
check "the bird bed changes the take (the same seed without it differs)" zsh -c "! cmp -s $OUT/gaea-omni-bed-0.wav $OUT/gaea-omni-speaker-0.wav"

# 3. Design, and the designed voice cloned back through an asset.
DESC='一位四十多岁的女性，声音温暖低沉，语速从容，略带沙哑。'
job "$(body audio.design_voice '{"description":'"$(jtext "$DESC")"'}' '{"count":2,"seed":7,"language":"en"}' $M3)" > "$OUT/job-m3-design.json"
fetch "$OUT/job-m3-design.json" "$OUT/gaea-m3-design"
check "design_voice: two samples, effective seed 7 and the sample text" py "
import json; j = json.load(open('$OUT/job-m3-design.json')); assert j['outcome'] == 'succeeded', j; r = j['result']
assert [o['name'] for o in r['outputs']] == ['samples', 'samples'] and r['effective']['seed'] == 7, r
assert r['effective']['text'].startswith('Hello!'), r['effective']"
SAMPLE=$(eff "$OUT/job-m3-design.json" text)
A=$(asset "$OUT/gaea-m3-design-0.wav" audio/wav); say "      asset: $A"
CT='The clone reads a new line now, in the voice it was given.'
DBODY=$(body audio.speak '{"text":'"$(jtext "$CT")"',"voice_ref":{"asset":"'$A'"},"voice_ref_text":'"$(jtext "$SAMPLE")"'}' '{"seed":13}' $M3)
job "$DBODY" > "$OUT/job-m3-designed-clone.json"; fetch "$OUT/job-m3-designed-clone.json" "$OUT/gaea-m3-designed-clone"
job "$DBODY" > "$OUT/job-m3-designed-clone2.json"; fetch "$OUT/job-m3-designed-clone2.json" "$OUT/gaea-m3-designed-clone2"
check "the designed voice cloned from its asset" test "$(eff $OUT/job-m3-designed-clone.json x-ming.voice)" = clone
check "a second job on the asset is the same WAV" cmp "$OUT/gaea-m3-designed-clone-0.wav" "$OUT/gaea-m3-designed-clone2-0.wav"
check "the run carried the asset id to the worker" zsh -c "grep -h '\"type\":\"run\"' $H/Logs/sessions/com.xocialize.gaea.ming-tts-*.gpp | grep -q '\"voice_ref\":\[\"$A\"\]'"
mes -X DELETE "http://127.0.0.1:$P/mes/v0/assets/$A" -o /dev/null -w '%{http_code}\n' > "$WORK/delete.status"; sleep 2
check "deleting the asset (204) sends asset_removed to the worker" zsh -c "grep -q '^204' $WORK/delete.status && grep -h asset_removed $H/Logs/sessions/com.xocialize.gaea.ming-tts-*.gpp | grep -q '$A'"
job "$(body audio.speak '{"text":"After the asset is gone.","voice_ref":'"$(U "$OUT/gaea-m3-design-0.wav")"'}' '{"seed":14}' $M3)" > "$OUT/job-m3-after-asset.json"
check "the worker still runs after asset_removed" ok "$OUT/job-m3-after-asset.json"

# 4. Sounds on the 16.8B.
job "$(body audio.generate '{"prompt":"A dog barking"}' '{"seed":5,"duration_s":4,"count":2}' $LARGE)" > "$OUT/job-large-sound.json"
fetch "$OUT/job-large-sound.json" "$OUT/gaea-large-sound"
job "$(body audio.generate '{"prompt":"Thunder rumbling in the distance"}' '{"seed":8}' $LARGE)" > "$OUT/job-large-sound-free.json"
fetch "$OUT/job-large-sound-free.json" "$OUT/gaea-large-sound-free"
check "two 4 s sounds, exact to the frame (176400), seed 5" zsh -c "$(typeset -f py frames); test \$(frames $OUT/gaea-large-sound-0.wav) = 176400 && test \$(frames $OUT/gaea-large-sound-1.wav) = 176400 && test \$(py \"import json; print(json.load(open('$OUT/job-large-sound.json'))['result']['effective']['seed'])\") = 5"
check "a sound the model ends itself reports its length (2 to 11 s)" py "
import json, wave; j = json.load(open('$OUT/job-large-sound-free.json')); d = j['result']['effective']['duration_s']
n = wave.open('$OUT/gaea-large-sound-free-0.wav').getnframes(); assert 2 <= d <= 11 and abs(d - n / 44100) < 0.002, (d, n)"
refuse "$(body audio.generate '{"prompt":"A door slams"}' '{"duration_s":12}' $LARGE)" "$WORK/r-sound-long.json"
check "a 12 s sound is 422 out_of_limits at submit" refused "$WORK/r-sound-long.json" 422 out_of_limits duration_s
job "$(body audio.generate '{"prompt":"A door slams"}' '{"seed":1,"negative_prompt":"music"}' $LARGE)" > "$OUT/job-r-negative.json"
check "a negative prompt is refused (unsupported_parameter)" zsh -c "$(typeset -f py); py \"import json; j = json.load(open('$OUT/job-r-negative.json')); e = j.get('error') or {}; assert e.get('code') == 'unsupported_parameter' and e.get('param') == 'negative_prompt', j\""

# 5. Routing with no model named: Ming is named-only.
job "$(body audio.speak '{"text":"Hello there."}' '{"seed":1}')" > "$OUT/route-speak.json"
check "speak with no model named goes to kokoro-82m" test "$(model $OUT/route-speak.json)" = kokoro-82m
refuse "$(body audio.design_voice '{"description":"a bright young voice"}' '{"seed":1}')" "$WORK/r-route-design.json"
refuse "$(body audio.generate '{"prompt":"A dog barking"}' '{"seed":1}')" "$WORK/r-route-generate.json"
check "design_voice with no model named is refused: no default offer" grep -q '^4' "$WORK/r-route-design.json.status"
check "generate with no model named is refused: no default offer" grep -q '^4' "$WORK/r-route-generate.json.status"

# 6. Reference formats.
afconvert -f WAVE -d LEI24 "$REF" "$WORK/ref24.wav"; afconvert -f WAVE -d LEF32 "$REF" "$WORK/reff32.wav"
afconvert -f flac -d flac "$REF" "$WORK/ref.flac"; afconvert -f WAVE -d LEI16 -c 2 "$REF" "$WORK/refstereo.wav"
py "
import wave; w = wave.open('$REF'); p = w.getparams(); f = w.readframes(p.nframes)
for s in (40, 20):
    o = wave.open('$WORK/ref%d.wav' % s, 'wb'); o.setparams(p); n = int(s * p.framerate)
    o.writeframes((f * (n // p.nframes + 1))[:n * p.sampwidth]); o.close()"
for f in ref24.wav:audio/wav reff32.wav:audio/wav ref.flac:audio/flac refstereo.wav:audio/wav ref40.wav:audio/wav; do
  n=${f%%:*}; u=$(upload "$WORK/$n" ${f#*:})
  job "$(body audio.speak '{"text":"Short line.","voice_ref":{"upload":"'$u'"}}' '{"seed":4}' $OMNI)" > "$OUT/job-ref-$n.json"
done
u=$(upload "$WORK/ref20.wav" audio/wav)
job "$(body audio.speak '{"text":"Short line.","voice_ref":{"upload":"'$u'"},"voice_ref_text":'"$(jtext "$REFTEXT")"'}' '{"seed":4}' $OMNI)" > "$OUT/job-ref-ref20.wav.json"
for n in ref24.wav reff32.wav ref.flac; do check "a $n reference is accepted" ok "$OUT/job-ref-$n.json"; done
check "a stereo reference is mixed down, with audio_downmixed" zsh -c "$(typeset -f py ok warned); ok $OUT/job-ref-refstereo.wav.json && warned $OUT/job-ref-refstereo.wav.json audio_downmixed"
check "a 40 s reference is trimmed to 30 s, with voice_ref_trimmed" py "
import json; j = json.load(open('$OUT/job-ref-ref40.wav.json')); assert j['outcome'] == 'succeeded', j
assert 'voice_ref_trimmed' in [w['code'] for w in j.get('warnings', [])] and j['result']['effective']['x-ming.voice_ref_s'] == 30, j"
check "a 20 s clip with its transcript gives its speaker only (voice_ref_text_ignored)" py "
import json; j = json.load(open('$OUT/job-ref-ref20.wav.json')); assert j['outcome'] == 'succeeded', j
assert 'voice_ref_text_ignored' in [w['code'] for w in j.get('warnings', [])] and j['result']['effective']['x-ming.voice'] == 'speaker', j"

# 7. Refusals. At submit, MESKit's gates read the offer:
refuse "$(body audio.speak '{"text":"hi","voice_ref":'"$(U)"'}' '{"voice":"US_Emma"}' $V)" "$WORK/r-voice-and-ref.json"
refuse "$(body audio.speak '{"text":"hi"}' '{"voice":"US_Emma"}' $M3)" "$WORK/r-m3-voice.json"
refuse "$(body audio.speak '{"text":"hi"}' '{"voice":"US_Emma","emotion":{"label":"sad"}}' $V)" "$WORK/r-v-emotion.json"
refuse "$(body audio.speak '{"text":"hi"}' '{"voice":"US_Emma","speed":1.5}' $V)" "$WORK/r-v-speed.json"
refuse "$(body audio.speak '{"text":"hi","voice_ref":'"$(U)"'}' '{}' $V)" "$WORK/r-v-ref.json"
refuse "$(body audio.speak '{"text":"hi"}' '{"emotion":{"label":"excited"}}' $M3)" "$WORK/r-emotion.json"
refuse "$(body audio.speak '{"text":"bonjour"}' '{"language":"fr"}' $OMNI)" "$WORK/r-omni-fr.json"
refuse "$(body audio.speak '{"text":"hi"}' '{"emotion":{"description":"sleepy"}}' $OMNI)" "$WORK/r-omni-description.json"
refuse "$(body audio.speak '{"text":"hi"}' '{"target_duration_s":2}' $M3)" "$WORK/r-target.json"
refuse "$(body audio.speak '{"text":"hi"}' '{"seed":4294967296}' $M3)" "$WORK/r-seed.json"
refuse "$(body audio.design_voice '{"description":"x"}' '{"count":5}' $M3)" "$WORK/r-count.json"
for f in $WORK/r-*.json; do say "      $(basename $f .json): $(cat $f.status) $(py "import json; e=json.load(open('$f')).get('error', {}); print(e.get('code'), e.get('param'), '-', (e.get('message') or '')[:110])")"; done
check "voice with voice_ref is 400" grep -q '^400' "$WORK/r-voice-and-ref.json.status"
check "a built-in voice on $M3 is 422: the voices are $V's" refused "$WORK/r-m3-voice.json" 422 unsupported_parameter voice
check "an emotion on $V is 422 at submit: a built-in voice takes none" refused "$WORK/r-v-emotion.json" 422 unsupported_parameter emotion
check "speed on $V is 422 at submit" refused "$WORK/r-v-speed.json" 422 unsupported_parameter speed
check "a voice_ref on $V is 422 at submit" grep -q '^422' "$WORK/r-v-ref.json.status"
check "an emotion outside the list is 422" refused "$WORK/r-emotion.json" 422 unsupported_parameter emotion
check "French on Ming-omni is 422" refused "$WORK/r-omni-fr.json" 422 unsupported_parameter language
check "an emotion description on Ming-omni is 422" refused "$WORK/r-omni-description.json" 422 unsupported_parameter emotion
check "target_duration_s is 422" refused "$WORK/r-target.json" 422 unsupported_parameter target_duration_s
check "a seed of 2^32 is 422" refused "$WORK/r-seed.json" 422 out_of_limits seed
check "five design samples is 422" refused "$WORK/r-count.json" 422 out_of_limits count
# … and at run, the worker's own, before the model runs:
LONG='This sentence is long enough to need more than one take. It goes on, and on, and then on again for good measure, well past one sentence.'
job "$(body audio.speak '{"text":"Hello there."}' '{"seed":1,"emotion":{"label":"happy"}}' $M3)" > "$OUT/job-r-own-emotion.json"
job "$(body audio.speak '{"text":'"$(jtext "$LONG")"'}' '{"seed":1}' $OMNI)" > "$OUT/job-r-own-long.json"
job "$(body audio.speak '{"text":"Hello there."}' '{"seed":1}' $OMNI '{"x-ming.ambience":{"description":"Rain"}}')" > "$OUT/job-r-own-bed.json"
job "$(body audio.speak '{"text":"Say <audio> now, please."}' '{"seed":1}' $M3)" > "$OUT/job-r-token.json"
job "$(body audio.speak '{"text":"Hello there.","voice_ref":'"$(U)"'}' '{"seed":1}' $M3 '{"x-ming.ambience":{"description":"Rain"}}')" > "$OUT/job-r-m3-bed.json"
job "$(body audio.speak '{"text":'"$(jtext "$LONG")"'}' '{"seed":1,"voice":"US_Emma"}' $V)" > "$OUT/job-long-preset.json"
check "an emotion on the model's own voice is refused (unsupported_parameter emotion)" failedwith "$OUT/job-r-own-emotion.json" unsupported_parameter emotion
check "long text in the model's own voice is refused (out_of_limits text)" failedwith "$OUT/job-r-own-long.json" out_of_limits text
check "a bed on the model's own voice is refused" failedwith "$OUT/job-r-own-bed.json" unsupported_parameter x-ming.ambience
check "x-ming.ambience on Ming-3.0 never reaches the worker: Gaea forwards an extension only to models whose offer declares it" py "
import json; j = json.load(open('$OUT/job-r-m3-bed.json')); assert j.get('outcome') == 'succeeded', j
w = j['result']['effective']['model_params']['x-gaea.worker']['effective']; assert 'x-ming.ambience' not in w, w"
check "a control token in the text is refused" py "import json; j = json.load(open('$OUT/job-r-token.json')); assert j.get('outcome') == 'failed' and '<audio>' in json.dumps(j.get('error')), j"
check "the same long text in a built-in voice runs" ok "$OUT/job-long-preset.json"

$CLI ledger > "$OUT/ledger.txt" 2>&1
stop $P

# 8. The in-process side.
inproc() { "$INPROC" "$@" --models-root "$MODELS" 2>> "$LOG" | tail -1 }
inproc speak --model $M3 --seed 42 --text "$EN" --out "$OUT/inproc-m3-default.wav" > "$OUT/inproc-m3-default.json"
inproc speak --model $V --seed 3 --voice US_Emma --text 'Good morning. [pause 0.5s] The kettle is on, and the post has come.' --out "$OUT/inproc-m3-preset.wav" > /dev/null
inproc speak --model $V --seed 4 --voice ling-xiaorou --text '今天天气很好，我们去公园散步吧。' --out "$OUT/inproc-m3-preset-zh.wav" > /dev/null
inproc speak --model $M3 --seed 9 --ref "$REF" --ref-text "$REFTEXT" --text "$EN" --out "$OUT/inproc-m3-clone.wav" > /dev/null
inproc speak --model $M3 --seed 9 --ref "$REF" --emotion happy --speed 0.7 --pitch high --text "$EN" --out "$OUT/inproc-m3-control.wav" > /dev/null
inproc speak --model $M3 --seed 9 --ref "$REF" --speed 1.5 --text "$EN" --out "$OUT/inproc-m3-fast.wav" > /dev/null
inproc speak --model $M3 --seed 9 --ref "$REF" --ref-text "$REFTEXT" --emotion happy --text "$EN" --out "$OUT/inproc-m3-textcontrol.wav" > /dev/null
inproc speak --model $M3 --seed 11 --language fr --text 'Bonjour, je vous lis cette phrase en français.' --out "$OUT/inproc-m3-french.wav" > /dev/null
inproc speak --model $M3 --seed 5 --emotion-description 'a deep, slow male voice, like a late-night radio host' --text 'Good evening, and welcome back.' --out "$OUT/inproc-m3-described.wav" > /dev/null
inproc speak --model $OMNI --seed 42 --text "$EN" --out "$OUT/inproc-omni-default.wav" > /dev/null
inproc speak --model $OMNI --seed 9 --ref "$REF" --ref-text "$REFTEXT" --text "$EN" --out "$OUT/inproc-omni-clone.wav" > /dev/null
inproc speak --model $OMNI --seed 21 --ref "$REF" --ambience 'Birds chirping' --text "$EN" --out "$OUT/inproc-omni-bed.wav" > /dev/null
inproc speak --model $OMNI --seed 21 --ref "$REF" --text "$EN" --out "$OUT/inproc-omni-speaker.wav" > /dev/null
inproc speak --model $OMNI --seed 1 --ref "$SL" --ref-text 'Hello from the reference clip.' --text 'Hello from the conformance suite.' --out "$OUT/inproc-omni-fallback.wav" > /dev/null
inproc speak --model $LARGE --seed 9 --ref "$LARGE_REF" --ref-text "$LARGE_REF_TEXT" --text "$EN" --out "$OUT/inproc-large-clone.wav" > "$OUT/inproc-large-clone.json"
inproc design --model $M3 --description "$DESC" --count 2 --seed 7 --language en --out-dir "$OUT/inproc-m3-design" > "$OUT/inproc-m3-design.json"
inproc speak --model $M3 --seed 13 --ref "$OUT/gaea-m3-design-0.wav" --ref-text "$SAMPLE" --text "$CT" --out "$OUT/inproc-m3-designed-clone.wav" > /dev/null
inproc sound --model $LARGE --prompt 'A dog barking' --duration 4 --count 2 --seed 5 --out-dir "$OUT/inproc-large-sound" > /dev/null
inproc sound --model $LARGE --prompt 'Thunder rumbling in the distance' --seed 8 --out-dir "$OUT/inproc-large-sound-free" > /dev/null
for n in $SPEAK m3-designed-clone; do check "$n through Gaea is ming-tts-inproc's WAV, byte for byte" cmp "$OUT/gaea-$n-0.wav" "$OUT/inproc-$n.wav"; done
for i in 0 1; do check "design sample $i through Gaea is ming-tts-inproc's, byte for byte" cmp "$OUT/gaea-m3-design-$i.wav" "$OUT/inproc-m3-design/samples-$i.wav"; done
for i in 0 1; do check "sound $i through Gaea is ming-tts-inproc's, byte for byte" cmp "$OUT/gaea-large-sound-$i.wav" "$OUT/inproc-large-sound/sounds-$i.wav"; done
check "the sound the model ended through Gaea is ming-tts-inproc's, byte for byte" cmp "$OUT/gaea-large-sound-free-0.wav" "$OUT/inproc-large-sound-free/sounds-0.wav"
check "every take through Gaea is audible (peak at least 1000 of 32767)" py "
import wave, array, glob
quiet = {f: max(map(abs, array.array('h', wave.open(f).readframes(wave.open(f).getnframes())))) for f in glob.glob('$OUT/gaea-*.wav')}
quiet = {f: p for f, p in quiet.items() if p < 1000}; assert not quiet, quiet"
say "      in-process m3-default: $(cat "$OUT/inproc-m3-default.json")"
say "      in-process large-clone: $(cat "$OUT/inproc-large-clone.json")"

for s in $H/Logs/sessions/*.gpp; do check "transcript $(basename $s) passes validate.py" python3 $SPEC/tools/validate.py --transcript "$s"; done
mkdir -p "$OUT/sessions"; cp $H/Logs/sessions/*.gpp "$OUT/sessions/"
say "== $pass passed, $fail failed"
exit $(( fail > 0 ))
