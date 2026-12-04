import Foundation
import GaeaPluginKit
import GaeaProtocol
import MLX
import MLXMingTTS
import MLXToolKit
import MingTTSCore

// gaea-plugin-ming-tts: Ant Group's Ming TTS family on MES Audio 0.1 (AB-A-0356), from mlx-ming-tts-swift 0.2.0. Three
// models, each one engine package, each named-only (no request reaches one unless it names the model):
//
// - `ming-3.0-tts-0.5b` (Ming3Package, MIT weights): audio.speak in seven languages, in its own voice or a voice from a
//   reference clip, with the controls; audio.design_voice.
// - `ming-3.0-tts-0.5b-voices` (the same package and weights, loaded separately, 0.1.1): audio.speak in the 228 built-in
//   voices and nothing else. A built-in voice takes no control, and MES gates each offer's parameters on their own, so
//   an offer listing voices and emotions would promise a pair the model refuses (MES conformance AUDIO-006).
// - `ming-omni-tts-0.5b` (MingOmniPackage, Apache-2.0): audio.speak in Chinese and English, the better cloner, and a sound
//   bed under the speech in the same pass (`x-ming.ambience`); audio.design_voice.
// - `ming-omni-tts-16.8b-a3b` (MingOmniLargePackage, Apache-2.0, 4-bit): Ming-omni's speech on a mixture-of-experts
//   backbone, audio.design_voice, and sound effects of 2 to 10 s on audio.generate. Its two-speaker scenes have no MES
//   operation yet (Audio §7 names `audio.speak_dialog` for later), so the plugin doesn't offer them.
//
// The model takes a request in one of two modes, and MES's parameters are independent, so the worker decides the mode:
// - **clone**: `voice_ref` with `voice_ref_text`, no control. The clip is an acoustic prompt; at most 12 s.
// - **control**: everything else. The voice is the clip's speaker (`voice_ref` without its transcript), a built-in voice,
//   a described voice, or the model's own; emotion, speed and the `x-ming.*` controls apply here. A request with a
//   transcript AND a control runs in control mode, the transcript set aside (`voice_ref_text_ignored`), because the
//   model ignores controls beside one; so does a clone reference over 12 s, which the model can't clone from.
//
// A clone the model can't finish (its step budget; a transcript that doesn't match the clip, or a clip that isn't clear
// speech) is drawn again whole in the clip's speaker, with `voice_ref_text_ignored` and `x-ming.clone_fallback` (0.1.1).
//
// What the packages refuse, the worker refuses before anything runs, with the MES code: a control on the model's own
// voice (it needs a speaker to hold), a control beside a built-in voice (the voice is itself the caption), and more than
// one sentence (24 words or Chinese characters) in the model's own or a described voice (it would change between
// sentences).
//
// MES `speed` is a number; Ming has three speeds. 0.85 or less runs slow, 1.15 or more fast, anything between at the
// natural pace, and a value that isn't one of those three steps warns `param_adjusted` (Audio §1.9).
//
// Each package seeds MLX's random state itself after it reads the reference: the same request gives the same WAV, here
// and in ming-tts-inproc. The packages keep no voice cache, so an asset's removal needs nothing from the worker.

/// The three models.
public enum Variant: String, Sendable, CaseIterable {
    case ming3 = "ming-3.0-tts-0.5b"
    /// Ming-3.0's 228 built-in voices, a model of their own (0.1.1): a built-in voice takes no control, and MES gates
    /// each offer's parameters on their own, so the voices and the controls can't share one offer. Same weights,
    /// loaded separately.
    case ming3Voices = "ming-3.0-tts-0.5b-voices"
    case omni = "ming-omni-tts-0.5b"
    case omniLarge = "ming-omni-tts-16.8b-a3b"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ming3: "Ming-3.0-tts 0.5B"
        case .ming3Voices: "Ming-3.0-tts 0.5B, built-in voices"
        case .omni: "Ming-omni-tts 0.5B"
        case .omniLarge: "Ming-omni-tts 16.8B-A3B"
        }
    }
    /// The languages each speaks (MES base subtags).
    public var languages: [String] { isMing3 ? ["zh", "en", "de", "es", "fr", "ja", "ko"] : ["zh", "en"] }
    /// Ming-3.0's checkpoint, either id.
    public var isMing3: Bool { self == .ming3 || self == .ming3Voices }
    /// Ming-3.0 takes a freeform direction (`emotion.description`); Ming-omni a label only; built-in voices none.
    public var emotionDescription: Bool { self == .ming3 }
    public var builtInVoices: Bool { self == .ming3Voices }
    public var ambience: Bool { !isMing3 }
}

