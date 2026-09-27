import AVFoundation

extension AVAudioPCMBuffer {
    /// Returns interleaved Float32 samples (frame-major: frame0.ch0, frame0.ch1, frame1.ch0, ...).
    func interleavedFloatArray() -> [Float]? {
        guard let channelData = floatChannelData else { return nil }
        let frames = Int(frameLength)
        let channels = Int(format.channelCount)
        guard frames > 0, channels > 0 else { return nil }
        var out = [Float](repeating: 0, count: frames * channels)
        for ch in 0..<channels {
            let src = channelData[ch]
            for i in 0..<frames {
                out[i * channels + ch] = src[i]
            }
        }
        return out
    }
}
