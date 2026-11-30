import Accelerate

/// How loud each frequency band is in one window of audio, in rough
/// sample-amplitude units (a full-scale sine is about 1).
struct AudioBands: Equatable, Sendable {
    var bass: Double
    var mid: Double
    var high: Double

    var total: Double { bass + mid + high }
}

/// What one window of audio looks like.
struct SpectralFrame: Equatable, Sendable {
    var bands: AudioBands
    /// Low-band spectral flux: how much the bass rose since the previous
    /// window, summed over 40–200 Hz on a log scale. Large on kick drums,
    /// near zero for steady sound.
    var lowFlux: Double
    /// Loudness of the window, dB relative to full scale.
    var rmsDB: Double
}

/// FFT analysis of one window of samples: band levels, low-band flux and loudness.
///
/// Stateful: the flux compares each window with the one before, so feed the
/// windows in order.
struct SpectrumAnalyzer {
    static let bassHz = 40.0...160.0
    static let midHz = 160.0...1200.0
    static let highHz = 1200.0...6000.0
    /// Where kick drums live.
    static let fluxHz = 40.0...200.0
    /// Log compression for the flux: log(1 + γ·amplitude).
    static let compression: Float = 1000

    let size: Int
    let sampleRate: Double
    /// FFT bins summed for each band.
    let bassBins: ClosedRange<Int>
    let midBins: ClosedRange<Int>
    let highBins: ClosedRange<Int>
    let fluxBins: ClosedRange<Int>

    private let dft: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]
    private let zeros: [Float]
    private var previousLog: [Float]?

    /// `size` must be a power of two (times 1, 3, 5 or 15).
    init(size: Int, sampleRate: Double) throws {
        self.size = size
        self.sampleRate = sampleRate
        dft = try vDSP.DiscreteFourierTransform(
            count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        zeros = [Float](repeating: 0, count: size)

        // Bin k covers k * sampleRate / size Hz; bin 0 is DC and is skipped.
        let lastBin = size / 2 - 1
        func bin(_ hz: Double) -> Int {
            min(max(Int((hz * Double(size) / sampleRate).rounded()), 1), lastBin)
        }
        func bins(_ first: Int, _ last: Int) -> ClosedRange<Int> {
            min(first, lastBin)...max(min(first, lastBin), last)
        }
        bassBins = bins(bin(Self.bassHz.lowerBound), bin(Self.bassHz.upperBound))
        midBins = bins(bassBins.upperBound + 1, bin(Self.midHz.upperBound))
        highBins = bins(midBins.upperBound + 1, bin(Self.highHz.upperBound))
        fluxBins = bins(bin(Self.fluxHz.lowerBound), bin(Self.fluxHz.upperBound))
    }

    /// Forgets the previous window, so the next flux starts from zero.
    mutating func reset() {
        previousLog = nil
    }

    /// Analyzes `samples` (exactly `size` of them).
    mutating func analyze(_ samples: [Float]) -> SpectralFrame {
        precondition(samples.count == size, "expected \(size) samples")
        let centered = vDSP.add(-vDSP.mean(samples), samples)  // drop any DC offset
        let rms = Double(vDSP.rootMeanSquare(centered))
        let windowed = vDSP.multiply(centered, window)
        var real = [Float](repeating: 0, count: size)
        var imaginary = [Float](repeating: 0, count: size)
        dft.transform(inputReal: windowed, inputImaginary: zeros, outputReal: &real, outputImaginary: &imaginary)

        // Per-bin amplitude: undo the FFT's N/2 scale and the Hann window's 1/2 gain,
        // so a sine of amplitude A peaks at about A.
        let scale = 4 / Float(size)
        func amplitude(_ k: Int) -> Float {
            (real[k] * real[k] + imaginary[k] * imaginary[k]).squareRoot() * scale
        }
        func level(_ bins: ClosedRange<Int>) -> Double {
            var energy: Float = 0
            for k in bins {
                let a = amplitude(k)
                energy += a * a
            }
            return Double(energy.squareRoot())
        }

        // Spectral flux on log-compressed amplitudes: only rises count.
        let logAmps = fluxBins.map { log1p(Self.compression * amplitude($0)) }
        var flux: Float = 0
        if let previousLog {
            for (now, before) in zip(logAmps, previousLog) {
                flux += max(0, now - before)
            }
        }
        previousLog = logAmps

        return SpectralFrame(
            bands: AudioBands(bass: level(bassBins), mid: level(midBins), high: level(highBins)),
            lowFlux: Double(flux),
            rmsDB: rms > 0 ? 20 * log10(rms) : -160
        )
    }
}
