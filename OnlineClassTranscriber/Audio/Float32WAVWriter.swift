import Foundation

/// Streams interleaved Float32 PCM into a WAV file (IEEE float, format code 3).
/// Writes a placeholder header up front and rewrites it on close. While capture
/// is live the header is stale, but the raw sample bytes are valid — `extract`
/// reads a time window by byte offset without needing a finalized header.
final class Float32WAVWriter {
    private let url: URL
    private let handle: FileHandle
    private let sampleRate: UInt32
    private let channels: UInt16
    private var dataBytes: UInt32 = 0

    init(url: URL, sampleRate: Double, channels: Int) throws {
        self.url = url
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

    /// Copies the audio in `[startSeconds, endSeconds)` into a standalone valid
    /// WAV file at `destination`. Reads by byte offset using a separate file
    /// handle, so it never touches the write handle and never blocks the
    /// capture thread beyond a short bounded read.
    ///
    /// If `endSeconds` runs past what has been written so far, the resulting
    /// file simply contains however many samples were available.
    func extract(startSeconds: Double, endSeconds: Double, to destination: URL) throws {
        let bytesPerFrame = Int(channels) * MemoryLayout<Float>.size
        let rate = Double(sampleRate)
        let startByte = 44 + Int(startSeconds * rate) * bytesPerFrame
        let endByte = 44 + Int(endSeconds * rate) * bytesPerFrame
        let length = max(0, endByte - startByte)

        var data = Data()
        if length > 0 {
            let readHandle = try FileHandle(forReadingFrom: url)
            defer { try? readHandle.close() }
            try readHandle.seek(toOffset: UInt64(startByte))
            data = try readHandle.read(upToCount: length) ?? Data()
        }

        FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: nil)
        let outHandle = try FileHandle(forWritingTo: destination)
        defer { try? outHandle.close() }
        outHandle.write(header(for: UInt32(data.count)))
        outHandle.write(data)
    }

    func close() {
        handle.seek(toFileOffset: 0)
        handle.write(header(for: dataBytes))
        handle.closeFile()
    }

    private func header(for dataBytes: UInt32) -> Data {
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
        return header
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