public let maxTextChars = 1000, maxDescriptionChars = 300, maxSamples = 4
public let maxSoundPromptChars = 300, minSoundSeconds = 2.0, maxSoundSeconds = 10.0, maxSounds = 4
public let pitchParam = "x-ming.pitch", volumeParam = "x-ming.volume", ambienceParam = "x-ming.ambience"

/// The MES emotion labels the packages map to Ming's caption (melancholic as sad, Ming's nearest); `neutral` sends none.
public let emotions = ["neutral", "happy", "sad", "angry", "afraid", "disgusted", "surprised", "calm", "melancholic"]

public func lanes(_ v: Variant) -> [LaneDefinition] {
    switch v {
    case .ming3, .ming3Voices: [LaneDefinition(id: "bf16", default: true, configuration: Ming3Configuration())]
    case .omni: [LaneDefinition(id: "bf16", default: true, configuration: MingOmniConfiguration())]
    case .omniLarge: [LaneDefinition(id: "int4", default: true, configuration: MingOmniLargeConfiguration())]
    }
}

func refusal(_ message: String, param: String, mesCode: String = "unsupported_parameter") -> GPPError {
    GPPError(.invalidRequest, message, detail: ["param": .string(param), "mes_code": .string(mesCode)])
}

/// The package's own check of an engine request, before anything runs: what it would refuse is refused now.
func check(_ request: TTSRequest, _ v: Variant) throws {
    let variant: MingVariant = switch v { case .ming3, .ming3Voices: .ming3; case .omni: .omni; case .omniLarge: .omniLarge }
    do { _ = try MingPlan.make(request, variant: variant) } catch let error as PackageError {
        if case .unsupportedRequestFeature(let what) = error { throw GPPError(.invalidRequest, "\(v.title): \(what)") }
        throw error
    }
}

// MARK: - speak

/// How the voice is chosen.
public enum VoiceMode: String, Sendable {
    /// The model's own voice.
    case `default`
    /// A built-in voice (Ming-3.0).
    case preset
    /// A clone from the clip and its transcript.
    case clone
    /// The clip's speaker, without its transcript (control mode).
    case speaker
    /// A voice made by `emotion.description` alone (Ming-3.0).
    case described
}

/// What a speak job asks of the package, validated.
public struct SpeakPlan: Sendable {
    public var variant: Variant
    public var pieces: [Piece]
    public var mode: VoiceMode
    public var preset: String?
    public var reference: Data?
    public var transcript: String?
    public var emotion: TTSEmotion?
    /// The caption keys: speed, pitch, volume, language, ambience, ambienceSNR.
    public var controls: MetaData
    public var seed: UInt64
    public var warnings: [Warning]
    public var effective: [String: JSONValue]
}

/// Ming's speed step for an MES speed, and whether it is exactly what was asked.
public func speedStep(_ speed: Double) -> (step: String?, exact: Bool) {
    if speed <= 0.85 { return ("slow", false) }
    if speed >= 1.15 { return ("fast", false) }
    return (nil, speed == 1)
}

