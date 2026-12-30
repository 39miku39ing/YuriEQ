import Foundation
import CLockFreeAtomics

/// SPSC Lock-free Audio Ring Buffer for Interleaved Stereo (Float32)
/// Pre-allocated, zero-malloc, zero-lock for CoreAudio Real-Time IO Threads (SPSC).
/// Uses C11 `<stdatomic.h>` acquire/release atomics (64-byte cache-line aligned) for
/// data-race-free cross-thread synchronization on macOS 13+ (arm64 & x86_64).
public final class LockFreeAudioRingBuffer: @unchecked Sendable {
    public let capacityFrames: Int
    private let capacitySamples: Int
    private let maskSamples: Int
    private let buffer: UnsafeMutablePointer<Float>
    
    private let writeSampleIndex: OpaquePointer
    private let readSampleIndex: OpaquePointer
    private let resetGeneration: OpaquePointer
    private var observedResetGeneration: UInt64 = 0
    
    // Pre-roll priming cushion to prevent micro-underruns across asynchronous IO threads
    private var isPrimed: Bool = false
    private let preRollSamples: Int
    
    public var isLockFree: Bool {
        catomic_u64_is_lock_free(writeSampleIndex)
            && catomic_u64_is_lock_free(readSampleIndex)
            && catomic_u64_is_lock_free(resetGeneration)
    }

    public init(capacityPowerOfTwo: Int = 16) {
        let capFrames = 1 << capacityPowerOfTwo // 65536 frames
        let capSamples = capFrames * 2          // 131072 samples
        self.capacityFrames = capFrames
        self.capacitySamples = capSamples
        self.preRollSamples = min(2048, capSamples)
        self.maskSamples = capSamples - 1
        self.buffer = .allocate(capacity: capSamples)
        self.buffer.initialize(repeating: 0.0, count: capSamples)
        self.writeSampleIndex = catomic_u64_create(0)
        self.readSampleIndex = catomic_u64_create(0)
        self.resetGeneration = catomic_u64_create(0)
    }
    
    deinit {
        buffer.deallocate()
        catomic_u64_destroy(writeSampleIndex)
        catomic_u64_destroy(readSampleIndex)
        catomic_u64_destroy(resetGeneration)
    }
    
    @inline(__always)
    public var availableFramesToRead: Int {
        let w = catomic_u64_load_acquire(writeSampleIndex)
        let r = catomic_u64_load_acquire(readSampleIndex)
        let availSamples = Int(bitPattern: UInt(truncatingIfNeeded: w &- r))
        return max(0, availSamples / 2)
    }
    
    @inline(__always)
    public func write(interleaved: UnsafePointer<Float>, frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        let samples = frames * 2
        let w = catomic_u64_load_relaxed(writeSampleIndex)
        // Acquire consumer's readSampleIndex before overwriting ring buffer slots
        let r = catomic_u64_load_acquire(readSampleIndex)
        let used = Int(bitPattern: UInt(truncatingIfNeeded: w &- r))
        let freeSamples = max(0, capacitySamples - used)
        let toWrite = min(samples, freeSamples)
        guard toWrite > 0 else { return 0 }
        
        let startIdx = Int(w & UInt64(maskSamples))
        let firstChunk = min(toWrite, capacitySamples - startIdx)
        let secondChunk = toWrite - firstChunk
        
        buffer.advanced(by: startIdx).update(from: interleaved, count: firstChunk)
        if secondChunk > 0 {
            buffer.update(from: interleaved.advanced(by: firstChunk), count: secondChunk)
        }
        
        // Release store publishes written samples before updating writeSampleIndex
        catomic_u64_store_release(writeSampleIndex, w &+ UInt64(toWrite))
        return toWrite / 2
    }
    
    @inline(__always)
    public func read(interleavedOut: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        let samples = frames * 2
        let gen = catomic_u64_load_acquire(resetGeneration)
        if observedResetGeneration != gen {
            observedResetGeneration = gen
            let latestW = catomic_u64_load_acquire(writeSampleIndex)
            catomic_u64_store_release(readSampleIndex, latestW)
            isPrimed = false
        }
        // Acquire producer's writeSampleIndex before reading ring buffer slots
        let w = catomic_u64_load_acquire(writeSampleIndex)
        var r = catomic_u64_load_relaxed(readSampleIndex)
        var availSamples = Int(bitPattern: UInt(truncatingIfNeeded: w &- r))

        // Long-term clock drift ceiling handled solely by consumer (SPSC invariant)
        if availSamples > 16384 {
            r = w &- UInt64(preRollSamples)
            catomic_u64_store_release(readSampleIndex, r)
            availSamples = preRollSamples
        }
        
        // Ensure priming cushion before starting playback
        if !isPrimed {
            if availSamples >= preRollSamples {
                isPrimed = true
            } else {
                interleavedOut.initialize(repeating: 0.0, count: samples)
                return 0
            }
        }
        
        let toRead = min(samples, availSamples)
        
        if toRead > 0 {
            let startIdx = Int(r & UInt64(maskSamples))
            let firstChunk = min(toRead, capacitySamples - startIdx)
            let secondChunk = toRead - firstChunk
            
            interleavedOut.update(from: buffer.advanced(by: startIdx), count: firstChunk)
            if secondChunk > 0 {
                interleavedOut.advanced(by: firstChunk).update(from: buffer, count: secondChunk)
            }
            
            // Release store publishes freed ring slots before producer can overwrite them
            catomic_u64_store_release(readSampleIndex, r &+ UInt64(toRead))
        }
        
        // Zero-fill missing frames if under-run and re-prime so clock-drift underruns recover cleanly
        if toRead < samples {
            let missing = samples - toRead
            interleavedOut.advanced(by: toRead).initialize(repeating: 0.0, count: missing)
            if toRead == 0 {
                isPrimed = false
            }
        }
        return toRead / 2
    }
    
    public func reset() {
        _ = catomic_u64_fetch_add_acq_rel(resetGeneration, 1)
    }
}
