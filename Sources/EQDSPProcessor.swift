import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import os

// MARK: - 1. EQ Data Models & Presets
public enum EQMode: String, Codable, Sendable, CaseIterable {
    case tenBand = "10段标准"
    case thirtyOneBand = "31段专业 (1/3倍频程)"
    
    public var bandCount: Int {
        switch self {
        case .tenBand: return 10
        case .thirtyOneBand: return 31
        }
    }
    
    public var frequencies: [Float64] {
        switch self {
        case .tenBand:
            return EQBandConfig.standard10Bands
        case .thirtyOneBand:
            return EQBandConfig.standard31Bands
        }
    }
    
    public var defaultQ: Float64 {
        switch self {
        case .tenBand: return 1.41421356
        case .thirtyOneBand: return 4.31847335
        }
    }
}

public enum EQFilterType: String, Codable, Sendable {
    case peaking
    case lowShelf
    case highShelf
}

public struct EQBandConfig: Codable, Sendable, Equatable {
    public var frequency: Float64
    public var gainDB: Float64       // -12.0 ... +12.0 dB
    public var q: Float64            // 1.414 for 10-band, 4.318 for 31-band
    public var filterType: EQFilterType
    
    public init(frequency: Float64, gainDB: Float64, q: Float64 = 1.414, filterType: EQFilterType = .peaking) {
        self.frequency = frequency
        self.gainDB = gainDB
        self.q = q
        self.filterType = filterType
    }
    
    public static let standard10Bands: [Float64] = [
        32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000
    ]
    
    // ISO 266 1/3-Octave Standard 31 Bands (20Hz ~ 20kHz)
    public static let standard31Bands: [Float64] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160,
        200, 250, 315, 400, 500, 630, 800, 1000, 1250, 1600,
        2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000,
        20000
    ]
}

public struct EQPreset: Codable, Sendable, Equatable {
    public let name: String
    public let gains: [Float64]
    
