//
//  GooglevideoRedirectSeekTests.swift
//  YatteeTests
//
//  Runs the bundled FFmpeg's HTTP reader, with the options the app sets for
//  googlevideo.com, against a local server that redirects and answers 400 the
//  way googlevideo does. It covers each operation the options touch: load,
//  reading past the first range request, seeks forward, back and near the end,
//  and a second load (what a quality switch does).
//

import Foundation
import Network
import Testing
import Libavformat
@testable import Yattee

// MARK: - Local server

/// A small HTTP/1.1 server that behaves like googlevideo for this case.
/// The original host (127.0.0.1) answers 302 to the target host (localhost).
/// The target host serves byte ranges with keep-alive. A request for the
/// original host that arrives on a connection opened for the target host
/// gets 400, which is what googlevideo answered on 2026-12-17.
private final class RedirectingRangeServer: @unchecked Sendable {
    static let fileSize = 48 * 1024 * 1024

    /// The served file, built once from random bytes, so a read from the
    /// wrong offset does not match. Every check compares against this copy.
    static let file: Data = {
        var data = Data(count: fileSize)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, fileSize) }
        return data
    }()

    private let listener: NWListener
    private let queue = DispatchQueue(label: "RedirectingRangeServer")
    private let lock = NSLock()
    private var _badRequests = 0
    private(set) var port: UInt16 = 0

    var badRequests: Int { lock.withLock { _badRequests } }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.claim() {
                        self?.port = self?.listener.port?.rawValue ?? 0
                        continuation.resume()
                    }
                case .failed(let error):
                    if once.claim() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.serve(connection, firstHost: nil, pending: Data())
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    private func serve(_ connection: NWConnection, firstHost: String?, pending: Data) {
        if connection.state == .setup {
            connection.start(queue: queue)
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = pending
            if let data { buffer.append(data) }
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self.serve(connection, firstHost: firstHost, pending: buffer)
                }
                return
            }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            let rest = Data(buffer[end.upperBound...])
            let (response, keepAlive, host) = self.respond(to: head, firstHost: firstHost)
            connection.send(content: response, completion: .contentProcessed { _ in
                if keepAlive {
                    self.serve(connection, firstHost: firstHost ?? host, pending: rest)
                } else {
                    connection.cancel()
                }
            })
        }
    }

    private func respond(to head: String, firstHost: String?) -> (Data, Bool, String) {
        let lines = head.components(separatedBy: "\r\n")
        let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let host = headers["host"] ?? ""
        let original = "127.0.0.1:\(port)"
        let target = "localhost:\(port)"

        if host == original {
            if firstHost == target {
                // The original link's request on the target host's connection.
                lock.withLock { _badRequests += 1 }
                return (Self.reply("400 Bad Request", ["Content-Length: 0", "Connection: close"]), false, host)
            }
            let location = "http://\(target)/target\(path)"
            return (Self.reply("302 Found", ["Location: \(location)", "Content-Length: 0", "Connection: close"]), false, host)
        }

        guard host == target, path.hasPrefix("/target") else {
            return (Self.reply("404 Not Found", ["Content-Length: 0", "Connection: close"]), false, host)
        }

        var first = 0
        var last = Self.fileSize - 1
        if let range = headers["range"], range.hasPrefix("bytes=") {
            let parts = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            first = Int(parts.first ?? "") ?? 0
            if parts.count > 1, let requestedLast = Int(parts[1]) {
                last = min(requestedLast, Self.fileSize - 1)
            }
        }
        guard first < Self.fileSize, first <= last else {
            return (Self.reply("416 Range Not Satisfiable", ["Content-Range: bytes */\(Self.fileSize)", "Content-Length: 0", "Connection: close"]), false, host)
        }
        let body = Self.file.subdata(in: first..<(last + 1))
        var response = Self.reply("206 Partial Content", [
            "Content-Type: video/mp4",
            "Accept-Ranges: bytes",
            "Content-Range: bytes \(first)-\(last)/\(Self.fileSize)",
            "Content-Length: \(body.count)",
            "Connection: keep-alive",
        ])
        response.append(body)
        return (response, true, host)
    }

    private static func reply(_ status: String, _ headers: [String]) -> Data {
        Data((["HTTP/1.1 \(status)"] + headers + ["", ""]).joined(separator: "\r\n").utf8)
    }
}

/// Resumes a continuation once, from any thread.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
}

// MARK: - FFmpeg reader

/// One FFmpeg `AVIOContext` on a URL, with checked reads.
private final class FFmpegReader {
    private var context: UnsafeMutablePointer<AVIOContext>?

    init(url: String, options: String) throws {
        avformat_network_init()
        var dictionary: OpaquePointer?
        defer { av_dict_free(&dictionary) }
        guard av_dict_parse_string(&dictionary, options, "=", ",", 0) >= 0 else {
            throw ReaderError.options(options)
        }
        let result = avio_open2(&context, url, AVIO_FLAG_READ, nil, &dictionary)
        guard result >= 0, context != nil else { throw ReaderError.open(result) }
    }

