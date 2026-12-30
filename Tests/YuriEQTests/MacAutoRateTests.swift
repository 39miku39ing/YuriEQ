import Foundation
import os
import XCTest
@testable import YuriEQ

final class MacAutoRateTests: XCTestCase {

    func testSignalDetectionIncludesZeroCrossingToneAndLastRightSample() {
        let frames = 512
        var samples = [Float](repeating: 0, count: frames * 2)
        XCTAssertFalse(EQBridgeEngine.containsAudio(samples, frames: frames))
        samples[frames * 2 - 1] = -0.5
        XCTAssertTrue(EQBridgeEngine.containsAudio(samples, frames: frames))
        samples[frames * 2 - 1] = 0
        for frame in 0..<frames {
            samples[frame * 2] = Float(0.5 * sin(2 * Double.pi * 6000 * Double(frame) / 48000))
        }
        XCTAssertTrue(EQBridgeEngine.containsAudio(samples, frames: frames))
    }

    func testSmallRingCanPrimeAtCapacity() {
        let ring = LockFreeAudioRingBuffer(capacityPowerOfTwo: 8)
        let input = (0..<512).map { Float($0) / 512 }
        var output = [Float](repeating: 0, count: 512)
        XCTAssertEqual(ring.write(interleaved: input, frames: 256), 256)
        XCTAssertEqual(ring.read(interleavedOut: &output, frames: 256), 256)
        XCTAssertEqual(output, input)
    }

    func testReevaluateAfterManualRateChangeWithoutNewTrack() {
        let arbiter = RateArbiter.shared
        let track = AudioStreamRequest(sourceName: "TestTrack", sampleRate: 96000, priority: .hiResLossless)
        defer {
            arbiter.revokeRequest(sourceNames: [track.sourceName], supportedRatesProvider: { (96000, [96000]) }) { _, _ in }
        }
        arbiter.submitRequest(track, supportedRatesProvider: { (96000, [44100, 96000]) }) { _, _ in
            XCTFail("Already at the requested rate")
        }
        arbiter.cancelPending()
        let applied = expectation(description: "Existing track wins after auto is restored")
        arbiter.submitRequest(nil, supportedRatesProvider: { (44100, [44100, 96000]) }) { rate, winner in
            XCTAssertEqual(winner, track)
            XCTAssertEqual(rate, 96000)
            applied.fulfill()
        }
        wait(for: [applied], timeout: 2)
    }

    // MARK: - LockFreeAudioRingBuffer (C11 Atomics)

    func testRingBufferIsLockFree() {
        let rb = LockFreeAudioRingBuffer(capacityPowerOfTwo: 12)
        XCTAssertTrue(rb.isLockFree, "64-bit C11 atomics must be lock-free on macOS")
    }

    func testRingBufferPrimingReadWriteAndWrapAround() {
        let rb = LockFreeAudioRingBuffer(capacityPowerOfTwo: 11) // 2048 frames = 4096 samples
        let halfPrimeFrames = 512
        var inBuf = [Float](repeating: 0, count: halfPrimeFrames * 2)
        for i in 0..<inBuf.count { inBuf[i] = Float(i) * 0.001 }

        // First 512 frames: below 1024-frame pre-roll, read should return 0 and zero-fill output
        XCTAssertEqual(rb.write(interleaved: inBuf, frames: halfPrimeFrames), halfPrimeFrames)
        var outBuf = [Float](repeating: 99.0, count: halfPrimeFrames * 2)
        XCTAssertEqual(rb.read(interleavedOut: &outBuf, frames: halfPrimeFrames), 0)
        XCTAssertTrue(outBuf.allSatisfy { $0 == 0.0 })

        // Second 512 frames: reaches 1024-frame pre-roll threshold -> primed!
        XCTAssertEqual(rb.write(interleaved: inBuf, frames: halfPrimeFrames), halfPrimeFrames)
        XCTAssertEqual(rb.availableFramesToRead, 1024)

        let readFrames = rb.read(interleavedOut: &outBuf, frames: halfPrimeFrames)
        XCTAssertEqual(readFrames, halfPrimeFrames)
        for i in 0..<outBuf.count {
            XCTAssertEqual(outBuf[i], inBuf[i], accuracy: 1e-6)
        }

        // Force multiple wrap-arounds past capacityFrames (2048)
        for round in 0..<8 {
            let chunkFrames = 512
            var src = [Float](repeating: 0, count: chunkFrames * 2)
            for f in 0..<chunkFrames {
                let val = Float(round * 1000 + f)
                src[f * 2] = val
                src[f * 2 + 1] = -val
            }
            XCTAssertEqual(rb.write(interleaved: src, frames: chunkFrames), chunkFrames)

            var dst = [Float](repeating: 0, count: chunkFrames * 2)
            XCTAssertEqual(rb.read(interleavedOut: &dst, frames: chunkFrames), chunkFrames)
            // Note: 512 frames from initial priming are ahead in FIFO on round 0
            if round > 0 {
                let prevBase = Float((round - 1) * 1000)
                XCTAssertEqual(dst[0], prevBase, accuracy: 1e-4)
                XCTAssertEqual(dst[1], -prevBase, accuracy: 1e-4)
            }
        }
    }

