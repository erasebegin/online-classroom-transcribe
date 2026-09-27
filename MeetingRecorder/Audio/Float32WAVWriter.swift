import Foundation

/// Streams interleaved Float32 PCM into a WAV file (IEEE float, format code 3).
/// Writes a placeholder header up front and rewrites it on close.
final class Float32WAVWriter {
    private let handle: FileHandle
    private let sampleRate: UInt32
    private let channels: UInt16
    private var dataBytes: UInt32 = 0

    init(url: URL, sampleRate: Double, channels: Int) throws {
        self.sampleRate = UInt32(sampleRate)
        self.channels = UInt16(channels)
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: nil)
        self.handle = try FileHandle(forWritingTo: url)
        handle.write(Data(repeating: 0, count: 44))
    }

    func append(samples: [Float]) {
        guard !samples.isEmpty else { return }
        let data = Data(bytes: samples, count: samples.count * MemoryLayout<Float>.size)
        handle.write(data)
        dataBytes += UInt32(data.count)
    }

    func close() {
        var header = Data()
        header.append(ascii: "RIFF")
        header.appendLE(UInt32(36 + dataBytes))
        header.append(ascii: "WAVE")
        header.append(ascii: "fmt ")
        header.appendLE(UInt32(16))
        header.appendLE(UInt16(3))                       // WAVE_FORMAT_IEEE_FLOAT
        header.appendLE(channels)
        header.appendLE(sampleRate)
        header.appendLE(sampleRate * UInt32(channels) * 4)  // byte rate
        header.appendLE(channels * 4)                        // block align
        header.appendLE(UInt16(32))                          // bits per sample
        header.append(ascii: "data")
        header.appendLE(dataBytes)
        handle.seek(toFileOffset: 0)
        handle.write(header)
        handle.closeFile()
    }
}

private extension Data {
    mutating func append(ascii: String) {
        append(contentsOf: ascii.utf8)
    }

    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
