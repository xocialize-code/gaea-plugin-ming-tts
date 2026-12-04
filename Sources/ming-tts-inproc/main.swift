import Foundation
import GaeaProtocol
import MLXMingTTS
import MLXServeCore
import MLXToolKit
import MingTTSPlugin

// The in-process reference for the plugin: one Ming model loaded by MLXServeEngine in this process, with the lane
// configuration, the requests and the seeding the worker uses (MingTTSPlugin). The WAV is written to --out (speak), or
// to --out-dir as samples-<i>.wav (design) or sounds-<i>.wav (sound), and one JSON line of timings is printed. Not part
// of the plugin bundle.
//
//   ming-tts-inproc speak --model <id> [--text <text> | --text-file <path>] [--voice <id>] [--ref <wav> [--ref-text <text>]]
//                         [--language en] [--emotion <label>] [--emotion-description <text>] [--speed 0.7]
//                         [--pitch low|medium|high] [--volume low|medium|high] [--ambience <text> [--ambience-snr 10]]
//                         [--seed 42] [--models-root <dir>] [--out <wav>]
//   ming-tts-inproc design --model <id> --description <text> [--text <sample>] [--language en] [--count 1] [--seed 42]
//                          [--models-root <dir>] [--out-dir <dir>]
//   ming-tts-inproc sound [--prompt <text>] [--duration 4] [--count 1] [--seed 42] [--models-root <dir>] [--out-dir <dir>]

var args = Array(CommandLine.arguments.dropFirst())
let mode = args.isEmpty ? "speak" : args.removeFirst()
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    defer { args.removeSubrange(i...(i + 1)) }
    return args[i + 1]
}
func seconds(since start: ContinuousClock.Instant) -> Double {
    let d = ContinuousClock.now - start
    return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

let seed = UInt64(option("--seed") ?? "") ?? 42
let modelsRoot = URL(fileURLWithPath: option("--models-root") ?? "/Volumes/DEV_VOL1/Models", isDirectory: true)
guard let variant = Variant(rawValue: option("--model") ?? (mode == "sound" ? Variant.omniLarge.id : Variant.omni.id)) else {
    print("unknown --model; one of \(Variant.allCases.map(\.id).joined(separator: ", "))"); exit(2)
}

// The budget Gaea sends a worker on a large Mac.
let engine = MLXServeEngine(workerBudget: WorkerBudget(ceilingBytes: 64_000_000_000, wiresWeights: true))
await engine.useModelStore(ModelStore(root: modelsRoot))
let id = PackageID(variant.id)
let lane = lanes(variant)[0]
switch variant {
case .ming3: _ = try await engine.register(Ming3Package.registration, configuration: lane.configuration, id: id)
case .omni: _ = try await engine.register(MingOmniPackage.registration, configuration: lane.configuration, id: id)
case .omniLarge: _ = try await engine.register(MingOmniLargePackage.registration, configuration: lane.configuration, id: id)
}
var clock = ContinuousClock.now
_ = try await engine.prepare(.tts, package: id)
var result: [String: Any] = ["model": variant.id, "seed": seed, "prepare_s": seconds(since: clock)]
let run: (any WireRequest) async throws -> any CapabilityResponse = { request in
    if let tts = request as? TTSRequest { return try await engine.run(tts, package: id) }
    if let sound = request as? SoundEffectRequest { return try await engine.run(sound, package: id) }
    fatalError("unexpected request")
}

clock = ContinuousClock.now
switch mode {
case "design":
    let plan = try designPlan(variant, description: option("--description"), text: option("--text"), language: option("--language"),
                              count: Int(option("--count") ?? ""), seed: seed)
    let dir = URL(fileURLWithPath: option("--out-dir") ?? ".", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for i in 0..<plan.count {
        let wav = try await draw(request(plan, sample: i), run: run)
        try wav16(try pcm16(wav)).write(to: dir.appending(path: "samples-\(i).wav"))
    }
    result["text"] = plan.text
    result["count"] = plan.count
case "sound":
    let plan = try soundPlan(prompt: option("--prompt") ?? "A dog barking", negativePrompt: nil,
                             seconds: option("--duration").flatMap(Double.init), count: Int(option("--count") ?? ""), seed: seed)
    let dir = URL(fileURLWithPath: option("--out-dir") ?? ".", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var lengths: [Double] = []
    for i in 0..<plan.count {
        let pcm = try pcm16(try await draw(request(plan, sound: i), run: run))
        lengths.append(Double(pcm.count / 2) / Double(sampleRate))
        try wav16(pcm).write(to: dir.appending(path: "sounds-\(i).wav"))
    }
    result["audio_s"] = lengths
default:
    let text = try option("--text-file").map { try String(contentsOfFile: $0, encoding: .utf8) }
        ?? option("--text") ?? "Gaea speaks. This sentence came from a signed plugin."
    var fields: [String: JSONValue] = [:]
    if let label = option("--emotion") { fields["label"] = .string(label) }
    if let description = option("--emotion-description") { fields["description"] = .string(description) }
    var ambience: JSONValue?
    if let bed = option("--ambience") {
        var bedFields: [String: JSONValue] = ["description": .string(bed)]
        if let snr = option("--ambience-snr").flatMap(Double.init) { bedFields["snr_db"] = .double(snr) }
        ambience = .object(bedFields)
    }
    let plan = try speakPlan(variant, text: text, voice: option("--voice"),
                             reference: try option("--ref").map { try Data(contentsOf: URL(fileURLWithPath: $0)) },
                             transcript: option("--ref-text"), language: option("--language"),
                             emotion: fields.isEmpty ? nil : .object(fields), speed: option("--speed").flatMap(Double.init),
                             pitch: option("--pitch"), volume: option("--volume"), ambience: ambience, seed: seed)
    let pcm = try await speak(plan.pieces) { words in try await draw(request(plan, words: words), run: run) }
    if let out = option("--out") { try wav16(pcm).write(to: URL(fileURLWithPath: out)) }
    result["voice"] = plan.mode.rawValue
    result["audio_s"] = Double(pcm.count / 2) / Double(sampleRate)
    result["warnings"] = plan.warnings.map(\.code)
}
result["run_s"] = seconds(since: clock)
var usage = rusage()
getrusage(RUSAGE_SELF, &usage)
result["max_rss_gb"] = Double(usage.ru_maxrss) / 1e9
print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