public func speakPlan(_ v: Variant, text: String?, voice: String?, reference wav: Data?, transcript: String?, language tag: String?,
                      emotion value: JSONValue?, speed: Double?, pitch: String?, volume: String?, ambience: JSONValue?,
                      seed: UInt64) throws -> SpeakPlan {
    guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw refusal("audio.speak needs text.", param: "text", mesCode: "invalid_request")
    }
    guard text.count <= maxTextChars else {
        throw refusal("\(v.title) speaks at most \(maxTextChars) characters at a time.", param: "text", mesCode: "out_of_limits")
    }
    let pieces = try plan(text)
    var warnings: [Warning] = []
    var effective: [String: JSONValue] = ["seed": .int(Int64(seed))]
    var controls: MetaData = [:]

    // Language: a gate on Ming-omni; Ming-3.0's language line, from the script when none is named.
    let lang = try language(tag, among: v.languages, model: v.title)
    if v.isMing3 {
        let names = ["zh": "Chinese", "en": "English", "de": "German", "es": "Spanish", "fr": "French", "ja": "Japanese", "ko": "Korean"]
        if let lang { controls["language"] = .string(names[lang]!) }
        effective["language"] = .string(lang ?? scriptLanguage(text))
    } else if let lang {
        effective["language"] = .string(lang)
    }

    // Emotion: a label, or (Ming-3.0) a freeform direction, which wins as it says more.
    var typed: TTSEmotion?
    if let value {
        effective["emotion"] = value
        if value["intensity"] != nil {
            warnings.append(Warning(code: "emotion_intensity_ignored", message: "Ming takes no emotion intensity.", param: "emotion"))
        }
        if let description = value["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
            guard v.emotionDescription else {
                throw refusal("\(v.title) takes an emotion label, not a description.", param: "emotion")
            }
            guard description.count <= maxDescriptionChars else {
                throw refusal("An emotion description is at most \(maxDescriptionChars) characters.", param: "emotion", mesCode: "out_of_limits")
            }
            typed = .textDescription(description)
        } else if let label = value["label"]?.stringValue {
            guard emotions.contains(label) else { throw refusal("\(v.title) can't act \(label).", param: "emotion") }
            if label != "neutral" { typed = .categorical(label) }
        }
    }

    // Speed: three steps.
    if let speed {
        guard (0.5...2).contains(speed) else { throw refusal("speed is 0.5 to 2.", param: "speed", mesCode: "out_of_limits") }
        let (step, exact) = speedStep(speed)
        effective["speed"] = .double(speed)
        if let step { controls["speed"] = .string(step); effective["x-ming.speed"] = .string(step) }
        if !exact {
            warnings.append(Warning(code: "param_adjusted",
                                    message: "Ming has three speeds: \(speed) ran \(step ?? "at its natural pace").", param: "speed"))
        }
    }
    for (name, value) in [(pitchParam, pitch), (volumeParam, volume)] {
        guard let value else { continue }
        guard ["low", "medium", "high"].contains(value) else { throw refusal("\(name) is low, medium or high.", param: name) }
        controls[name == pitchParam ? "pitch" : "volume"] = .string(value)
        effective[name] = .string(value)
    }
    if let ambience {
        guard v.ambience else { throw refusal("\(v.title) lays no sound bed under the speech; Ming-omni does.", param: ambienceParam) }
        guard let description = ambience["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty else {
            throw refusal("\(ambienceParam) needs a description of the bed, e.g. \"Birds chirping\".", param: ambienceParam, mesCode: "invalid_request")
        }
        guard description.count <= maxDescriptionChars else {
            throw refusal("\(ambienceParam).description is at most \(maxDescriptionChars) characters.", param: ambienceParam, mesCode: "out_of_limits")
        }
        controls["ambience"] = .string(description)
        var echoed: [String: JSONValue] = ["description": .string(description)]
        if let snr = ambience["snr_db"]?.doubleValue {
            guard (0...40).contains(snr) else { throw refusal("\(ambienceParam).snr_db is 0 to 40.", param: ambienceParam, mesCode: "out_of_limits") }
            controls["ambienceSNR"] = .double(snr)
            echoed["snr_db"] = .double(snr)
        }
        effective[ambienceParam] = .object(echoed)
    }
    // A control is anything the model reads from its caption; the language line is not one.
    let controlNames = controls.keys.filter { $0 != "language" }.sorted()
    let hasControl = !controlNames.isEmpty || typed != nil
    let controlParam: String = typed != nil ? "emotion" : [
        "speed": "speed", "pitch": pitchParam, "volume": volumeParam, "ambience": ambienceParam, "ambienceSNR": ambienceParam,
    ][controlNames.first ?? ""] ?? "emotion"
    if case .textDescription = typed, !controlNames.isEmpty {
        throw refusal("An emotion description is a whole direction: it doesn't combine with speed, \(pitchParam) or \(volumeParam).",
                      param: controlParam)
    }

    // The voice.
    var mode = VoiceMode.default
    var preset: String?
    var clip: Data?
    var script: String?
    if let voice {
        guard v.builtInVoices else {
            throw refusal("\(v.title) has no built-in voices\(v == .ming3 ? "; \(Variant.ming3Voices.id) speaks them" : "").", param: "voice")
        }
        guard let entry = builtInVoices.first(where: { $0.id == voice }) else {
            throw refusal("\(v.title) has no voice \(voice).", param: "voice", mesCode: "invalid_request")
        }
        guard !hasControl else {
            throw refusal("A built-in voice is itself the delivery: it takes no \(controlParam). Pick a voice that has the emotion (ling-xinyuan-happy), or speak from a reference clip on \(Variant.ming3.id).",
                          param: controlParam)
        }
        preset = entry.name
        mode = .preset
        effective["voice"] = .string(voice)
    } else if v.builtInVoices {
        throw refusal("\(v.title) speaks only its built-in voices: name one in voice. \(Variant.ming3.id) speaks in its own voice or a clip's.",
                      param: wav == nil ? "voice" : "voice_ref", mesCode: wav == nil ? "invalid_request" : "unsupported_parameter")
    } else if let wav {
        let (checked, seconds, refWarnings) = try reference(wav)
        clip = checked
        warnings += refWarnings
        effective["x-ming.voice_ref_s"] = .double((seconds * 100).rounded() / 100)
        let said = transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let said, !said.isEmpty {
            if hasControl {
                warnings.append(Warning(code: "voice_ref_text_ignored",
                                        message: "The model ignores \(controlParam) beside a transcript, so the clip gave only its speaker.", param: "voice_ref_text"))
            } else if seconds > maxCloneSeconds {
                warnings.append(Warning(code: "voice_ref_text_ignored",
                                        message: "\(v.title) clones from at most \(Int(maxCloneSeconds)) s, so this \(String(format: "%.1f", seconds)) s clip gave only its speaker.", param: "voice_ref_text"))
            } else {
                guard said.count <= 400 else {
                    throw refusal("voice_ref_text is at most 400 characters.", param: "voice_ref_text", mesCode: "out_of_limits")
                }
                script = said
            }
        }
        mode = script == nil ? .speaker : .clone
    } else if case .textDescription = typed {
        mode = .described
    } else if hasControl {
        throw refusal("\(v.title) needs a speaker for \(controlParam): send voice_ref, whose speaker the delivery is applied to\(v.builtInVoices ? ", or describe the delivery in emotion.description" : "").",
                      param: controlParam)
    }
    // One sentence at most in a voice nothing holds steady from take to take.
    if mode == .default || mode == .described {
        for case .words(let words) in pieces where MingText.semanticLength(words) > MingText.maxFragmentLength {
            throw refusal("\(v.title) speaks one sentence (\(MingText.maxFragmentLength) words or Chinese characters) in \(mode == .default ? "its own voice" : "a described voice"); longer text needs voice_ref\(v.builtInVoices ? " or a built-in voice" : "").",
                          param: "text", mesCode: "out_of_limits")
        }
    }
    effective["x-ming.voice"] = .string(mode.rawValue)
    let plan = SpeakPlan(variant: v, pieces: pieces, mode: mode, preset: preset, reference: clip, transcript: script, emotion: typed,
                         controls: controls, seed: seed, warnings: warnings, effective: effective)
    for case .words(let words) in pieces { try check(request(plan, words: words), v) }
    return plan
}

