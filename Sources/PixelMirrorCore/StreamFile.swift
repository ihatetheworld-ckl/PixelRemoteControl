import Foundation

public enum StreamFile {
    /// Only a chunk and the current incomplete packet remain buffered; events are consumed immediately.
    @discardableResult
    public static func read(_ url: URL, kind: ScrcpyStreamKind = .video, chunkSize: Int = 65_536,
                            consume: (ScrcpyStreamEvent) throws -> Void) throws -> UInt64 {
        guard chunkSize > 0 && chunkSize <= 1_048_576 else { throw MirrorError.message("无效的流读取块大小") }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var parser = ScrcpyStreamParser(streamKind: kind)
        var total: UInt64 = 0
        while let data = try file.read(upToCount: chunkSize), !data.isEmpty {
            total += UInt64(data.count)
            for event in try parser.push(data) { try consume(event) }
        }
        try parser.finish()
        return total
    }
}