    deinit {
        avio_closep(&context)
    }

    /// Seeks to `offset`; returns FFmpeg's result (the offset, or a negative error).
    func seek(to offset: Int) -> Int64 {
        avio_seek(context, Int64(offset), SEEK_SET)
    }

    /// Reads up to `count` bytes and returns how many of them match the
    /// served file at `offset` (counted in whole 64 KiB blocks), and how many
    /// were read.
    func readAndCheck(from offset: Int, count: Int) -> (matching: Int, read: Int) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        var done = 0
        var matching = 0
        let file = RedirectingRangeServer.file
        while done < count {
            let want = Int32(min(buffer.count, count - done))
            let got = Int(buffer.withUnsafeMutableBufferPointer { avio_read(context, $0.baseAddress, want) })
            if got <= 0 { break }
            let start = offset + done
            if start + got <= file.count {
                let same = file.withUnsafeBytes { fileBytes in
                    buffer.withUnsafeBytes { memcmp($0.baseAddress, fileBytes.baseAddress! + start, got) == 0 }
                }
                if same { matching += got }
            }
            done += got
        }
        return (matching, done)
    }

    enum ReaderError: Error {
        case options(String)
        case open(Int32)
    }
}

// MARK: - Tests

@Suite("googlevideo redirect and seek", .serialized)
struct GooglevideoRedirectSeekTests {
    private let mib = 1024 * 1024

    /// The options a googlevideo load gets: mpv's own reconnect settings
    /// (mpv v0.41.0, stream/stream_lavf.c:404-405), then the app's
    /// stream-lavf-o value. rw_timeout only stops a hung test.
    private var options: String {
        let appOptions = MPVClient.streamLavfOptions(
            video: URL(string: "https://rr1---sn-abc.googlevideo.com/videoplayback?itag=137")!,
            audio: nil
        )
        return "reconnect=1,reconnect_delay_max=7,\(appOptions),rw_timeout=5000000"
    }

    // A seek made near the end of a 10 MiB range takes FFmpeg's soft-seek path,
    // which sends the original link's request down the redirect target's
    // connection. googlevideo answers 400, and without the retry the seek
    // failed: the video froze while the audio played on (macOS, 2026-12-17).
    @Test("Load, read past a range, and seek forward, back and near the end through a redirect")
    func operationsThroughRedirect() async throws {
        let server = try RedirectingRangeServer()
        try await server.start()
        defer { server.stop() }
        let size = RedirectingRangeServer.fileSize
        let url = "http://127.0.0.1:\(server.port)/videoplayback"

        // Load, and read past the first 10 MiB range request.
        let reader = try FFmpegReader(url: url, options: options)
        let firstRead = 10 * mib + 64 * 1024
        #expect(reader.readAndCheck(from: 0, count: firstRead) == (firstRead, firstRead))

        // Read on to just before the end of the second range, so little of it is left.
        let nearRangeEnd = 20 * mib - 64 * 1024
        let toRangeEnd = nearRangeEnd - firstRead
        #expect(reader.readAndCheck(from: firstRead, count: toRangeEnd) == (toRangeEnd, toRangeEnd))

        // Seek far forward: the soft-seek case. avio reads through a seek that is
        // within its buffer plus SO_RCVBUF (aviobuf.c, avio_seek), which would
        // skip the HTTP seek. macOS caps a socket buffer at kern.ipc.maxsockbuf
        // (8 MiB), so a 20 MiB jump always reaches the HTTP seek.
        let forward = 40 * mib
        #expect(reader.seek(to: forward) == Int64(forward))
        #expect(reader.readAndCheck(from: forward, count: 256 * 1024) == (256 * 1024, 256 * 1024))
        #expect(server.badRequests >= 1, "The server never answered 400, so the soft-seek path was not reached and this test proves nothing. Check that the forward seek is longer than the avio buffer plus SO_RCVBUF.")

        // Seek back.
        let back = 1 * mib
        #expect(reader.seek(to: back) == Int64(back))
        #expect(reader.readAndCheck(from: back, count: 256 * 1024) == (256 * 1024, 256 * 1024))

        // Seek near the end, and read to the end of the file.
        let nearEnd = size - 100_000
        #expect(reader.seek(to: nearEnd) == Int64(nearEnd))
        #expect(reader.readAndCheck(from: nearEnd, count: 200_000) == (100_000, 100_000))

        // A second load of the same link, as a quality switch makes.
        let second = try FFmpegReader(url: url, options: options)
        #expect(second.readAndCheck(from: 0, count: 512 * 1024) == (512 * 1024, 512 * 1024))
    }
}