/// The engine request for one piece of a speak plan.
public func request(_ plan: SpeakPlan, words: String) -> TTSRequest {
    var meta = plan.controls
    meta["seed"] = .int(Int(plan.seed))
    var voice = VoiceSelector(.auto)
    if let preset = plan.preset {
        voice = VoiceSelector(.named(preset))
    } else if let reference = plan.reference {
        voice = VoiceSelector(.referenceAudio(Audio(format: .wav, data: reference, sampleRate: nil, channels: 1)))
    }
    return TTSRequest(text: words, voice: voice, referenceTranscript: plan.transcript, emotion: plan.emotion, metaData: meta)
}

/// Draws `request` through `run` and returns the WAV. The package seeds MLX itself, after any reference encode.
public func draw(_ request: any WireRequest, run: (any WireRequest) async throws -> any CapabilityResponse) async throws -> Data {
    let response = try await run(request)
    if let tts = response as? TTSResponse { return tts.audio.data }
    if let sound = response as? SoundEffectResponse { return sound.audio.data }
    throw GPPError(.modelError, "Ming returned no audio.")
}

/// Whether `error` is the package's refusal to return a take it couldn't finish (its step budget).
func ranOutOfSteps(_ error: any Error) -> Bool { "\(error)".contains("within its step budget") }

extension SpeakPlan {
    /// The plan in control mode: the clip's speaker, the transcript set aside, with a warning that says so.
    public func speakerFallback() -> SpeakPlan {
        var plan = self
        plan.mode = .speaker
        plan.transcript = nil
        plan.effective["x-ming.voice"] = .string(VoiceMode.speaker.rawValue)
        plan.effective["x-ming.clone_fallback"] = true
        plan.warnings.append(Warning(code: "voice_ref_text_ignored",
            message: "\(variant.title) couldn't finish a clone from this clip and its transcript (they may not match, or the clip isn't clear speech), so it spoke in the clip's speaker alone: the voice is near the clip's, not a clone of it.",
            param: "voice_ref_text"))
        return plan
    }
}

/// The take for `plan`: every piece drawn and joined. A clone the model can't finish is drawn again whole in the
/// clip's speaker (control mode), with `voice_ref_text_ignored`; the plan that ran is returned with the audio.
public func speakTake(_ plan: SpeakPlan, run: @escaping (any WireRequest) async throws -> any CapabilityResponse) async throws -> (pcm: Data, plan: SpeakPlan) {
    do {
        return (try await speak(plan.pieces) { words in try await draw(request(plan, words: words), run: run) }, plan)
    } catch where plan.mode == .clone && ranOutOfSteps(error) {
        let fallback = plan.speakerFallback()
        return (try await speak(fallback.pieces) { words in try await draw(request(fallback, words: words), run: run) }, fallback)
    }
}

