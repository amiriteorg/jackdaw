import AVFoundation
// The seal and timestamp sounds, synthesised here so the app carries no third-party audio.
// Usage: swift scripts/brand/render-seal-sounds.swift App/Resources/Sounds
//
// Each is a few soft sine partials with a short raised-cosine attack and an exponential
// decay: glass tapped lightly, not a chime. 16-bit 44.1 kHz mono linear PCM in CAF, the
// format system sounds play without decoding. Peaks stay near -14 dBFS so the tone sits
// under the system's own sounds.

struct Partial { let frequency: Double; let amplitude: Double; let decay: Double }
struct Note { let start: Double; let partials: [Partial] }

func render(_ notes: [Note], seconds: Double, to url: URL) throws {
    let rate = 44_100.0
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
    buffer.frameLength = frames
    let samples = buffer.floatChannelData![0]
    let attack = 0.004
    for i in 0..<Int(frames) {
        let t = Double(i) / rate
        var value = 0.0
        for note in notes where t >= note.start {
            let local = t - note.start
            let rise = local < attack ? 0.5 - 0.5 * cos(.pi * local / attack) : 1
            for p in note.partials {
                value += p.amplitude * rise * exp(-local / p.decay) * sin(2 * .pi * p.frequency * local)
            }
        }
        // A 20 ms fade at the very end, so the file never stops on a click.
        let tail = min(1, (seconds - t) / 0.02)
        samples[i] = Float(value * tail)
    }
    try file.write(from: buffer)
}

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

// Sealed: a light tap, then a lower note that settles (a falling fifth, G6 to C6).
try render([
    Note(start: 0, partials: [Partial(frequency: 1568.0, amplitude: 0.12, decay: 0.07),
                              Partial(frequency: 3136.0, amplitude: 0.025, decay: 0.035)]),
    Note(start: 0.075, partials: [Partial(frequency: 1046.5, amplitude: 0.13, decay: 0.16),
                                  Partial(frequency: 2093.0, amplitude: 0.03, decay: 0.08),
                                  Partial(frequency: 3139.5, amplitude: 0.01, decay: 0.05)])
], seconds: 0.6, to: folder.appendingPathComponent("seal.caf"))

// Timestamped: one short, quieter, higher tap (C7).
try render([
    Note(start: 0, partials: [Partial(frequency: 2093.0, amplitude: 0.1, decay: 0.06),
                              Partial(frequency: 4186.0, amplitude: 0.015, decay: 0.03)])
], seconds: 0.3, to: folder.appendingPathComponent("timestamp.caf"))
