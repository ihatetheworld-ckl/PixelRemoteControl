import Foundation
import PixelMirrorCore
import PixelMirrorMac

enum CLI {
    static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else { help(); return }
        switch command {
        case "--help", "-h", "help": help()
        case "doctor":
            let adb = try ADBTools.discover()
            print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
            print("ADB \(adb.executable.path)\n\(adb.versionText)")
            let server = try adb.checkServer()
            print("ADB_SERVER \(server.map(String.init) ?? "not running (not started)")")
            if let url = try? ServerArtifact.locate() { print("SCRCPY_SERVER \(ServerArtifact.version) SHA256_OK \(url.path)") }
            else { print("SCRCPY_SERVER missing or invalid") }
            print("Device enumeration and phone operations were not performed.")
        case "verify-server":
            let url = args.count == 2 ? URL(fileURLWithPath: args[1]) : try ServerArtifact.locate()
            print("SHA256_OK \(try ServerArtifact.verify(url))")
        case "decode-stream":
            guard args.count == 2 else { throw MirrorError.message("用法：decode-stream <video-file>") }
            let stats = DecodeStatistics()
            let decoder = H264Decoder { stats.record($0) }
            let bytes = try StreamFile.read(URL(fileURLWithPath: args[1])) { event in
                switch event {
                case .codec(let codec): guard codec == .h264 else { throw MirrorError.message("只支持 H.264 解码") }
                case .session: decoder.reset()
                case .mergedMedia(let packet): try decoder.decode(packet)
                default: break
                }
            }
            try decoder.finish()
            let result = stats.result
            guard result.frames > 0 else { throw MirrorError.message("未解码出任何真实视频帧") }
            print("DECODE_OK frames=\(result.frames) size=\(result.width)x\(result.height) bytes=\(bytes)")
        case "inspect-stream": try inspect(Array(args.dropFirst()))
        default: throw MirrorError.message("未知命令：\(command)")
        }
    }

    static func inspect(_ args: [String]) throws {
        var kind: ScrcpyStreamKind = .video
        var path: String?
        var i = 0
        while i < args.count {
            if args[i] == "--kind" {
                guard i + 1 < args.count, let value = ScrcpyStreamKind(rawValue: args[i + 1]) else { throw MirrorError.message("--kind 需要 video 或 audio") }
                kind = value; i += 2
            } else {
                guard path == nil, !args[i].hasPrefix("-") else { throw MirrorError.message("仅接受一个文件路径") }
                path = args[i]; i += 1
            }
        }
        guard let path else { throw MirrorError.message("用法：inspect-stream [--kind video|audio] <file>") }
        var sessions = 0, configs = 0, frames = 0, keys = 0
        let bytes = try StreamFile.read(URL(fileURLWithPath: path), kind: kind) { event in
            switch event {
            case .streamDisabled: print("STREAM_DISABLED")
            case .codec(let codec): print("CODEC \(codec)")
            case .session(let session):
                sessions += 1; print("SESSION #\(sessions) \(session.width)x\(session.height) clientResized=\(session.clientResized)")
            case .media(let packet):
                if packet.isConfig { configs += 1; print("CONFIG #\(configs) bytes=\(packet.payload.count)") }
                else {
                    frames += 1; if packet.isKeyFrame { keys += 1 }
                    print("MEDIA #\(frames) key=\(packet.isKeyFrame) pts_us=\(packet.ptsMicroseconds ?? 0) raw_bytes=\(packet.payload.count)")
                }
            case .mergedMedia(let packet): print("MERGED_MEDIA key=\(packet.isKeyFrame) total_bytes=\(packet.payload.count)")
            }
        }
        print("SUMMARY kind=\(kind.rawValue) bytes=\(bytes) sessions=\(sessions) configs=\(configs) media_frames=\(frames) key_frames=\(keys)")
    }

    static func help() {
        print("""
        pixelmirror-cli — native mirror development tools
          doctor                         Read-only host/ADB audit; does not start adb or read devices
          verify-server [path]           Verify the pinned server SHA-256
          inspect-stream [--kind video|audio] <file>
          decode-stream <video-file>     Decode H.264 into real pixel buffers with VideoToolbox
        """)
    }
}

do { try CLI.run() }
catch { FileHandle.standardError.write(Data("ERROR: \(error.localizedDescription)\n".utf8)); exit(3) }