func speakOperation(_ v: Variant) -> EngineOperation {
    EngineOperation("audio.speak") { job, session in
        let plan = try speakPlan(v, text: try job.text("text"), voice: job.param("voice")?.stringValue,
                                 reference: try job.input("voice_ref").map { try Data(contentsOf: $0) },
                                 transcript: try job.text("voice_ref_text"), language: job.param("language")?.stringValue,
                                 emotion: job.param("emotion"), speed: job.param("speed")?.doubleValue,
                                 pitch: job.param(pitchParam)?.stringValue, volume: job.param(volumeParam)?.stringValue,
                                 ambience: job.param(ambienceParam), seed: seed(job))
        let (pcm, ran) = try await speakTake(plan) { try await session.run($0) }
        let url = session.outputDir.appending(path: "audio-0.wav")
        try wav16(pcm).write(to: url)
        return RunResult(outputs: [.file("audio", url, mediaType: "audio/wav")], effective: ran.effective, warnings: ran.warnings)
    }
}

// MARK: - design_voice

/// The sentence a design's samples read when the request gives none (Audio §3.1): one sentence, as a described voice
/// speaks one.
public let sampleSentences: [String: String] = [
    "en": "Hello! This is how I sound when I read a sentence aloud.",
    "zh": "你好！这是我朗读一句话时的声音。",
    "de": "Hallo! So klinge ich, wenn ich einen Satz vorlese.",
    "es": "¡Hola! Así suena mi voz cuando leo una frase en voz alta.",
    "fr": "Bonjour ! Voici ma voix quand je lis une phrase à voix haute.",
    "ja": "こんにちは。これが、文を読み上げるときの私の声です。",
    "ko": "안녕하세요! 제가 문장을 소리 내어 읽을 때 이런 목소리예요.",
]

/// What a design job asks: the description, the sample sentence, the language and how many samples.
public struct DesignPlan: Sendable {
    public var variant: Variant
    public var description: String
    public var text: String
    public var language: String
    public var count: Int
    public var seed: UInt64
}

public func designPlan(_ v: Variant, description: String?, text: String?, language tag: String?, count: Int?, seed: UInt64) throws -> DesignPlan {
    guard let description = description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty else {
        throw refusal("audio.design_voice needs a description.", param: "description", mesCode: "invalid_request")
    }
    guard description.count <= maxDescriptionChars else {
        throw refusal("A description is at most \(maxDescriptionChars) characters.", param: "description", mesCode: "out_of_limits")
    }
    let sentence = text?.trimmingCharacters(in: .whitespacesAndNewlines)
    let lang = try language(tag, among: v.languages, model: v.title) ?? sentence.map(scriptLanguage) ?? "en"
    let count = count ?? 1
    guard (1...maxSamples).contains(count) else {
        throw refusal("\(v.title) designs 1–\(maxSamples) samples at a time.", param: "count", mesCode: "out_of_limits")
    }
    let sample = sentence?.isEmpty == false ? sentence! : sampleSentences[lang]!
    guard MingText.semanticLength(sample) <= MingText.maxFragmentLength else {
        throw refusal("A described voice reads one sentence: the sample text is at most \(MingText.maxFragmentLength) words or Chinese characters.",
                      param: "text", mesCode: "out_of_limits")
    }
    let plan = DesignPlan(variant: v, description: description, text: sample, language: lang, count: count, seed: seed)
    try check(request(plan, sample: 0), v)
    return plan
}

/// The engine request for sample `i` of a design: the sample sentence in the described voice (`metaData.style`), at
/// seed + i.
public func request(_ plan: DesignPlan, sample i: Int) -> TTSRequest {
    var meta: MetaData = ["seed": .int(Int(plan.seed) + i), "style": .string(plan.description)]
    if plan.variant.isMing3 {
        let names = ["zh": "Chinese", "en": "English", "de": "German", "es": "Spanish", "fr": "French", "ja": "Japanese", "ko": "Korean"]
        meta["language"] = .string(names[plan.language]!)
    }
    return TTSRequest(text: plan.text, voice: VoiceSelector(.auto), metaData: meta)
}

