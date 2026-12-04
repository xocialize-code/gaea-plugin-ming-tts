import Foundation
import GaeaProtocol
import MLXMingTTS
import Testing
@testable import MingTTSPlugin

// Offline: the voice table, and what the worker decides about each request before any weights are read.

let ref = try! Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appending(path: "scripts/fixtures/ref-en.wav"))
let refText = "The morning train was late again, so I walked along the river and watched the boats come in."

func code(_ body: () throws -> Any) -> String? {
    do { _ = try body(); return nil } catch let e as GPPError { return e.detail?["mes_code"]?.stringValue ?? e.code.rawValue } catch { return "\(error)" }
}

@Test func voiceTableCoversThePackage() {
    #expect(Set(builtInVoices.map(\.name)) == Set(Ming3Package.voiceIDs))
    #expect(builtInVoices.count == 228)
    #expect(Set(builtInVoices.map(\.id)).count == builtInVoices.count)
    for v in builtInVoices {
        #expect(v.id.wholeMatch(of: /[A-Za-z0-9_.:-]+/) != nil, "\(v.id)")
        for tag in v.tags { #expect(tag.wholeMatch(of: /[a-z][a-z0-9_-]*/) != nil) }
    }
}

@Test func speedSnapsToThreeSteps() {
    #expect(speedStep(1).step == nil && speedStep(1).exact)
    #expect(speedStep(0.7).step == "slow" && !speedStep(0.7).exact)
    #expect(speedStep(1.5).step == "fast")
    #expect(speedStep(1.05).step == nil && !speedStep(1.05).exact)
}

func plan(_ v: Variant = .ming3, text: String = "Hello there.", voice: String? = nil, ref r: Data? = nil, transcript: String? = nil,
          language: String? = nil, emotion: JSONValue? = nil, speed: Double? = nil, pitch: String? = nil,
          ambience: JSONValue? = nil) throws -> SpeakPlan {
    try speakPlan(v, text: text, voice: voice, reference: r, transcript: transcript, language: language, emotion: emotion,
                  speed: speed, pitch: pitch, volume: nil, ambience: ambience, seed: 1)
}

@Test func voiceModes() throws {
    #expect(try plan().mode == .default)
    #expect(try plan(.ming3Voices, voice: "US_Emma").mode == .preset)
    #expect(try plan(.ming3Voices, voice: "US_Emma").preset == "US_Emma")
    #expect(try plan(.ming3Voices, voice: "ling-xiaorou").preset == "灵小柔")
    #expect(try plan(ref: ref, transcript: refText).mode == .clone)
    #expect(try plan(ref: ref).mode == .speaker)
    #expect(try plan(emotion: ["description": "a calm, low male voice"]).mode == .described)
    #expect(try plan(.omni, ref: ref, ambience: ["description": "Birds chirping"]).controls["ambience"] == .string("Birds chirping"))
}

@Test func controlsSetTheTranscriptAside() throws {
    let p = try plan(ref: ref, transcript: refText, emotion: ["label": "happy"])
    #expect(p.mode == .speaker && p.transcript == nil)
    #expect(p.warnings.map(\.code) == ["voice_ref_text_ignored"])
}

@Test func refusalsBeforeAnythingRuns() {
    #expect(code { try plan(emotion: ["label": "happy"]) } == "unsupported_parameter")          // a control on the own voice
    #expect(code { try plan(speed: 0.7) } == "unsupported_parameter")
    #expect(code { try plan(.ming3Voices, voice: "US_Emma", emotion: ["label": "happy"]) } == "unsupported_parameter")
    #expect(code { try plan(.ming3Voices, voice: "nobody") } == "invalid_request")
    #expect(code { try plan(voice: "US_Emma") } == "unsupported_parameter")                       // the voices are their own model
    #expect(code { try plan(.ming3Voices) } == "invalid_request")                                 // which needs one named
    #expect(code { try plan(.ming3Voices, ref: ref) } == "unsupported_parameter")
    #expect(code { try plan(.omni, voice: "US_Emma") } == "unsupported_parameter")
    #expect(code { try plan(ambience: ["description": "Rain"]) } == "unsupported_parameter")    // Ming-3.0 has no bed
    #expect(code { try plan(.omni, emotion: ["description": "sad"]) } == "unsupported_parameter")
    #expect(code { try plan(.omni, language: "fr") } == "unsupported_parameter")
    let long = String(repeating: "This sentence is long enough to need more than one take. ", count: 3)
    #expect(code { try plan(text: long) } == "out_of_limits")
    #expect(code { try plan(.ming3Voices, text: long, voice: "US_Emma") } == nil)
    #expect(code { try plan(text: long, ref: ref) } == nil)
    #expect(code { try plan(ref: ref, emotion: ["description": "happy"], speed: 0.7) } == "unsupported_parameter")
    #expect(code { try plan(text: "Say <audio> now.") } == "invalid_request")                   // the package's own check
}

@Test func designAndSound() throws {
    let d = try designPlan(.ming3, description: "一个温柔的年轻女声", text: nil, language: "fr", count: 2, seed: 7)
    #expect(d.text == sampleSentences["fr"])
    #expect(request(d, sample: 1).metaData["seed"] == .int(8))
    #expect(code { try designPlan(.omni, description: "x", text: nil, language: "ja", count: 1, seed: 1) } == "unsupported_parameter")
    #expect(code { try soundPlan(prompt: "A dog barking", negativePrompt: "cats", seconds: nil, count: 1, seed: 1) } == "unsupported_parameter")
    #expect(code { try soundPlan(prompt: "A dog barking", negativePrompt: nil, seconds: 12, count: 1, seed: 1) } == "out_of_limits")
    #expect(request(try soundPlan(prompt: "A dog barking", negativePrompt: nil, seconds: 4, count: 2, seed: 5), sound: 1).seed == 6)
}

@Test func theSplit() {
    let m = mingTTSPlugin
    let ids = m.offers.map { "\($0.operation) \($0.model["id"]?.stringValue ?? "")" }
    #expect(ids.contains("audio.speak ming-3.0-tts-0.5b-voices") && !ids.contains("audio.design_voice ming-3.0-tts-0.5b-voices"))
    let main = m.offers.first { $0.operation == "audio.speak" && $0.model["id"]?.stringValue == "ming-3.0-tts-0.5b" }!
    let voices = m.offers.first { $0.operation == "audio.speak" && $0.model["id"]?.stringValue == "ming-3.0-tts-0.5b-voices" }!
    #expect(main.voices == nil && main.model["supports"]?["voices"] == nil && main.model["supports"]?["emotions"] != nil)
    #expect(voices.voices?.count == 228 && voices.model["supports"]?["emotions"] == nil && voices.params == nil)
    #expect(voices.model["supports"]?["voice_ref"] == false && voices.model["supports"]?["default_voice"] == false)
}

@Test func aCloneThatCantFinishFallsBackToTheSpeaker() throws {
    let p = try plan(.omni, ref: ref, transcript: refText)
    let f = p.speakerFallback()
    #expect(p.mode == .clone && f.mode == .speaker && f.transcript == nil)
    #expect(f.warnings.map(\.code) == ["voice_ref_text_ignored"] && f.effective["x-ming.clone_fallback"] == true)
    #expect(ranOutOfSteps(MingPackageError.synthesisFailed("the model did not finish fragment 1 within its step budget (x)")))
    #expect(!ranOutOfSteps(MingPackageError.synthesisFailed("something else")))
}