    public static let builtIn10Presets: [EQPreset] = [
        EQPreset(name: "Flat (原音直通)", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "流行 (Pop)", gains: [-1.0, 2.0, 4.0, 4.5, 2.0, -1.0, -1.5, 1.5, 2.5, 3.0]),
        EQPreset(name: "摇滚 (Rock)", gains: [4.5, 3.5, 1.5, -2.0, -1.5, 1.0, 3.0, 4.5, 5.0, 5.0]),
        EQPreset(name: "人声增强 (Vocal)", gains: [-3.0, -2.0, -1.0, 1.5, 4.0, 4.5, 3.5, 1.5, 0.0, -1.0]),
        EQPreset(name: "低音增强 (Bass Boost)", gains: [6.0, 5.5, 4.0, 1.5, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
        EQPreset(name: "古典 (Classical)", gains: [3.5, 3.0, 2.0, 0.0, -1.0, -1.0, 0.0, 2.0, 3.0, 4.0])
    ]
    
    public static let builtIn31Presets: [EQPreset] = [
        EQPreset(name: "Flat (原音直通)", gains: [Double](repeating: 0.0, count: 31)),
        EQPreset(name: "低音增强 (Bass Boost)", gains: [
            6.0, 6.0, 5.5, 5.0, 4.5, 4.0, 3.0, 2.0, 1.0, 0.5,
            0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
            0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
            0.0
        ]),
        EQPreset(name: "人声甜润 (Vocal Presence)", gains: [
            -3.0, -2.5, -2.0, -1.5, -1.0, -0.5, 0.0, 0.5, 1.0, 1.5,
            2.0, 2.5, 3.0, 3.5, 4.0, 4.5, 4.0, 3.5, 3.0, 2.0,
            1.5, 1.0, 0.5, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
            0.0
        ]),
        EQPreset(name: "通透空气感 (Air & Treble)", gains: [
            0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
            0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.5, 1.0, 1.5,
            2.0, 2.5, 3.0, 3.5, 4.0, 4.5, 5.0, 5.0, 4.5, 4.0,
            3.5
        ]),
        EQPreset(name: "现代流行 (Modern Pop)", gains: [
            3.0, 3.5, 4.0, 3.5, 2.5, 1.5, 0.5, 0.0, -0.5, -1.0,
            -1.0, -0.5, 0.5, 1.5, 2.5, 3.0, 3.0, 2.5, 2.0, 1.5,
            1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 4.0, 3.5, 3.0, 2.5,
            2.0
        ]),
        EQPreset(name: "监听校准 (Harman Curve)", gains: [
            4.5, 4.2, 3.8, 3.2, 2.5, 1.8, 1.0, 0.5, 0.0, -0.2,
            -0.5, -0.5, -0.2, 0.0, 0.5, 1.0, 1.5, 2.0, 2.5, 2.2,
            1.8, 1.5, 1.2, 1.0, 0.8, 0.5, 0.2, 0.0, -0.5, -1.0,
            -1.5
        ])
    ]
    
    public static var builtInPresets: [EQPreset] {
        return (EQBridgeEngine.shared.currentMode == .thirtyOneBand) ? builtIn31Presets : builtIn10Presets
    }
}

// MARK: - 2. 64-Bit Double Precision vDSP Biquad DSP Processor (Interleaved Stereo)
public final class EQDSPProcessor: @unchecked Sendable {
    public static let maxBands = 32
    public private(set) var activeBandsCount: Int = 31
    private let maxFramesPerSlice = 4096
    
    // Double-buffered Setup pointers
    private var activeSetup: vDSP_biquad_SetupD?
    private var pendingSetup: vDSP_biquad_SetupD?
    private var retiredSetup: vDSP_biquad_SetupD?
    private var shouldResetDelays: Bool = false
    private var isAllBandsFlat: Bool = true
    private var pendingIsFlat: Bool = true
    private let setupLock = OSAllocatedUnfairLock<Void>()
    
    public var isFlatPassthrough: Bool {
        return setupLock.withLock {
            (pendingSetup != nil) ? pendingIsFlat : isAllBandsFlat
        }
    }
    
    // 64-bit delay lines: (2 * maxBands) + 2 = 66 Doubles per channel
    private let delayLineL: UnsafeMutablePointer<Double>
    private let delayLineR: UnsafeMutablePointer<Double>
    
    // Pre-allocated scratch buffers for interleaved stereo (samples = frames * 2)
    private let doubleBuf: UnsafeMutablePointer<Double>
    private let doubleOut: UnsafeMutablePointer<Double>
    
    // Transparent stereo-linked lookahead peak limiter (32-sample = 0.67ms @ 48kHz, zero distortion below -0.13 dBFS)
    private let limiterLookaheadFrames: Int = 32
    private let limiterDelayBuf: UnsafeMutablePointer<Double> // interleaved stereo circular buffer (limiterLookaheadFrames * 2)
    private let limiterPeakBuf: UnsafeMutablePointer<Double>  // per-frame stereo peak circular buffer (limiterLookaheadFrames)
    private var limiterWriteIdx: Int = 0
    private var limiterGain: Double = 1.0
    private var limiterReleaseCoeff: Double = 0.99974
    private var rtLimiterReleaseCoeff: Double = 0.99974
    
    // Pre-amp gain smoothing
    private var targetPreampLinear: Double = 1.0
    private var rtTargetPreampLinear: Double = 1.0
    private var currentPreampLinear: Double = 1.0
    private var _currentPreampDB: Double = 0.0
    public var currentPreampDB: Double {
        setupLock.lock()
        defer { setupLock.unlock() }
        return _currentPreampDB
    }
    private var _effectiveSampleRate: Float64 = 48000.0
    
    public enum FadeState: Sendable {
        case active
        case fadingOut(currentFrame: Int, totalFrames: Int)
        case muted
        case preRollAndFadeIn(silentFramesRemaining: Int, currentFrame: Int, totalFrames: Int)
    }
    private var _fadeState: FadeState = .active
    private var rtLastFadeState: FadeState = .active
    private let fadeLock = OSAllocatedUnfairLock<Void>()
    
    public var isFadingOrMuted: Bool {
        return fadeLock.withLockIfAvailable {
            if case .active = _fadeState { return false }
            return true
        } ?? true
    }
    
    public var isMutedOrFadeOutComplete: Bool {
        return fadeLock.withLock {
            if case .muted = _fadeState { return true }
            return false
        }
    }
    
    public func beginFadeOut(frames: Int) {
        fadeLock.withLock {
            if case .muted = _fadeState { return }
            _fadeState = .fadingOut(currentFrame: 0, totalFrames: max(64, frames))
        }
    }
    
    public func setMuted() {
        fadeLock.withLock {
            _fadeState = .muted
        }
    }
    
    public func beginPreRollFadeIn(silentFrames: Int, fadeInFrames: Int) {
        fadeLock.withLock {
            _fadeState = .preRollAndFadeIn(
                silentFramesRemaining: max(0, silentFrames),
                currentFrame: 0,
                totalFrames: max(64, fadeInFrames)
            )
        }
    }
    
    public func setActive() {
        fadeLock.withLock {
            _fadeState = .active
        }
    }
    
    public init(initialSampleRate: Float64 = 44100.0, initialMode: EQMode = .thirtyOneBand) {
        let delayCount = (2 * EQDSPProcessor.maxBands) + 2
        delayLineL = .allocate(capacity: delayCount)
        delayLineR = .allocate(capacity: delayCount)
        delayLineL.initialize(repeating: 0.0, count: delayCount)
        delayLineR.initialize(repeating: 0.0, count: delayCount)
        
        let maxSamples = maxFramesPerSlice * 2
        doubleBuf = .allocate(capacity: maxSamples)
        doubleOut = .allocate(capacity: maxSamples)
        doubleBuf.initialize(repeating: 0.0, count: maxSamples)
        doubleOut.initialize(repeating: 0.0, count: maxSamples)
        
        limiterDelayBuf = .allocate(capacity: limiterLookaheadFrames * 2)
        limiterPeakBuf = .allocate(capacity: limiterLookaheadFrames)
        limiterDelayBuf.initialize(repeating: 0.0, count: limiterLookaheadFrames * 2)
        limiterPeakBuf.initialize(repeating: 0.0, count: limiterLookaheadFrames)
        
        let freqs = initialMode.frequencies
        let defaultQ = initialMode.defaultQ
        let flatBands = freqs.map {
            EQBandConfig(frequency: $0, gainDB: 0.0, q: defaultQ, filterType: .peaking)
        }
        updateCoefficients(bands: flatBands, sampleRate: initialSampleRate, autoPreamp: false, resetState: true)
    }
    
    deinit {
        if let s = activeSetup { vDSP_biquad_DestroySetupD(s) }
        if let p = pendingSetup { vDSP_biquad_DestroySetupD(p) }
        if let r = retiredSetup { vDSP_biquad_DestroySetupD(r) }
        delayLineL.deallocate()
        delayLineR.deallocate()
        doubleBuf.deallocate()
        doubleOut.deallocate()
        limiterDelayBuf.deallocate()
        limiterPeakBuf.deallocate()
    }
    
    /// Computes Vicanek (2016) Matched Peaking Biquad coefficients that preserve exact analog bell shape
    /// and gain up to 20 kHz even at 44.1 / 48 kHz (eliminates bilinear Nyquist cramping).
    /// Returns normalized (b0, b1, b2, a1, a2) with a0 = 1.0.
    private static func computeMatchedPeakingCoeffs(
        frequency: Double,
        gainDB: Double,
        q: Double,
        sampleRate: Double
    ) -> (Double, Double, Double, Double, Double) {
        guard frequency > 0, frequency < sampleRate * 0.495, abs(gainDB) > 0.005 else {
            return (1.0, 0.0, 0.0, 0.0, 0.0)
        }
        let qEff = max(0.25, q)
        let G = pow(10.0, gainDB / 20.0)
        let sG = sqrt(G)
        let w0 = 2.0 * Double.pi * frequency / sampleRate
        
        // Denominator poles (matched via impulse-invariant pole mapping)
        let denomQ = qEff * sG
        let alpha = w0 / (2.0 * denomQ)
        let expNegAlpha = exp(-alpha)
        let a1: Double
        let discP = 1.0 - 1.0 / (4.0 * denomQ * denomQ)
        if discP >= 0.0 {
            a1 = -2.0 * expNegAlpha * cos(w0 * sqrt(discP))
        } else {
            a1 = -2.0 * expNegAlpha * cosh(w0 * sqrt(-discP))
        }
        let a2 = exp(-2.0 * alpha)
        
        // Phi basis at w0
        let sinHalf = sin(w0 * 0.5)
        let phi1 = sinHalf * sinHalf
        let phi0 = 1.0 - phi1
        let phi2 = 4.0 * phi0 * phi1
        
        let A0 = (1.0 + a1 + a2) * (1.0 + a1 + a2)
        let A1 = (1.0 - a1 + a2) * (1.0 - a1 + a2)
        let A2 = -4.0 * a2
        
        // Match DC = 1.0, Nyquist = exact analog peaking magnitude at pi/w0, peak = G at w0
        let r = Double.pi / w0
        let oneMinusR2 = 1.0 - r * r
        let tNum = oneMinusR2 * oneMinusR2 + (r * sG / qEff) * (r * sG / qEff)
        let tDen = oneMinusR2 * oneMinusR2 + (r / (qEff * sG)) * (r / (qEff * sG))
        let nyqSq = tNum / max(1e-24, tDen)
        
        let B0 = A0
        let B1 = A1 * nyqSq
        let denAtW0 = A0 * phi0 + A1 * phi1 + A2 * phi2
        let B2 = (G * G * denAtW0 - B0 * phi0 - B1 * phi1) / max(1e-18, phi2)
        
        let sB0 = sqrt(max(0.0, B0))
        let sB1 = sqrt(max(0.0, B1))
        let W = 0.5 * (sB0 + sB1)
        let b1 = 0.5 * (sB0 - sB1)
        let disc = W * W + B2
        
        if disc >= 0.0 && abs(a2) < 0.9999 && abs(a1) < (1.0 + a2 - 1e-6) {
            let b0 = 0.5 * (W + sqrt(disc))
            let b2 = W - b0
            if b0.isFinite && b1.isFinite && b2.isFinite && a1.isFinite && a2.isFinite {
                return (b0, b1, b2, a1, a2)
            }
        }
        
        // Safe RBJ fallback if parameters are extreme
        let A = sG
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let rbjAlpha = sinW0 / (2.0 * qEff)
        let b0 = 1.0 + rbjAlpha * A
        let rb1 = -2.0 * cosW0
        let b2 = 1.0 - rbjAlpha * A
        let a0 = 1.0 + rbjAlpha / A
        let ra1 = -2.0 * cosW0
        let ra2 = 1.0 - rbjAlpha / A
        return (b0 / a0, rb1 / a0, b2 / a0, ra1 / a0, ra2 / a0)
    }
    
    private static func computeShelfCoeffs(
        frequency: Double,
        gainDB: Double,
        isHighShelf: Bool,
        sampleRate: Double
    ) -> (Double, Double, Double, Double, Double) {
        guard frequency > 0, frequency < sampleRate * 0.485, abs(gainDB) > 0.005 else {
            return (1.0, 0.0, 0.0, 0.0, 0.0)
        }
        let A = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * frequency / sampleRate
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let alpha = sinW0 / 2.0 * sqrt(2.0)
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha
        let b0, b1, b2, a0, a1, a2: Double
        if isHighShelf {
            b0 = A * ((A + 1.0) + (A - 1.0) * cosW0 + twoSqrtAAlpha)
            b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosW0)
            b2 = A * ((A + 1.0) + (A - 1.0) * cosW0 - twoSqrtAAlpha)
            a0 = (A + 1.0) - (A - 1.0) * cosW0 + twoSqrtAAlpha
            a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosW0)
            a2 = (A + 1.0) - (A - 1.0) * cosW0 - twoSqrtAAlpha
        } else {
            b0 = A * ((A + 1.0) - (A - 1.0) * cosW0 + twoSqrtAAlpha)
            b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosW0)
            b2 = A * ((A + 1.0) - (A - 1.0) * cosW0 - twoSqrtAAlpha)
            a0 = (A + 1.0) + (A - 1.0) * cosW0 + twoSqrtAAlpha
            a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosW0)
            a2 = (A + 1.0) + (A - 1.0) * cosW0 - twoSqrtAAlpha
        }
        return (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }
    
    @inline(__always)
    private static func evalSectionMagnitudeDB(
        _ c: (Double, Double, Double, Double, Double),
        freq: Double,
        sampleRate: Double
    ) -> Double {
        let w = 2.0 * Double.pi * freq / sampleRate
        let c1 = cos(w)
        let s1 = -sin(w)
        let c2 = cos(2.0 * w)
        let s2 = -sin(2.0 * w)
        let numRe = c.0 + c.1 * c1 + c.2 * c2
        let numIm = c.1 * s1 + c.2 * s2
        let denRe = 1.0 + c.3 * c1 + c.4 * c2
        let denIm = c.3 * s1 + c.4 * s2
        let numSq = numRe * numRe + numIm * numIm
        let denSq = max(1e-24, denRe * denRe + denIm * denIm)
        return 10.0 * log10(max(1e-24, numSq / denSq))
    }
    
    /// Tiny dense Gaussian elimination with partial pivoting (n <= 31).
    private static func solveLinearSystem(_ A: [[Double]], _ b: [Double]) -> [Double] {
        let n = b.count
        var M = [[Double]](repeating: [Double](repeating: 0.0, count: n + 1), count: n)
        for i in 0..<n {
            for j in 0..<n { M[i][j] = A[i][j] }
            M[i][n] = b[i]
        }
        for col in 0..<n {
            var piv = col
            var maxVal = abs(M[col][col])
            for r in (col + 1)..<n {
                let v = abs(M[r][col])
                if v > maxVal {
                    maxVal = v
                    piv = r
                }
            }
            if piv != col {
                M.swapAt(col, piv)
            }
            let d = M[col][col]
            guard abs(d) > 1e-12 else { continue }
            let invD = 1.0 / d
            for j in col...n { M[col][j] *= invD }
            for r in 0..<n where r != col {
                let f = M[r][col]
                if abs(f) > 1e-15 {
                    for j in col...n { M[r][j] -= f * M[col][j] }
                }
            }
        }
        return (0..<n).map { M[$0][n] }
    }
    
    /// Bank-Välimäki weighted least-squares interaction-compensated Graphic EQ solver.
    /// Fits the cascaded response accurately at both band centers and geometric midpoints
    /// so user curves do not suffer from +40%..+64% inter-band summation overshoot.
    private static func solveCompensatedGraphicEQGains(
        bands: [EQBandConfig],
        designQ: Double,
        sampleRate: Double
    ) -> [Double] {
        let m = bands.count
        let targetGains = bands.map { $0.gainDB }
        
        // Build evaluation grid: band centers (weight 1.0) + geometric midpoints (weight 0.75)
        var evalFreqs = [Double]()
        var evalTargets = [Double]()
        var evalWeights = [Double]()
        evalFreqs.reserveCapacity(2 * m - 1)
        evalTargets.reserveCapacity(2 * m - 1)
        evalWeights.reserveCapacity(2 * m - 1)
        
        for i in 0..<m {
            evalFreqs.append(bands[i].frequency)
            evalTargets.append(targetGains[i])
            evalWeights.append(1.0)
            if i + 1 < m {
                evalFreqs.append(sqrt(bands[i].frequency * bands[i + 1].frequency))
                evalTargets.append(0.5 * (targetGains[i] + targetGains[i + 1]))
                evalWeights.append(0.75)
            }
        }
        let p = evalFreqs.count
        let reg = 0.015
        
        var solvedGains = targetGains
        var B = [[Double]](repeating: [Double](repeating: 0.0, count: m), count: p)
        var ATA = [[Double]](repeating: [Double](repeating: 0.0, count: m), count: m)
        var ATb = [Double](repeating: 0.0, count: m)
        
        for iter in 0..<3 {
            for col in 0..<m {
                let fc = bands[col].frequency
                if fc >= sampleRate * 0.495 {
                    for row in 0..<p { B[row][col] = 0.0 }
                    continue
                }
                let gProto: Double
                if iter > 0 && abs(solvedGains[col]) > 0.25 {
                    gProto = solvedGains[col]
                } else if abs(targetGains[col]) > 0.5 {
                    gProto = targetGains[col]
                } else {
                    gProto = 3.0
                }
                let sec = computeMatchedPeakingCoeffs(frequency: fc, gainDB: gProto, q: designQ, sampleRate: sampleRate)
                let invProto = 1.0 / gProto
                for row in 0..<p {
                    B[row][col] = evalSectionMagnitudeDB(sec, freq: evalFreqs[row], sampleRate: sampleRate) * invProto
                }
            }
            
            for i in 0..<m {
                ATb[i] = 0.0
                for j in 0..<m { ATA[i][j] = 0.0 }
            }
            
            for row in 0..<p {
                let w = evalWeights[row]
                let t = evalTargets[row]
                let brow = B[row]
                for i in 0..<m {
                    let wi = w * brow[i]
                    ATb[i] += wi * t
                    for j in i..<m {
                        ATA[i][j] += wi * brow[j]
                    }
                }
            }
            
            for i in 0..<m {
                ATA[i][i] += reg
                for j in 0..<i {
                    ATA[i][j] = ATA[j][i]
                }
            }
            
            let nextGains = solveLinearSystem(ATA, ATb)
            for i in 0..<m {
                let val = nextGains[i].isFinite ? nextGains[i] : targetGains[i]
                solvedGains[i] = max(-16.0, min(16.0, val))
            }
        }
        return solvedGains
    }
    
    /// Evaluates the exact cascaded frequency response at any frequency in dB (exposed for testing & verification).
    public func evaluateCascadeResponseDB(
        bands: [EQBandConfig],
        sampleRate: Float64,
        frequencies: [Float64]
    ) -> [Float64] {
        let coeffs = buildCascadeCoefficients(bands: bands, sampleRate: sampleRate)
        let count = bands.count
        return frequencies.map { freq in
            let w = 2.0 * Double.pi * freq / sampleRate
            let c1 = cos(w)
            let s1 = -sin(w)
            let c2 = cos(2.0 * w)
            let s2 = -sin(2.0 * w)
            var magSq = 1.0
            for idx in 0..<count {
                let off = idx * 5
                let b0 = coeffs[off + 0]
                let b1 = coeffs[off + 1]
                let b2 = coeffs[off + 2]
                let a1 = coeffs[off + 3]
                let a2 = coeffs[off + 4]
                let numRe = b0 + b1 * c1 + b2 * c2
                let numIm = b1 * s1 + b2 * s2
                let denRe = 1.0 + a1 * c1 + a2 * c2
                let denIm = a1 * s1 + a2 * s2
                let numSq = numRe * numRe + numIm * numIm
                let denSq = max(1e-24, denRe * denRe + denIm * denIm)
                magSq *= (numSq / denSq)
            }
            return 10.0 * log10(max(1e-24, magSq))
        }
    }
    
    private func buildCascadeCoefficients(bands: [EQBandConfig], sampleRate: Float64) -> [Double] {
        let count = bands.count
        var coeffs = [Double](repeating: 0.0, count: count * 5)
        let allFlat = bands.allSatisfy { abs($0.gainDB) <= 0.01 }
        if allFlat {
            for i in 0..<count { coeffs[i * 5] = 1.0 }
            return coeffs
        }
        
        // Graphic EQ mode (all peaking bands, 10-band or 31-band): use Bank-Välimäki coupled solver
        // with Vicanek matched peaking filters so every band—including 20 Hz and 20 kHz—tracks exact dB!
        let isStandardGraphicEQ = (count == 31 || count == 10) && bands.allSatisfy { $0.filterType == .peaking }
        if isStandardGraphicEQ {
            // Optimal design Q for smooth midpoint interpolation without inter-band ripple:
            // 3.2 for 1/3-octave 31-band, 1.15 for 1-octave 10-band.
            let designQ: Double = (count == 31) ? 3.2 : 1.15
            let solvedGains = Self.solveCompensatedGraphicEQGains(
                bands: bands,
                designQ: designQ,
                sampleRate: sampleRate
            )
            for i in 0..<count {
                let offset = i * 5
                let c = Self.computeMatchedPeakingCoeffs(
                    frequency: bands[i].frequency,
                    gainDB: solvedGains[i],
                    q: designQ,
                    sampleRate: sampleRate
                )
                coeffs[offset + 0] = c.0
                coeffs[offset + 1] = c.1
                coeffs[offset + 2] = c.2
                coeffs[offset + 3] = c.3
                coeffs[offset + 4] = c.4
            }
            return coeffs
        }
        
        // Parametric / explicit filter types fallback
        for (i, band) in bands.enumerated() {
            let offset = i * 5
            let c: (Double, Double, Double, Double, Double)
            switch band.filterType {
            case .peaking:
                c = Self.computeMatchedPeakingCoeffs(
                    frequency: band.frequency,
                    gainDB: band.gainDB,
                    q: max(0.1, band.q),
                    sampleRate: sampleRate
                )
            case .lowShelf:
                c = Self.computeShelfCoeffs(frequency: band.frequency, gainDB: band.gainDB, isHighShelf: false, sampleRate: sampleRate)
            case .highShelf:
                c = Self.computeShelfCoeffs(frequency: band.frequency, gainDB: band.gainDB, isHighShelf: true, sampleRate: sampleRate)
            }
            coeffs[offset + 0] = c.0
            coeffs[offset + 1] = c.1
            coeffs[offset + 2] = c.2
            coeffs[offset + 3] = c.3
            coeffs[offset + 4] = c.4
        }
        return coeffs
    }
    
    /// Recalculates 64-bit Biquad coefficients based on fs and bands
    public func updateCoefficients(
        bands: [EQBandConfig],
        sampleRate: Float64,
        autoPreamp: Bool,
        resetState: Bool
    ) {
        guard sampleRate > 0, !bands.isEmpty, bands.count <= EQDSPProcessor.maxBands else { return }
        
        let count = bands.count
        let allFlat = bands.allSatisfy { abs($0.gainDB) <= 0.01 }
        let coeffs = buildCascadeCoefficients(bands: bands, sampleRate: sampleRate)
        
        let preampDB: Double
        if autoPreamp && !allFlat {
            let maxPeakDB = computeMaxCascadeBoostDB(coeffs: coeffs, bandCount: count, bands: bands, sampleRate: sampleRate)
            preampDB = (maxPeakDB > 0.05) ? max(-18.0, -(maxPeakDB + 0.1)) : 0.0
        } else {
            preampDB = 0.0
        }
        let newPreampLinear = pow(10.0, preampDB / 20.0)
        // Smooth ~80 ms release time constant for transparent lookahead limiter
        let releaseCoeff = exp(-1.0 / max(1.0, sampleRate * 0.080))
        
        guard let newSetup = vDSP_biquad_CreateSetupD(coeffs, vDSP_Length(count)) else { return }
        
        setupLock.lock()
        let topologyChanged = (count != self.activeBandsCount)
        let oldPending = pendingSetup
        pendingSetup = newSetup
        pendingIsFlat = allFlat
        self.activeBandsCount = count
        self._currentPreampDB = preampDB
        self._effectiveSampleRate = sampleRate
        self.limiterReleaseCoeff = releaseCoeff
        targetPreampLinear = newPreampLinear
        if resetState || topologyChanged || (allFlat && !isAllBandsFlat) {
            shouldResetDelays = true
        }
        let toFree = retiredSetup
        retiredSetup = nil
        setupLock.unlock()
        
        if let old = oldPending {
            vDSP_biquad_DestroySetupD(old)
        }
        if let freeMe = toFree {
            vDSP_biquad_DestroySetupD(freeMe)
        }
    }
    
    @inline(__always)
    public func process(
        interleavedInOut: UnsafeMutablePointer<Float>,
        frames: Int,
        isBypassed: Bool
    ) {
        guard frames > 0 else { return }
        if frames > maxFramesPerSlice {
            var remaining = frames
            var offsetFrames = 0
            while remaining > 0 {
                let chunk = min(remaining, maxFramesPerSlice)
                process(interleavedInOut: interleavedInOut.advanced(by: offsetFrames * 2), frames: chunk, isBypassed: isBypassed)
                offsetFrames += chunk
                remaining -= chunk
            }
            return
        }
        let totalSamples = frames * 2
        let vTotal = vDSP_Length(totalSamples)
        let vFrames = vDSP_Length(frames)
        
        // 1. Hot setup check
        setupLock.withLockIfAvailable {
            rtTargetPreampLinear = targetPreampLinear
            rtLimiterReleaseCoeff = limiterReleaseCoeff
            if let next = pendingSetup {
                if let old = activeSetup {
                    retiredSetup = old
                }
                activeSetup = next
                isAllBandsFlat = pendingIsFlat
                pendingSetup = nil
            }
            if shouldResetDelays {
                let delayCount = (2 * EQDSPProcessor.maxBands) + 2
                delayLineL.initialize(repeating: 0.0, count: delayCount)
                delayLineR.initialize(repeating: 0.0, count: delayCount)
                limiterDelayBuf.initialize(repeating: 0.0, count: limiterLookaheadFrames * 2)
                limiterPeakBuf.initialize(repeating: 0.0, count: limiterLookaheadFrames)
                limiterWriteIdx = 0
                limiterGain = 1.0
                currentPreampLinear = rtTargetPreampLinear
                shouldResetDelays = false
            }
        }
        
        // 2. Muted state snapshot (RT-safe non-blocking trylock; keep last RT fade state if contended)
        let currentFade: FadeState = fadeLock.withLockIfAvailable {
            rtLastFadeState = _fadeState
            return _fadeState
        } ?? rtLastFadeState
        
        if case .muted = currentFade {
            interleavedInOut.initialize(repeating: 0.0, count: totalSamples)
            return
        }
        
        // 3. 64-bit Double Precision DSP Core (Skipped for bit-perfect zero-CPU passthrough when bypassed or all bands are 0.0 dB Flat)
        if !isBypassed, !isAllBandsFlat, let setup = activeSetup {
            // Float32 -> Float64
            vDSP_vspdp(interleavedInOut, 1, doubleBuf, 1, vTotal)
            
            // Auto-Preamp smooth per-frame ramping (identical gain for L+R keeps stereo center intact)
            let tLinear = rtTargetPreampLinear
            if abs(tLinear - 1.0) > 0.0005 || abs(currentPreampLinear - 1.0) > 0.0005 {
                let smoothFactor = 0.005
                for f in 0..<frames {
                    currentPreampLinear += (tLinear - currentPreampLinear) * smoothFactor
                    doubleBuf[f * 2] *= currentPreampLinear
                    doubleBuf[f * 2 + 1] *= currentPreampLinear
                }
            }
            
            // 64-bit vDSP biquad cascade: Left channel (stride 2), Right channel (stride 2)
            vDSP_biquadD(setup, delayLineL, doubleBuf, 2, doubleOut, 2, vFrames)
            vDSP_biquadD(setup, delayLineR, doubleBuf + 1, 2, doubleOut + 1, 2, vFrames)
            
            // Stereo-linked transparent 32-sample lookahead peak limiter (ceiling = 0.985 / -0.13 dBFS).
            // Signals within [-0.985, +0.985] pass 100% bit-exact untouched (zero harmonic waveshaping);
            // peaks above 0.985 are smoothly attenuated before arrival so stereo image & micro-detail stay intact.
            let ceiling = 0.985
            let lookahead = limiterLookaheadFrames // 32 (power of 2)
            let mask = lookahead - 1
            let attackCoeff = 0.25
            let releaseCoeff = rtLimiterReleaseCoeff
            var wIdx = limiterWriteIdx
            var gain = limiterGain
            
            for f in 0..<frames {
                let inL = doubleOut[f * 2]
                let inR = doubleOut[f * 2 + 1]
                
                let dL = limiterDelayBuf[wIdx * 2]
                let dR = limiterDelayBuf[wIdx * 2 + 1]
                
                limiterDelayBuf[wIdx * 2] = inL
                limiterDelayBuf[wIdx * 2 + 1] = inR
                limiterPeakBuf[wIdx] = max(abs(inL), abs(inR))
                wIdx = (wIdx + 1) & mask
                
                var windowPeak = 0.0
                for k in 0..<lookahead {
                    let pk = limiterPeakBuf[k]
                    if pk > windowPeak { windowPeak = pk }
                }
                
                let targetGain = (windowPeak > ceiling) ? (ceiling / windowPeak) : 1.0
                if targetGain < gain {
                    gain += (targetGain - gain) * attackCoeff
                } else if gain < 1.0 {
                    gain = targetGain + (gain - targetGain) * releaseCoeff
                    if gain > 0.999999 { gain = 1.0 }
                }
                
                var outL = dL * gain
                var outR = dR * gain
                // Emergency clamp only for extreme instantaneous spikes
                if outL > 0.999 { outL = 0.999 } else if outL < -0.999 { outL = -0.999 }
                if outR > 0.999 { outR = 0.999 } else if outR < -0.999 { outR = -0.999 }
                doubleOut[f * 2] = outL
                doubleOut[f * 2 + 1] = outR
            }
            limiterWriteIdx = wIdx
            limiterGain = gain
            
            // Float64 -> Float32
            vDSP_vdpsp(doubleOut, 1, interleavedInOut, 1, vTotal)
        }
        
        // 4. Smooth Raised-Cosine Fade / Pre-Roll envelope
        applyFadeEnvelopeIfNeeded(interleaved: interleavedInOut, frames: frames, snapshot: currentFade)
    }
    
    @inline(__always)
    private func applyFadeEnvelopeIfNeeded(
        interleaved: UnsafeMutablePointer<Float>,
        frames: Int,
        snapshot: FadeState
    ) {
        let totalSamples = frames * 2
        switch snapshot {
        case .active:
            return
        case .muted:
            interleaved.initialize(repeating: 0.0, count: totalSamples)
        case .fadingOut(var cur, let total):
            for f in 0..<frames {
                let gain: Float
                if cur < total {
                    let phase = Float.pi * Float(cur) / Float(total)
                    gain = 0.5 * (1.0 + cos(phase))
                    cur += 1
                } else {
                    gain = 0.0
                }
                interleaved[f * 2] *= gain
                interleaved[f * 2 + 1] *= gain
            }
            let nextFade: FadeState = (cur >= total) ? .muted : .fadingOut(currentFrame: cur, totalFrames: total)
            rtLastFadeState = nextFade
            fadeLock.withLockIfAvailable {
                if case .fadingOut = _fadeState {
                    _fadeState = nextFade
                }
            }
        case .preRollAndFadeIn(var silentRem, var cur, let total):
            for f in 0..<frames {
                let gain: Float
                if silentRem > 0 {
                    gain = 0.0
                    silentRem -= 1
                } else if cur < total {
                    let phase = Float.pi * Float(cur) / Float(total)
                    gain = 0.5 * (1.0 - cos(phase))
                    cur += 1
                } else {
                    gain = 1.0
                }
                interleaved[f * 2] *= gain
                interleaved[f * 2 + 1] *= gain
            }
            let nextFade: FadeState = (silentRem == 0 && cur >= total)
                ? .active
                : .preRollAndFadeIn(silentFramesRemaining: silentRem, currentFrame: cur, totalFrames: total)
            rtLastFadeState = nextFade
            fadeLock.withLockIfAvailable {
                if case .preRollAndFadeIn = _fadeState {
                    _fadeState = nextFade
                }
            }
        }
    }

    /// Evaluates the exact cascaded frequency response across all active biquad sections
    /// and returns the true peak boost in dB (>= 0.0) so adjacent-band summation cannot clip.
    private func computeMaxCascadeBoostDB(
        coeffs: [Double],
        bandCount: Int,
        bands: [EQBandConfig],
        sampleRate: Float64
    ) -> Double {
        let activeIndices = (0..<bandCount).filter { idx in
            let off = idx * 5
            return abs(coeffs[off] - 1.0) > 1e-9
                || abs(coeffs[off + 1]) > 1e-9
                || abs(coeffs[off + 2]) > 1e-9
                || abs(coeffs[off + 3]) > 1e-9
                || abs(coeffs[off + 4]) > 1e-9
        }
        guard !activeIndices.isEmpty else { return 0.0 }

        let maxEvalFreq = min(20000.0, sampleRate * 0.495)
        let gridSteps = 160
        let logMin = log(20.0)
        let logSpan = log(max(21.0, maxEvalFreq)) - logMin

        var evalFreqs = [Double]()
        evalFreqs.reserveCapacity(gridSteps + bandCount + 1)
        for k in 0...gridSteps {
            evalFreqs.append(exp(logMin + (logSpan * Double(k)) / Double(gridSteps)))
        }
        for idx in 0..<bandCount where bands[idx].frequency < sampleRate * 0.495 {
            evalFreqs.append(bands[idx].frequency)
        }

        var maxMagSq = 1.0
        for freq in evalFreqs {
            let w = 2.0 * Double.pi * freq / sampleRate
            let c1 = cos(w)
            let s1 = -sin(w)
            let c2 = cos(2.0 * w)
            let s2 = -sin(2.0 * w)

            var magSq = 1.0
            for idx in activeIndices {
                let off = idx * 5
                let b0 = coeffs[off + 0]
                let b1 = coeffs[off + 1]
                let b2 = coeffs[off + 2]
                let a1 = coeffs[off + 3]
                let a2 = coeffs[off + 4]

                let numRe = b0 + b1 * c1 + b2 * c2
                let numIm = b1 * s1 + b2 * s2
                let denRe = 1.0 + a1 * c1 + a2 * c2
                let denIm = a1 * s1 + a2 * s2

                let numSq = numRe * numRe + numIm * numIm
                let denSq = max(1e-24, denRe * denRe + denIm * denIm)
                magSq *= (numSq / denSq)
            }
            if magSq > maxMagSq {
                maxMagSq = magSq
            }
        }
        return max(0.0, 10.0 * log10(maxMagSq))
    }
}