func designOperation(_ v: Variant) -> EngineOperation {
    EngineOperation("audio.design_voice") { job, session in
        let plan = try designPlan(v, description: try job.text("description"), text: try job.text("text"),
                                  language: job.param("language")?.stringValue, count: job.param("count")?.intValue, seed: seed(job))
        var warnings: [Warning] = []
        if job.param("prompt_enhance")?.stringValue == "on" {
            warnings.append(Warning(code: "prompt_enhance_ignored", message: "Ming reads the description as written.", param: "prompt_enhance"))
        }
        var outputs: [Output] = []
        for i in 0..<plan.count {
            let wav = try await draw(request(plan, sample: i)) { try await session.run($0) }
            let url = session.outputDir.appending(path: "samples-\(i).wav")
            try wav16(try pcm16(wav)).write(to: url)
            outputs.append(.file("samples", url, mediaType: "audio/wav"))
        }
        let effective: [String: JSONValue] = ["seed": .int(Int64(plan.seed)), "text": .string(plan.text),
                                              "language": .string(plan.language), "count": .int(Int64(plan.count))]
        return RunResult(outputs: outputs, effective: effective, warnings: warnings)
    }
}

// MARK: - generate (the 16.8B)

/// What a sound job asks.
public struct SoundPlan: Sendable {
    public var prompt: String
    public var seconds: Double?
    public var count: Int
    public var seed: UInt64
}

public func soundPlan(prompt: String?, negativePrompt: String?, seconds: Double?, count: Int?, seed: UInt64) throws -> SoundPlan {
    guard let prompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
        throw refusal("audio.generate needs a prompt.", param: "prompt", mesCode: "invalid_request")
    }
    guard prompt.count <= maxSoundPromptChars else {
        throw refusal("A prompt is at most \(maxSoundPromptChars) characters.", param: "prompt", mesCode: "out_of_limits")
    }
    if let negativePrompt, !negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        throw refusal("Ming-omni-tts 16.8B-A3B has no negative prompt.", param: "negative_prompt")
    }
    if let seconds, !(minSoundSeconds...maxSoundSeconds).contains(seconds) {
        throw refusal("Ming-omni-tts 16.8B-A3B makes sounds of \(Int(minSoundSeconds)) to \(Int(maxSoundSeconds)) s.", param: "duration_s",
                      mesCode: "out_of_limits")
    }
    let count = count ?? 1
    guard (1...maxSounds).contains(count) else {
        throw refusal("Ming-omni-tts 16.8B-A3B makes 1–\(maxSounds) sounds at a time.", param: "count", mesCode: "out_of_limits")
    }
    return SoundPlan(prompt: prompt, seconds: seconds, count: count, seed: seed)
}

/// The engine request for sound `i`: at seed + i; with a length, the package generates past it and cuts to the sample.
public func request(_ plan: SoundPlan, sound i: Int) -> SoundEffectRequest {
    SoundEffectRequest(prompt: plan.prompt, durationSeconds: plan.seconds, seed: plan.seed + UInt64(i))
}

let generateOperation = EngineOperation("audio.generate") { job, session in
    let plan = try soundPlan(prompt: try job.text("prompt"), negativePrompt: job.param("negative_prompt")?.stringValue,
                             seconds: job.param("duration_s")?.doubleValue, count: job.param("count")?.intValue, seed: seed(job))
    var outputs: [Output] = []
    var lengths: [Double] = []
    for i in 0..<plan.count {
        let pcm = try pcm16(try await draw(request(plan, sound: i)) { try await session.run($0) })
        lengths.append(Double(pcm.count / 2) / Double(sampleRate))
        let url = session.outputDir.appending(path: "sounds-\(i).wav")
        try wav16(pcm).write(to: url)
        outputs.append(.file("sounds", url, mediaType: "audio/wav"))
    }
    var effective: [String: JSONValue] = ["seed": .int(Int64(plan.seed)), "count": .int(Int64(plan.count))]
    // Without a length the model ends each sound itself, at about 10.5 s: the first sound's is reported.
    effective["duration_s"] = .double(plan.seconds ?? (lengths[0] * 1000).rounded() / 1000)
    return RunResult(outputs: outputs, effective: effective)
}

// MARK: - The plugin

func license(_ v: Variant) -> JSONValue {
    switch v {
    case .ming3, .ming3Voices: ["spdx": "MIT", "commercial_use": true, "terms_url": "https://huggingface.co/mlx-community/Ming-3.0-tts-0.5B-bf16"]
    case .omni: ["spdx": "Apache-2.0", "commercial_use": true, "terms_url": "https://huggingface.co/inclusionAI/Ming-omni-tts-0.5B"]
    case .omniLarge: ["spdx": "Apache-2.0", "commercial_use": true, "terms_url": "https://huggingface.co/inclusionAI/Ming-omni-tts-16.8B-A3B"]
    }
}

