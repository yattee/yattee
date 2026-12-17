//
//  MPVStreamRequestSizeTests.swift
//  YatteeTests
//
//  Tests for the bounded HTTP range requests that mpv uses for googlevideo.com,
//  which serves open-ended requests at about real-time speed.
//

import Foundation
import Testing
@testable import Yattee

@Suite("MPV stream request size")
struct MPVStreamRequestSizeTests {
    private let chunked = "request_size=10485760,reconnect_on_http_error=400"

    private func url(_ string: String) -> URL {
        URL(string: string)!
    }

    @Test("A googlevideo.com video gets 10 MiB range requests")
    func googlevideoVideo() {
        let options = MPVClient.streamLavfOptions(
            video: url("https://rr1---sn-abc.googlevideo.com/videoplayback?itag=137"),
            audio: url("https://rr1---sn-abc.googlevideo.com/videoplayback?itag=140")
        )
        #expect(options == chunked)
    }

    @Test("Separate audio from googlevideo.com is enough on its own")
    func googlevideoAudioOnly() {
        let options = MPVClient.streamLavfOptions(
            video: url("https://example.com/video.mp4"),
            audio: url("https://rr2---sn-xyz.googlevideo.com/videoplayback?itag=140")
        )
        #expect(options == chunked)
    }

    @Test("Other hosts, files and look-alike names get no options",
          arguments: [
              "https://example.com/video.mp4",
              "https://invidious.example/latest_version?id=x&itag=22",
              "https://googlevideo.com.example.net/videoplayback",
              "https://notgooglevideo.com/videoplayback",
              "file:///var/mobile/Downloads/video.mp4",
              "smb://nas.local/share/video.mkv",
          ])
    func otherHosts(address: String) {
        #expect(MPVClient.streamLavfOptions(video: url(address), audio: nil).isEmpty)
    }

    // A seek inside a bounded range takes FFmpeg's soft-seek path, which sends
    // the original link's request down the redirected host's connection, and
    // googlevideo answers 400 (seen 2026-12-17 on macOS; video froze, audio
    // played on). The retry on 400 opens a new connection. Never set the
    // bounded ranges without it.
    @Test("Bounded ranges always come with the retry on HTTP 400")
    func boundedRangesRetryOn400() {
        let options = MPVClient.streamLavfOptions(
            video: url("https://rr1---sn-abc.googlevideo.com/videoplayback?itag=137"),
            audio: nil
        )
        let pairs = options.split(separator: ",").map(String.init)
        #expect(pairs.contains("request_size=10485760"))
        #expect(pairs.contains("reconnect_on_http_error=400"))
    }

    @Test("Host matching ignores case")
    func caseInsensitive() {
        #expect(MPVClient.isThrottlingHost(url("https://RR1---SN-ABC.GoogleVideo.com/videoplayback")))
    }
}