    func testRingBufferResetDropsQueuedDataAndReprimes() {
        let rb = LockFreeAudioRingBuffer(capacityPowerOfTwo: 12)
        let frames = 1024
        let src = [Float](repeating: 0.5, count: frames * 2)
        XCTAssertEqual(rb.write(interleaved: src, frames: frames), frames)
        XCTAssertEqual(rb.availableFramesToRead, frames)

        rb.reset()

        var dst = [Float](repeating: 1.0, count: 256 * 2)
        // Consumer observes new resetGeneration -> snaps read index to write index and un-primes
        XCTAssertEqual(rb.read(interleavedOut: &dst, frames: 256), 0)
        XCTAssertTrue(dst.allSatisfy { $0 == 0.0 })
        XCTAssertEqual(rb.availableFramesToRead, 0)
    }

    func testRingBufferConcurrentSPSCStress() {
        let rb = LockFreeAudioRingBuffer(capacityPowerOfTwo: 14) // 16384 frames
        let totalChunks = 400
        let chunkFrames = 128

        let producerDone = expectation(description: "producer")
        let consumerDone = expectation(description: "consumer")

        let producerQ = DispatchQueue(label: "test.rb.producer", qos: .userInteractive)
        let consumerQ = DispatchQueue(label: "test.rb.consumer", qos: .userInteractive)

        let stats = OSAllocatedUnfairLock<(produced: Int, consumed: Int, corrupted: Bool)>(
            initialState: (0, 0, false)
        )

        producerQ.async {
            var buf = [Float](repeating: 0, count: chunkFrames * 2)
            var localProduced = 0
            for c in 0..<totalChunks {
                let tag = Float(c + 1)
                for f in 0..<chunkFrames {
                    buf[f * 2] = tag
                    buf[f * 2 + 1] = -tag
                }
                var written = 0
                while written < chunkFrames {
                    let n = buf.withUnsafeBufferPointer { ptr in
                        rb.write(interleaved: ptr.baseAddress!.advanced(by: written * 2), frames: chunkFrames - written)
                    }
                    written += n
                    if n == 0 { usleep(100) }
                }
                localProduced += chunkFrames
            }
            let finalProduced = localProduced
            stats.withLock { $0.produced = finalProduced }
            producerDone.fulfill()
        }

        consumerQ.async {
            var out = [Float](repeating: 0, count: chunkFrames * 2)
            var localConsumed = 0
            var localCorrupted = false
            let deadline = Date().addingTimeInterval(5.0)
            while Date() < deadline && localConsumed < totalChunks * chunkFrames - 2048 {
                let n = rb.read(interleavedOut: &out, frames: chunkFrames)
                if n > 0 {
                    for f in 0..<n {
                        let l = out[f * 2]
                        let r = out[f * 2 + 1]
                        if abs(l + r) > 1e-5 {
                            localCorrupted = true
                        }
                    }
                    localConsumed += n
                } else {
                    usleep(100)
                }
            }
            let finalConsumed = localConsumed
            let finalCorrupted = localCorrupted
            stats.withLock {
                $0.consumed = finalConsumed
                $0.corrupted = finalCorrupted
            }
            consumerDone.fulfill()
        }

        wait(for: [producerDone, consumerDone], timeout: 6.0)
        let result = stats.withLock { $0 }
        XCTAssertEqual(result.produced, totalChunks * chunkFrames)
        XCTAssertGreaterThan(result.consumed, 0)
        XCTAssertFalse(result.corrupted, "L/R stereo pair invariant violated under concurrent SPSC access")
    }

    // MARK: - LogStreamMonitor Backfill Guard