func model(_ v: Variant) -> ModelDefinition {
    switch v {
    case .ming3:
        .engine(Ming3Package.self, id: v.id, title: v.title, lanes: lanes(v), operations: [speakOperation(v), designOperation(v)])
    case .ming3Voices:
        .engine(Ming3Package.self, id: v.id, title: v.title, lanes: lanes(v), operations: [speakOperation(v)])
    case .omni:
        .engine(MingOmniPackage.self, id: v.id, title: v.title, lanes: lanes(v), operations: [speakOperation(v), designOperation(v)])
    case .omniLarge:
        .engine(MingOmniLargePackage.self, id: v.id, title: v.title, lanes: lanes(v),
                operations: [speakOperation(v), designOperation(v), generateOperation])
    }
}

/// The offer's extensions (Base §6.2), declared so Gaea admits and forwards them: pitch and volume, and Ming-omni's bed.
func params(_ v: Variant) -> JSONValue {
    let level: JSONValue = ["type": "string", "enum": ["low", "medium", "high"]]
    var properties: [String: JSONValue] = [
        pitchParam: level.merging(["description": "The voice's pitch, low to high. Needs voice_ref (its speaker); not with a built-in voice.",
                                   "x-mes-ui": ["label": "Pitch", "advanced": true]]),
        volumeParam: level.merging(["description": "How loud the voice is, low to high. Needs voice_ref (its speaker); not with a built-in voice.",
                                    "x-mes-ui": ["label": "Volume", "advanced": true]]),
    ]
    if v.ambience {
        properties[ambienceParam] = [
            "type": "object", "additionalProperties": false, "required": ["description"],
            "properties": [
                "description": ["type": "string", "minLength": 1, "maxLength": .int(Int64(maxDescriptionChars))],
                "snr_db": ["type": "number", "minimum": 0, "maximum": 40, "default": 10],
            ],
            "description": "A sound bed laid under the speech in the same pass: a short description (\"Birds chirping\", \"Rain on a window\") and how far below the voice it sits, in dB (10 by default). Simple beds work best; it restarts with each sentence of long text. Needs voice_ref.",
            "x-mes-ui": ["label": "Sound bed", "advanced": true],
        ]
    }
    return ["type": "object", "additionalProperties": false, "properties": .object(properties)]
}

extension JSONValue {
    func merging(_ other: [String: JSONValue]) -> JSONValue {
        guard case .object(var fields) = self else { return self }
        for (k, value) in other { fields[k] = value }
        return .object(fields)
    }
}

func offerModel(_ v: Variant, notes: String, supports: [String: JSONValue], limits: [String: JSONValue]) -> JSONValue {
    ["id": .string(v.id), "title": .string(v.title), "license": license(v), "named_only": true,
     "memory_class": .string(v == .omniLarge ? "large" : "small"), "speed_class": "standard", "quality_tiers": ["standard"],
     "notes": .string(notes),
     "supports": .object(supports.merging(["sample_rate": .int(Int64(sampleRate)), "channels": 1]) { a, _ in a }),
     "limits": .object(limits)]
}

