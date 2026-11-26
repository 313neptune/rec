import Foundation

/// In-place iterative radix-2 complex FFT.
struct FFT {
    let n: Int
    let logN: Int
    let cosT: [Double], sinT: [Double]
    let rev: [Int]

    init(size: Int) {
        n = size
        var l = 0; while (1 << l) < size { l += 1 }
        logN = l
        cosT = (0..<size / 2).map { cos(-2 * Double.pi * Double($0) / Double(size)) }
        sinT = (0..<size / 2).map { sin(-2 * Double.pi * Double($0) / Double(size)) }
        rev = (0..<size).map { i in
            var r = 0, x = i
            for _ in 0..<l { r = (r << 1) | (x & 1); x >>= 1 }
            return r
        }
    }

    func transform(_ re: UnsafeMutablePointer<Double>, _ im: UnsafeMutablePointer<Double>, inverse: Bool) {
        for i in 0..<n {
            let j = rev[i]
            if j > i { swap(&re[i], &re[j]); swap(&im[i], &im[j]) }
        }
        var size = 2
        while size <= n {
            let half = size / 2, step = n / size
            var start = 0
            while start < n {
                var k = 0
                for j in start..<(start + half) {
                    let wr = cosT[k], wi = inverse ? -sinT[k] : sinT[k]
                    let xr = re[j + half] * wr - im[j + half] * wi
                    let xi = re[j + half] * wi + im[j + half] * wr
                    re[j + half] = re[j] - xr; im[j + half] = im[j] - xi
                    re[j] += xr; im[j] += xi
                    k += step
                }
                start += size
            }
            size <<= 1
        }
        if inverse {
            let s = 1 / Double(n)
            for i in 0..<n { re[i] *= s; im[i] *= s }
        }
    }
}

/// Uniformly partitioned overlap-save convolution of one channel (latency = block size).
final class PartitionedConvolver {
    let block: Int
    let fft: FFT
    let bins: Int
    private var hRe: [[Double]] = [], hIm: [[Double]] = []
    private var fdlRe: [[Double]] = [], fdlIm: [[Double]] = []
    private var fdlPos = 0
    private var inBuf: [Double]       // last 2*block input samples
    private var outBuf: [Float]       // current output block
    private var fill = 0
    private var workRe: [Double], workIm: [Double]
    private var accRe: [Double], accIm: [Double]

    init(ir: [Float], block: Int = 512) {
        self.block = block
        fft = FFT(size: block * 2)
        bins = block + 1
        inBuf = [Double](repeating: 0, count: block * 2)
        outBuf = [Float](repeating: 0, count: block)
        workRe = [Double](repeating: 0, count: block * 2); workIm = workRe
        accRe = [Double](repeating: 0, count: block * 2); accIm = accRe
        let parts = max(1, (ir.count + block - 1) / block)
        for p in 0..<parts {
            var re = [Double](repeating: 0, count: block * 2), im = re
            for i in 0..<block {
                let j = p * block + i
                if j < ir.count { re[i] = Double(ir[j]) }
            }
            re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
                fft.transform(r.baseAddress!, m.baseAddress!, inverse: false)
            } }
            hRe.append(Array(re[0..<bins])); hIm.append(Array(im[0..<bins]))
        }
        fdlRe = Array(repeating: [Double](repeating: 0, count: bins), count: parts)
        fdlIm = fdlRe
    }

    func reset() {
        for i in inBuf.indices { inBuf[i] = 0 }
        for i in outBuf.indices { outBuf[i] = 0 }
        for p in fdlRe.indices { for k in 0..<bins { fdlRe[p][k] = 0; fdlIm[p][k] = 0 } }
        fill = 0
    }

    /// Feeds one sample, returns the convolved sample from one block ago.
    @inline(__always) func process(_ x: Float) -> Float {
        let y = outBuf[fill]
        inBuf[block + fill] = Double(x)
        fill += 1
        if fill == block { runBlock(); fill = 0 }
        return y
    }

    private func runBlock() {
        let n2 = block * 2
        for i in 0..<n2 { workRe[i] = inBuf[i]; workIm[i] = 0 }
        workRe.withUnsafeMutableBufferPointer { r in workIm.withUnsafeMutableBufferPointer { m in
            fft.transform(r.baseAddress!, m.baseAddress!, inverse: false)
        } }
        let parts = hRe.count
        fdlPos = (fdlPos + parts - 1) % parts
        for k in 0..<bins { fdlRe[fdlPos][k] = workRe[k]; fdlIm[fdlPos][k] = workIm[k] }
        for k in 0..<n2 { accRe[k] = 0; accIm[k] = 0 }
        accRe.withUnsafeMutableBufferPointer { ar in accIm.withUnsafeMutableBufferPointer { ai in
            for p in 0..<parts {
                let slot = (fdlPos + p) % parts
                fdlRe[slot].withUnsafeBufferPointer { xr in fdlIm[slot].withUnsafeBufferPointer { xi in
                    hRe[p].withUnsafeBufferPointer { hr in hIm[p].withUnsafeBufferPointer { hi in
                        for k in 0..<bins {
                            let a = xr[k], b = xi[k], c = hr[k], d = hi[k]
                            ar[k] += a * c - b * d
                            ai[k] += a * d + b * c
                        }
                    } }
                } }
            }
            // Hermitian mirror for a real-valued inverse.
            for k in 1..<block { ar[n2 - k] = ar[k]; ai[n2 - k] = -ai[k] }
            fft.transform(ar.baseAddress!, ai.baseAddress!, inverse: true)
        } }
        for i in 0..<block { outBuf[i] = Float(accRe[block + i]) }
        for i in 0..<block { inBuf[i] = inBuf[block + i] }
    }
}

public enum ReverbIR {
    /// Stereo decaying-noise impulse (0.5 s + size × 2.8 s), normalized the way Web Audio's ConvolverNode does.
    public static func make(size: Double, sampleRate: Double, seed: UInt64 = 0xD2) -> [[Float]] {
        let dur = 0.5 + size * 2.8
        let len = Int(jsRound(sampleRate * dur))
        let rnd = SeededRandom(seed: seed &+ UInt64(size * 1000))
        var chans: [[Float]] = []
        var power = 0.0
        for _ in 0..<2 {
            var d = [Float](repeating: 0, count: len)
            for i in 0..<len {
                let v = (rnd.next() * 2 - 1) * pow(1 - Double(i) / Double(len), 2.2)
                d[i] = Float(v); power += v * v
            }
            chans.append(d)
        }
        // Chromium: scale = 1/sqrt(power/(ch*len)) × 10^(-58/20) × 44100/sr
        var p = (power / Double(2 * len)).squareRoot()
        if !p.isFinite || p < 0.000125 { p = 0.000125 }
        let scale = Float(1 / p * pow(10, -58.0 / 20) * 44100 / sampleRate)
        return chans.map { $0.map { $0 * scale } }
    }
}