    func testLogBackfillIgnoredWhenStreamNotDesired() {
        let monitor = LogStreamMonitor.shared
        let prevCallback = monitor.onFormatDetected
        defer { monitor.onFormatDetected = prevCallback }

        let detectedCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        monitor.onFormatDetected = { _ in
            detectedCount.withLock { $0 += 1 }
        }

        let ndjson = #"{"eventMessage":"fpfs_ReportAudioPlaybackThroughFigLog <0x1234|AB/CD.10> [Rendition Lossless] [SampleRate 96000] [BitDepth 24]"}"#
        let data = Data(ndjson.utf8)

        // When isStreamDesired == false (paused/exited), backfill MUST NOT emit ghost playback
        monitor.runBackfillForTesting(isRunning: true, isStreamDesired: false, data: data)
        XCTAssertEqual(detectedCount.withLock { $0 }, 0)

        // When expectedGeneration mismatches (stale backfill from previous session), MUST NOT emit
        monitor.runBackfillForTesting(isRunning: true, isStreamDesired: true, expectedGenerationOffset: 1, data: data)
        XCTAssertEqual(detectedCount.withLock { $0 }, 0)

        // When active & matching generation, backfill emits authoritative format
        monitor.runBackfillForTesting(isRunning: true, isStreamDesired: true, expectedGenerationOffset: 0, data: data)
        XCTAssertEqual(detectedCount.withLock { $0 }, 1)
    }

    // MARK: - NeteaseSniffer Case-Insensitive .UC! Decoding

    func testNeteaseSnifferDecodesUppercaseUCFlacHeader() throws {
        // Minimal FLAC header: "fLaC" + STREAMINFO metadata block header (4 bytes) + 18+ bytes STREAMINFO
        // Sample rate 96000 Hz (0x17700), 2 channels (ch-1 = 1), 24-bit (bps-1 = 23 = 0x17)
        var raw = [UInt8](repeating: 0, count: 42)
        raw[0] = 0x66; raw[1] = 0x4C; raw[2] = 0x61; raw[3] = 0x43 // "fLaC"
        raw[4] = 0x80; raw[5] = 0x00; raw[6] = 0x00; raw[7] = 0x22 // last block, STREAMINFO len 34
        // Bytes 18..21 encode: sr(20 bits) | ch-1(3 bits) | bps-1(5 bits) | totalSamples_hi(4 bits)
        // 96000 = 0b0001_0111_0111_0000_0000
        raw[18] = 0x17
        raw[19] = 0x70
        raw[20] = 0x00 | (1 << 1) | ((23 >> 4) & 0x01) // sr_lo(4)=0, ch-1(3)=1, bps_hi(1)=1 -> 0x03
        raw[21] = UInt8((23 & 0x0F) << 4)             // bps_lo(4)=7 -> 0x70

        let xorEncoded = raw.map { $0 ^ 0xA3 }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_track_\(UUID().uuidString).UC!")
        try Data(xorEncoded).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let parsed = NeteaseSniffer.shared.decodeAudioFileHeader(atPath: tempURL.path)
        XCTAssertNotNil(parsed, "Uppercase .UC! cache file must be XOR-decrypted and parsed")
        XCTAssertEqual(parsed?.formatName, "FLAC")
        XCTAssertEqual(parsed?.sampleRate, 96000.0)
        XCTAssertEqual(parsed?.bitDepth, 24)
        XCTAssertEqual(parsed?.channels, 2)
    }