func offers(_ v: Variant) -> [PluginManifest.Offer] {
    let langs: JSONValue = .array(v.languages.map { .string($0) })
    let speakNotes: String
    switch v {
    case .ming3:
        speakNotes = "Ming-3.0 (Ant Group): 44.1 kHz speech in Chinese, English, German, Spanish, French, Japanese and Korean (name the language for German, Spanish and French). Two ways to a voice: its own (one sentence), or a reference clip, cloned with its transcript (up to 12 s) or used for its speaker alone; the 228 built-in voices are ming-3.0-tts-0.5b-voices. Emotion, speed and x-ming.pitch / x-ming.volume need the clip without its transcript; emotion.description directs the delivery in words, or alone describes a voice for one sentence. Speed has three steps. [pause 1s] adds silence. Numbers are read as written: spell them out. Clone a voice only with its owner's consent. It shares Ming-3.0's weights with ming-3.0-tts-0.5b-voices but loads separately: both resident cost a second 3.4 GB."
    case .ming3Voices:
        speakNotes = "Ming-3.0 (Ant Group) in its 228 built-in voices: name one in voice (each lists its language; many carry an emotion in the voice, such as ling-xinyuan-happy). 44.1 kHz speech in Chinese, English, German, Spanish, French, Japanese and Korean (name the language for German, Spanish and French), any length. A built-in voice is itself the delivery, so this offer takes no emotion, speed or reference clip: those are ming-3.0-tts-0.5b's. [pause 1s] adds silence. Numbers are read as written: spell them out. It shares Ming-3.0's weights with ming-3.0-tts-0.5b but loads separately: both resident cost a second 3.4 GB."
    case .omni:
        speakNotes = "Ming-omni (Ant Group): 44.1 kHz speech in Chinese and English, the better cloner of the two 0.5B models. Its own voice (one sentence), or a reference clip, cloned with its transcript (up to 12 s) or used for its speaker alone. With the clip alone: an emotion label (angry works best), three speeds, x-ming.pitch, x-ming.volume, and x-ming.ambience, a sound bed under the speech in the same pass. [pause 1s] adds silence. Numbers are read as written: spell them out. Clone a voice only with its owner's consent."
    case .omniLarge:
        speakNotes = "Ming-omni 16.8B-A3B (Ant Group), 4-bit, about 10.6 GB: Ming-omni's speech on a mixture-of-experts backbone, in Chinese and English. Its own voice (one sentence), or a reference clip, cloned with its transcript (up to 12 s) or used for its speaker alone, with an emotion label, three speeds, x-ming.pitch, x-ming.volume and x-ming.ambience (a sound bed). [pause 1s] adds silence. Numbers are read as written: spell them out. Clone a voice only with its owner's consent."
    }
    var speakSupports: [String: JSONValue] = v.builtInVoices
        ? ["default_voice": false, "voice_ref": false, "voice_ref_text": "unused", "languages": langs, "speed": false, "cues": ["pause"]]
        : ["default_voice": true, "voice_ref": true, "voice_ref_text": "optional", "languages": langs,
           "emotions": .array(emotions.map { .string($0) }), "speed": true, "cues": ["pause"]]
    if v.emotionDescription { speakSupports["emotion_description"] = true }
    var voices: [JSONValue]?
    if v.builtInVoices {
        speakSupports["voices"] = .int(Int64(builtInVoices.count))
        voices = builtInVoices.map { voice -> JSONValue in
            var fields: [String: JSONValue] = ["id": .string(voice.id), "title": .string(voice.title), "languages": [.string(voice.language)]]
            if !voice.tags.isEmpty { fields["tags"] = .array(voice.tags.map { .string($0) }) }
            return .object(fields)
        }
    }
    var speakLimits: [String: JSONValue] = ["max_text_chars": .int(Int64(maxTextChars))]
    if !v.builtInVoices { speakLimits["max_voice_ref_s"] = .double(maxVoiceRefSeconds) }
    // A built-in voice takes no control, so the voices offer declares no extensions (Gaea forwards none to it).
    var result = [
        PluginManifest.Offer(operation: "audio.speak", profile: "audio", model: offerModel(
            v, notes: speakNotes, supports: speakSupports, limits: speakLimits),
            params: v.builtInVoices ? nil : params(v), voices: voices),
    ]
    if !v.builtInVoices {
        result.append(PluginManifest.Offer(operation: "audio.design_voice", profile: "audio", model: offerModel(
            v, notes: "A voice described in words (Chinese descriptions work best), heard reading one sentence at 44.1 kHz. Keep the sample you like as an asset and clone it with voice_ref and its text.",
            supports: ["languages": langs],
            limits: ["max_text_chars": .int(Int64(maxDescriptionChars)), "max_count": .int(Int64(maxSamples))])))
    }
    if v == .omniLarge {
        result.append(PluginManifest.Offer(operation: "audio.generate", profile: "audio", model: offerModel(
            v, notes: "Sound effects from a short English description of one event or ambience (\"A dog barking\", \"Ocean waves crashing on the beach\"), 2 to 10 s at 44.1 kHz. Lands about two prompts in three: thunder, birds, dogs, waves, applause and doors reliably, fire and footsteps rarely. Without duration_s the model ends the sound itself, at about 10.5 s. No negative prompt.",
            supports: ["languages": ["en"]],
            limits: ["min_duration_s": .double(minSoundSeconds), "max_duration_s": .double(maxSoundSeconds),
                     "max_count": .int(Int64(maxSounds))])))
    }
    return result
}

public let mingTTSPlugin = GaeaPluginDefinition(
    id: "com.xocialize.gaea.ming-tts", version: "0.1.1", minGaea: "1.13.0", team: "CFZS6RXUCP",
    repo: "https://github.com/xocialize-code/gaea-plugin-ming-tts", title: "Ming TTS",
    summary: "Ant Group's Ming TTS: Ming-3.0 (seven languages; its 228 built-in voices as a model of their own), Ming-omni (Chinese and English, speech over a sound bed) and Ming-omni 16.8B-A3B (also sound effects), for speech in a voice of their own, a built-in or a cloned one (MES audio.speak), designed voices (audio.design_voice) and sounds (audio.generate). Every model is named-only.",
    license: "MIT", executable: "gaea-ming-tts-worker",
    models: Variant.allCases.map(model), offers: Variant.allCases.flatMap(offers))
