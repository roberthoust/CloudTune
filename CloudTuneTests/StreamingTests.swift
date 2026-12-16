//
//  StreamingTests.swift
//  CloudTuneTests
//
//  Streams songs (MP3, FLAC, WAV: the formats CloudTune streams) through AudioEngine from a local test server that answers HTTP Range
//  requests like Dropbox's links do. Runs only when that server is up on port 8765
//  (it isn't in CI); otherwise each test returns right away.
//

import Foundation
import Testing
@testable import CloudTune

@MainActor
@Suite(.serialized)
struct StreamingTests {
    private static let base = "http://127.0.0.1:8765/"

    private func serverIsUp() async -> Bool {
        var req = URLRequest(url: URL(string: Self.base + "moovend.m4a")!, timeoutInterval: 1)
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        return ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode == 206
    }

    /// Waits until `condition` is true or `timeout` passes. Returns whether it became true.
    private func wait(_ timeout: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return condition()
    }

    @Test(arguments: ["test.mp3", "test.flac", "test.wav"])
    func streamsPlaysSeeksAndFollowsSpeed(file: String) async {
        guard await serverIsUp() else { return }
        let engine = AudioEngine.shared
        var finished = false
        var failed: Error?
        engine.onStreamError = { failed = $0 }
        engine.setPlaybackRateImmediate(1.0)

        let started = Date()
        engine.playStream(url: URL(string: Self.base + file)!) { finished = true }

        // Starts playing.
        let playing = await wait(10) { (engine.currentPlaybackSeconds() ?? 0) > 0.5 }
        #expect(playing, "\(file): never started")
        #expect(failed == nil, "\(file): \(String(describing: failed))")
        let startDelay = Date().timeIntervalSince(started) - 0.5
        print("📊 \(file): started after \(String(format: "%.2f", startDelay))s, duration \(String(format: "%.1f", engine.streamDuration))s")
        #expect(engine.streamDuration > 30, "\(file): duration unknown")
        #expect(startDelay < 2, "\(file): took \(startDelay)s to start")

        // 2× speed: the song position moves about twice as fast as the clock.
        engine.setPlaybackRateImmediate(2.0)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let p0 = engine.currentPlaybackSeconds() ?? 0
        let t0 = Date()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let ratio = ((engine.currentPlaybackSeconds() ?? 0) - p0) / Date().timeIntervalSince(t0)
        print("📊 \(file): position speed at 2× = \(String(format: "%.2f", ratio))×")
        #expect(ratio > 1.7 && ratio < 2.3, "\(file): speed not applied (\(ratio)×)")

        // Seek near the end (into a part not downloaded yet), then it should finish.
        let target = max(0, engine.streamDuration - 4)
        engine.seek(to: target)
        let seeked = await wait(8) { (engine.currentPlaybackSeconds() ?? 0) >= target - 0.5 }
        #expect(seeked, "\(file): seek to \(target) didn't land (at \(engine.currentPlaybackSeconds() ?? -1))")
        let done = await wait(10) { finished }
        #expect(done, "\(file): end of song wasn't reported")

        engine.stop()
        engine.setPlaybackRateImmediate(1.0)
        engine.onStreamError = nil
    }

    @Test func missingFileReportsAnError() async {
        guard await serverIsUp() else { return }
        let engine = AudioEngine.shared
        var failed = false
        engine.onStreamError = { _ in failed = true }
        engine.playStream(url: URL(string: Self.base + "missing.mp3")!)
        let reported = await wait(10) { failed }
        #expect(reported, "a 404 should fall back to downloading")
        engine.stop()
        engine.onStreamError = nil
    }
}
