import Accelerate
import Foundation
import os

public final class SpectrumAnalyzer: @unchecked Sendable {
    public static let shared = SpectrumAnalyzer()
    
    public enum VisualStyle: Int, CaseIterable, Sendable {
        case bars = 0      // 经典柱状频谱
        case curve = 1     // 流体平滑曲线
        case dual = 2      // 柱状 + 曲线双显
        case off = 3       // 关闭
        
        public var title: String {
            switch self {
            case .bars: return "柱状"
            case .curve: return "曲线"
            case .dual: return "双显"
            case .off: return "关闭"
            }
        }
    }
    
    // Configuration
    private let fftSize: Int = 2048
    private let log2n: vDSP_Length = 11
    private let halfN: Int = 1024
    
    private var fftSetup: vDSP.FFT<DSPSplitComplex>?
    private var window: [Float]
    private var inputSamples: [Float]
    private var realBuffer: [Float]
    private var imagBuffer: [Float]
    private var magnitudeBuffer: [Float]
    
    // Circular audio sample buffer (raw pointer avoids Swift Array CoW on RT audio thread)
    private let ringBufferSize = 4096
    private let ringBuffer: UnsafeMutablePointer<Float>
    private var writeIndex: Int = 0
    private var hasNewAudioSamples: Bool = false
    private let ringLock = OSAllocatedUnfairLock<Void>()
    
    // Active EQ Mode & Frequencies
    private var currentMode: EQMode = .thirtyOneBand
    private var currentSampleRate: Float64 = 48000.0
    private var bandFrequencies: [Float64] = EQBandConfig.standard31Bands
    
    // Output levels (normalized 0.0 ... 1.0)
    private var smoothedLevels: [Float] = []
    private var peakLevels: [Float] = []
    private var peakHoldCounters: [Int] = []
    private let levelsLock = OSAllocatedUnfairLock<Void>()
    
    // State (protected by stateLock for RT + UI safety)
    private let stateLock = OSAllocatedUnfairLock<(isRunning: Bool, visualStyle: VisualStyle)>(initialState: (false, .dual))
    public var isRunning: Bool {
        get { stateLock.withLock { $0.isRunning } }
    }
    public var visualStyle: VisualStyle {
        get { stateLock.withLock { $0.visualStyle } }
        set { stateLock.withLock { $0.visualStyle = newValue } }
    }
    
    private init() {
        self.window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        
        self.inputSamples = [Float](repeating: 0, count: fftSize)
        self.realBuffer = [Float](repeating: 0, count: halfN)
        self.imagBuffer = [Float](repeating: 0, count: halfN)
        self.magnitudeBuffer = [Float](repeating: 0, count: halfN)
        self.ringBuffer = .allocate(capacity: ringBufferSize)
        self.ringBuffer.initialize(repeating: 0.0, count: ringBufferSize)
        
        self.fftSetup = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self)
        
