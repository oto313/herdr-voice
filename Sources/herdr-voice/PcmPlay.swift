import AVFoundation

/// `herdr-voice pcm-play`: plays raw 16-bit little-endian mono 24 kHz PCM from stdin, gaplessly, as it arrives, and
/// exits once stdin closes and everything has played. claude-read-aloud feeds it one sentence after another, so a
/// reading is one continuous stream instead of a new player (and its start-up pause) per sentence.
func runPcmPlay() -> Never {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    do { try engine.start() } catch {
        FileHandle.standardError.write(Data("pcm-play: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    player.play()

    let pending = DispatchGroup()
    let input = FileHandle.standardInput
    var carry = Data() // an odd byte left between reads
    while true {
        let data = input.readData(ofLength: 9_600) // 0.2 s
        if data.isEmpty { break }
        carry.append(data)
        let frames = carry.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            continue
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        let out = buffer.floatChannelData![0]
        carry.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<frames { out[i] = Float(Int16(littleEndian: samples[i])) / 32_768 }
        }
        carry = carry.count % 2 == 1 ? carry.suffix(1) : Data()
        pending.enter()
        player.scheduleBuffer(buffer) { pending.leave() }
    }
    pending.wait()
    Thread.sleep(forTimeInterval: 0.15) // let the last buffer leave the output device
    exit(0)
}