    func testNeteaseSnifferDecodesMP3WithID3v2PaddingAndMPEG2SampleRate() throws {
        // ID3v2 header (10 bytes, tagSize=16) + 16 bytes tag body + 32 bytes trailing zero padding
        // + MPEG-2 Layer III frame header @ 24000 Hz (srIndex=1), Mono (channelMode=3)
        // Byte 0: 0xFF
        // Byte 1: 111 (sync) | 10 (MPEG-2) | 01 (Layer III) | 1 (no CRC) = 0xF3
        // Byte 2: 1001 (bitrate) | 01 (24000 Hz) | 00 = 0x94
        // Byte 3: 11 (mono) | 000000 = 0xC0
        var raw = [UInt8]()
        raw.append(contentsOf: [0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10]) // ID3v2.3, size 16
        raw.append(contentsOf: [UInt8](repeating: 0x41, count: 16)) // tag body
        raw.append(contentsOf: [UInt8](repeating: 0x00, count: 32)) // encoder zero padding
        raw.append(contentsOf: [0xFF, 0xF3, 0x94, 0xC0])           // MPEG-2 L3 24kHz mono
        raw.append(contentsOf: [UInt8](repeating: 0x00, count: 40)) // trailing frame bytes

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_mpeg2_\(UUID().uuidString).mp3")
        try Data(raw).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let parsed = NeteaseSniffer.shared.decodeAudioFileHeader(atPath: tempURL.path)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.formatName, "MP3")
        XCTAssertEqual(parsed?.sampleRate, 24000.0)
        XCTAssertEqual(parsed?.channels, 1)
    }

    // MARK: - RateArbiter Arbitration After Music Revocation

    func testRateArbiterAllows48kHzSystemAudioAfterMusicRevoked() {
        let arbiter = RateArbiter.shared
        arbiter.cancelPending()
        let currentRateBox = OSAllocatedUnfairLock<Float64>(initialState: 44100.0)
        let supportedProvider: @Sendable () -> (currentRate: Float64, supported: [Float64]) = {
            (currentRateBox.withLock { $0 }, [44100.0, 48000.0, 88200.0, 96000.0, 192000.0])
        }

        let musicExp = expectation(description: "music applied")
        let musicReq = AudioStreamRequest(
            sourceName: "LiveLogStream",
            sampleRate: 96000.0,
            bitDepth: 24,
            priority: .hiResLossless
        )
        arbiter.submitRequest(musicReq, supportedRatesProvider: supportedProvider) { rate, winner in
            currentRateBox.withLock { $0 = rate }
            XCTAssertEqual(rate, 96000.0)
            XCTAssertEqual(winner.sourceName, "LiveLogStream")
            musicExp.fulfill()
        }
        wait(for: [musicExp], timeout: 2.0)

        // Simulate Apple Music pause revoking LiveLogStream
        arbiter.revokeRequest(sourceNames: ["Music", "LiveLogStream", "SystemAudio"], supportedRatesProvider: supportedProvider) { _, _ in }
        XCTAssertFalse(arbiter.hasActiveRequest(for: "LiveLogStream"))

        // Browser/SystemAudio 48kHz request should now win
        let sysExp = expectation(description: "system 48k applied")
        let sysReq = AudioStreamRequest(
            sourceName: "SystemAudio",
            sampleRate: 48000.0,
            priority: .browserVideo
        )
        arbiter.submitRequest(sysReq, supportedRatesProvider: supportedProvider) { rate, winner in
            currentRateBox.withLock { $0 = rate }
            XCTAssertEqual(rate, 48000.0)
            XCTAssertEqual(winner.sourceName, "SystemAudio")
            sysExp.fulfill()
        }
        wait(for: [sysExp], timeout: 2.0)

        // Clean up arbiter state
        arbiter.revokeRequest(sourceNames: ["Music", "LiveLogStream", "SystemAudio"], supportedRatesProvider: supportedProvider) { _, _ in }
    }

    // MARK: - EQBridgeEngine Atomic Multi-Field Mutations

    func testEQBridgeEngineAtomicModeAndPresetMutations() {
        let engine = EQBridgeEngine.shared
        let savedMode = engine.currentMode
        let savedBands = engine.bands
        let savedPreset = engine.currentPresetName
        let savedEnabled = engine.isEnabled
        defer {
            engine.setMode(savedMode)
            engine.bands = savedBands
            engine.currentPresetName = savedPreset
            engine.isEnabled = savedEnabled
        }

        engine.setMode(.tenBand)
        XCTAssertEqual(engine.currentMode, .tenBand)
        XCTAssertEqual(engine.bands.count, 10)

        engine.setMode(.thirtyOneBand)
        XCTAssertEqual(engine.currentMode, .thirtyOneBand)
        XCTAssertEqual(engine.bands.count, 31)

        engine.resetCurrentToFlat()
        XCTAssertTrue(engine.bands.allSatisfy { abs($0.gainDB) <= 1e-6 })
        XCTAssertEqual(engine.currentPresetName, "Flat (原音直通)")
    }

    // MARK: - EQDSPProcessor Coupled Graphic EQ Accuracy & Transparent Lookahead Limiter

    func testEQDSP31BandCoupledResponseHasNoOvershootOrHighFreqCollapse() {
        let dsp = EQDSPProcessor(initialSampleRate: 48000.0, initialMode: .thirtyOneBand)

        // 1. All 31 bands set to +3.0 dB must stay flat around +3.0 dB from 20 Hz to 20 kHz (even at 44.1 kHz!)
        for sr in [44100.0, 48000.0, 96000.0] {
            let allPlus3 = EQBandConfig.standard31Bands.map {
                EQBandConfig(frequency: $0, gainDB: 3.0, q: EQMode.thirtyOneBand.defaultQ, filterType: .peaking)
            }
            let resp = dsp.evaluateCascadeResponseDB(bands: allPlus3, sampleRate: sr, frequencies: EQBandConfig.standard31Bands)
            for (idx, db) in resp.enumerated() {
                XCTAssertEqual(
                    db, 3.0, accuracy: 0.20,
                    "Band \(idx) (\(EQBandConfig.standard31Bands[idx]) Hz @ \(Int(sr)) Hz) deviated: \(db) dB"
                )
            }
        }

        // 2. Built-in Vocal Presence must track +4.5 dB peak accurately without +6.7 dB overshoot
        let vocalGains = EQPreset.builtIn31Presets.first(where: { $0.name.contains("人声甜润") })!.gains
        let vocalBands = zip(EQBandConfig.standard31Bands, vocalGains).map {
            EQBandConfig(frequency: $0, gainDB: $1, q: EQMode.thirtyOneBand.defaultQ, filterType: .peaking)
        }
        let vocalResp = dsp.evaluateCascadeResponseDB(bands: vocalBands, sampleRate: 48000.0, frequencies: EQBandConfig.standard31Bands)
        for (idx, (target, actual)) in zip(vocalGains, vocalResp).enumerated() {
            XCTAssertEqual(
                actual, target, accuracy: 0.25,
                "Vocal band \(idx) (\(EQBandConfig.standard31Bands[idx]) Hz) target \(target) vs actual \(actual)"
            )
        }
        XCTAssertLessThan(vocalResp.max() ?? 0.0, 4.75, "Cascaded peak must not overshoot to +6.7 dB")
    }

    func testEQDSP10BandCoupledResponseAccuracy() {
        let dsp = EQDSPProcessor(initialSampleRate: 48000.0, initialMode: .tenBand)
        let allPlus3 = EQBandConfig.standard10Bands.map {
            EQBandConfig(frequency: $0, gainDB: 3.0, q: EQMode.tenBand.defaultQ, filterType: .peaking)
        }
        let resp = dsp.evaluateCascadeResponseDB(bands: allPlus3, sampleRate: 48000.0, frequencies: EQBandConfig.standard10Bands)
        for (idx, db) in resp.enumerated() {
            XCTAssertEqual(db, 3.0, accuracy: 0.20, "10-band index \(idx) deviated: \(db) dB")
        }
    }

    func testEQDSPLookaheadLimiterPreventsClippingAndPreservesStereoLink() {
        let dsp = EQDSPProcessor(initialSampleRate: 48000.0, initialMode: .thirtyOneBand)
        // Boost 1 kHz by +6 dB with autoPreamp OFF and drive a 0.9 amplitude stereo sine (L=0.9, R=0.45 -> L wants ~1.8)
        let bands = EQBandConfig.standard31Bands.map { freq in
            EQBandConfig(frequency: freq, gainDB: abs(freq - 1000.0) < 1.0 ? 6.0 : 0.0, q: EQMode.thirtyOneBand.defaultQ, filterType: .peaking)
        }
        dsp.updateCoefficients(bands: bands, sampleRate: 48000.0, autoPreamp: false, resetState: true)

        let frames = 2048
        var buf = [Float](repeating: 0.0, count: frames * 2)
        for f in 0..<frames {
            let s = Float(sin(2.0 * Double.pi * 1000.0 * Double(f) / 48000.0))
            buf[f * 2] = 0.9 * s
            buf[f * 2 + 1] = 0.45 * s
        }
        buf.withUnsafeMutableBufferPointer { ptr in
            dsp.process(interleavedInOut: ptr.baseAddress!, frames: frames, isBypassed: false)
        }

        // Steady-state after initial lookahead + biquad settling must stay cleanly bounded <= 0.999
        // and preserve the 2:1 L:R stereo amplitude ratio (stereo-linked limiting!)
        var maxSample: Float = 0.0
        var sumL2 = 0.0
        var sumR2 = 0.0
        for f in 512..<frames {
            let l = buf[f * 2]
            let r = buf[f * 2 + 1]
            XCTAssertTrue(l.isFinite && r.isFinite)
            maxSample = max(maxSample, abs(l), abs(r))
            sumL2 += Double(l * l)
            sumR2 += Double(r * r)
        }
        XCTAssertLessThanOrEqual(maxSample, 0.999)
        XCTAssertGreaterThan(maxSample, 0.90)
        let ratio = sqrt(sumL2 / max(1e-12, sumR2))
        XCTAssertEqual(ratio, 2.0, accuracy: 0.02, "Stereo-linked limiter must preserve exact L/R balance")
    }
}