        updateConfiguration(mode: .thirtyOneBand, sampleRate: 48000.0)
    }
    
    deinit {
        ringBuffer.deallocate()
    }
    
    public func start() {
        let changed = stateLock.withLock { state -> Bool in
            guard !state.isRunning else { return false }
            state.isRunning = true
            return true
        }
        guard changed else { return }
        EQBridgeEngine.shared.notifyVisualizerStateChanged()
    }
    
    public func stop() {
        let changed = stateLock.withLock { state -> Bool in
            guard state.isRunning else { return false }
            state.isRunning = false
            return true
        }
        guard changed else { return }
        ringLock.withLock {
            hasNewAudioSamples = false
            writeIndex = 0
            ringBuffer.initialize(repeating: 0.0, count: ringBufferSize)
        }
        levelsLock.withLock {
            smoothedLevels = [Float](repeating: 0, count: bandFrequencies.count)
            peakLevels = [Float](repeating: 0, count: bandFrequencies.count)
        }
        EQBridgeEngine.shared.notifyVisualizerStateChanged()
    }
    
    public func updateConfiguration(mode: EQMode, sampleRate: Float64) {
        levelsLock.withLock {
            let modeChanged = (self.currentMode != mode) || (self.smoothedLevels.count != mode.bandCount)
            self.currentMode = mode
            self.currentSampleRate = max(sampleRate, 8000.0)
            if modeChanged {
                self.bandFrequencies = (mode == .thirtyOneBand) ? EQBandConfig.standard31Bands : EQBandConfig.standard10Bands
                let count = bandFrequencies.count
                self.smoothedLevels = [Float](repeating: 0, count: count)
                self.peakLevels = [Float](repeating: 0, count: count)
                self.peakHoldCounters = [Int](repeating: 0, count: count)
            }
        }
    }
    
    // MARK: - Audio Ingestion (Real-Time IO Thread Safe)
    public func pushAudio(interleavedBuffer: UnsafePointer<Float32>, frames: Int, channels: Int = 2) {
        let active = stateLock.withLockIfAvailable { $0.isRunning && $0.visualStyle != .off } ?? false
        guard active else { return }
        // Never block the CoreAudio RT IO thread if the UI thread is currently copying samples
        guard ringLock.lockIfAvailable() else { return }
        defer { ringLock.unlock() }
        var nonSilent = false
        for i in 0..<frames {
            let left = interleavedBuffer[i * channels]
            let right = (channels > 1) ? interleavedBuffer[i * channels + 1] : left
            let mono = (left + right) * 0.5
            if abs(mono) > 1e-6 {
                nonSilent = true
            }
            ringBuffer[writeIndex] = mono
            writeIndex = (writeIndex + 1) % ringBufferSize
        }
        if nonSilent {
            hasNewAudioSamples = true
        }
    }
    
    // MARK: - FFT Processing (Called on UI Timer ~60 FPS)
    @discardableResult
    public func processFFT() -> Bool {
        let active = stateLock.withLock { $0.isRunning && $0.visualStyle != .off }
        guard active, let fft = fftSetup else { return false }
        
        // 1. Snapshot latest fftSize samples from circular ring buffer only when new non-silent audio arrived
        let hadNewAudio: Bool = ringLock.withLock {
            let flag = hasNewAudioSamples
            hasNewAudioSamples = false
            if flag {
                let curWrite = writeIndex
                let startRead = (curWrite - fftSize + ringBufferSize) % ringBufferSize
                for i in 0..<fftSize {
                    let idx = (startRead + i) % ringBufferSize
                    inputSamples[i] = ringBuffer[idx]
                }
            }
            return flag
        }
        
        if !hadNewAudio {
            return levelsLock.withLock {
                let anyActive = smoothedLevels.contains(where: { $0 >= 0.001 }) || peakLevels.contains(where: { $0 >= 0.001 })
                if !anyActive {
                    var clearedAny = false
                    for i in 0..<smoothedLevels.count where smoothedLevels[i] != 0 {
                        smoothedLevels[i] = 0
                        clearedAny = true
                    }
                    for i in 0..<peakLevels.count where peakLevels[i] != 0 {
                        peakLevels[i] = 0
                        clearedAny = true
                    }
                    return clearedAny
                }
                
                let count = smoothedLevels.count
                let decayFactor: Float = 0.85
                let peakFallSpeed: Float = 0.015
                for i in 0..<count {
                    smoothedLevels[i] *= decayFactor
                    if smoothedLevels[i] < 0.001 {
                        smoothedLevels[i] = 0
                    }
                    if peakHoldCounters[i] > 0 {
                        peakHoldCounters[i] -= 1
                    } else {
                        peakLevels[i] = max(0.0, peakLevels[i] - peakFallSpeed)
                    }
                }
                return true
            }
        }
        
        // 2. Apply Hann Window
        vDSP_vmul(inputSamples, 1, window, 1, &inputSamples, 1, vDSP_Length(fftSize))
        
        // 3. Forward FFT
        realBuffer.withUnsafeMutableBufferPointer { rPtr in
            imagBuffer.withUnsafeMutableBufferPointer { iPtr in
                var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                inputSamples.withUnsafeBytes { raw in
                    let ptr = raw.bindMemory(to: DSPComplex.self)
                    vDSP_ctoz(ptr.baseAddress!, 2, &split, 1, vDSP_Length(halfN))
                }
                fft.transform(input: split, output: &split, direction: .forward)
                vDSP_zvabs(&split, 1, &magnitudeBuffer, 1, vDSP_Length(halfN))
            }
        }
        
        // 4. Map FFT Bins to EQ Frequency Bands (snapshot config under levelsLock to avoid Swift Array race)
        let (snapshotSampleRate, snapshotBands, snapshotMode) = levelsLock.withLock {
            (currentSampleRate, bandFrequencies, currentMode)
        }

        let nyquist = Float(snapshotSampleRate * 0.5)
        let binWidth = nyquist / Float(halfN)
        let count = snapshotBands.count
        var rawBands = [Float](repeating: 0, count: count)
        // Octave bandwidth: 1/3 octave for 31-band (~1.1225x), 1 octave for 10-band (~1.414x)
        let ratio = (snapshotMode == .thirtyOneBand) ? Float(pow(2.0, 1.0 / 6.0)) : Float(pow(2.0, 1.0 / 2.0))
        let normFactor = Float(fftSize) * 0.25
        
        for (i, centerFreq) in snapshotBands.enumerated() {
            let fCenter = Float(centerFreq)
            let fLow = fCenter / ratio
            let fHigh = fCenter * ratio
            
            let minBin = max(1, Int(floor(fLow / binWidth)))
            let maxBin = min(halfN - 1, Int(ceil(fHigh / binWidth)))
            
            var maxMag: Float = 0.0
            if minBin <= maxBin {
                for b in minBin...maxBin {
                    if magnitudeBuffer[b] > maxMag {
                        maxMag = magnitudeBuffer[b]
                    }
                }
            } else {
                let bin = min(halfN - 1, max(1, Int(round(fCenter / binWidth))))
                maxMag = magnitudeBuffer[bin]
            }
            
            // Convert to Decibels and Normalize (-55dB to 0dB -> 0.0 to 1.0)
            let magDb = 20.0 * log10(max(maxMag / normFactor, 1e-4))
            let normalized = max(0.0, min(1.0, (magDb + 55.0) / 55.0))
            rawBands[i] = normalized
        }
        
        // 5. Smooth decay & peak hold
        let finalBands = rawBands
        return levelsLock.withLock {
            // If mode changed mid-FFT, discard stale rawBands rather than clobbering the new mode's arrays
            guard currentMode == snapshotMode, smoothedLevels.count == count else {
                return false
            }
            
            let decayFactor: Float = 0.85
            let peakFallSpeed: Float = 0.015
            
            for i in 0..<count {
                let current = finalBands[i]
                if current >= smoothedLevels[i] {
                    // Instant attack
                    smoothedLevels[i] = current
                } else {
                    // Smooth exponential release
                    smoothedLevels[i] = smoothedLevels[i] * decayFactor + current * (1.0 - decayFactor)
                }
                
                // Peak hold
                if smoothedLevels[i] >= peakLevels[i] {
                    peakLevels[i] = smoothedLevels[i]
                    peakHoldCounters[i] = 18 // Hold peak for ~300ms at 60 FPS
                } else {
                    if peakHoldCounters[i] > 0 {
                        peakHoldCounters[i] -= 1
                    } else {
                        peakLevels[i] = max(0.0, peakLevels[i] - peakFallSpeed)
                    }
                }
            }
            return true
        }
    }
    
    // MARK: - Level Snapshot for UI Rendering
    public func getLatestLevels() -> (levels: [Float], peaks: [Float]) {
        return levelsLock.withLock { (smoothedLevels, peakLevels) }
    }
}
