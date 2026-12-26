//
//  BrushBlend.swift
//  LightTable
//
//  Neural brush, slice 1: puts a filler's output back into the crop it came from. Pure functions on PixelCrop:
//  a seam fix (the colour difference at the mask edge is spread into the fill), re-grain only when the fill kept
//  too little of the surrounding grain, then a feathered blend that touches nothing outside the mask.
//  Ported from the spike's spot.py (post and regrain); thresholds live in NeuralBrushTuning.
//

import Foundation

/// A seeded, platform-independent Gaussian source (SplitMix64 and Box-Muller), so re-grain is repeatable.
struct BrushNoise {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func uniform() -> Double {
        Double(next() >> 11) / Double(UInt64(1) << 53)
    }

    mutating func gaussian() -> Double {
        let u1 = max(uniform(), 1e-300), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
}

/// Seam fix, grain measurement, re-grain and feathered blend for neural brush fills.
enum BrushBlend {
    typealias Planes = [[Float]]

    /// High-pass standard deviation per channel on the ring around the mask (`surround`) and inside it (`fill`).
    /// `ratio` is how much of the surround's grain the fill keeps (1 when the surround has none).
    struct GrainStats: Equatable {
        var surround: [Double]
        var fill: [Double]
        var ratio: Double
    }

    /// `fill` blended into `original` inside `mask` only: seam fixed (unless `seamFix` is false), re-grained when
    /// needed, feathered over `feather` px inwards from the mask edge. Pixels outside the mask are `original`'s bytes.
    static func compose(original: PixelCrop, fill: PixelCrop, mask: MaskCrop, feather: Double, seed: UInt64, seamFix: Bool = true) -> PixelCrop {
        guard let layered = layer(original: original, fill: fill, mask: mask, feather: feather, seed: seed, seamFix: seamFix) else { return original }
        return blended(original, layer: layered, mask: mask)
    }

    /// `layer` laid over `original` inside `mask`, rounded to bytes: what `compose` returns.
    static func blended(_ original: PixelCrop, layer layered: (fill: Planes, alpha: [Float]), mask: MaskCrop) -> PixelCrop {
        let f = layered.fill, alpha = layered.alpha
        let inside = mask.inside
        var out = original
        for i in 0..<(original.width * original.height) where inside[i] {
            let a = alpha[i]
            for c in 0..<3 { out.rgb[i * 3 + c] = byte(Float(original.rgb[i * 3 + c]) * (1 - a) + f[c][i] * a) }
        }
        return out
    }

    /// What `compose` blends in: the fill after seam fix and re-grain (unclamped), and its weight per pixel
    /// (`featherAlpha`). Nil when the mask is empty.
    static func layer(original: PixelCrop, fill: PixelCrop, mask: MaskCrop, feather: Double, seed: UInt64, seamFix: Bool = true) -> (fill: Planes, alpha: [Float])? {
        precondition(original.width == fill.width && original.height == fill.height && original.width == mask.width && original.height == mask.height, "blend inputs differ in size")
        let inside = mask.inside
        guard inside.contains(true) else { return nil }
        let w = original.width, h = original.height
        let distOut = distance(to: inside, width: w, height: h)
        let o = planes(original)
        var f = planes(fill)
        if seamFix { f = seamFixed(f, original: o, inside: inside, distOut: distOut, width: w, height: h) }
        f = regrained(f, original: o, inside: inside, distOut: distOut, width: w, height: h, seed: seed)
        return (f, featherAlpha(mask: mask, feather: feather))
    }

    /// Blend weight per pixel: 0 outside the mask, rising with distance from the mask edge to 1 at `feather` px.
    static func featherAlpha(mask: MaskCrop, feather: Double) -> [Float] {
        let inside = mask.inside
        let distIn = distance(to: inside.map { !$0 }, width: mask.width, height: mask.height)
        let span = Float(max(feather, 1))
        return (0..<inside.count).map { inside[$0] ? min(1, distIn[$0] / span) : 0 }
    }

    static func grainStats(of image: PixelCrop, original: PixelCrop, mask: MaskCrop) -> GrainStats {
        let inside = mask.inside
        let distOut = distance(to: inside, width: mask.width, height: mask.height)
        return grainStats(planes(image), original: planes(original), inside: inside, distOut: distOut, width: mask.width, height: mask.height).stats
    }

    /// `fill` with seeded grain added inside the mask when it keeps less than regrainThreshold of the surround's
    /// grain; otherwise `fill` unchanged.
    static func regrain(_ fill: PixelCrop, original: PixelCrop, mask: MaskCrop, seed: UInt64) -> PixelCrop {
        let inside = mask.inside
        let distOut = distance(to: inside, width: mask.width, height: mask.height)
        let before = planes(fill)
        let after = regrained(before, original: planes(original), inside: inside, distOut: distOut, width: mask.width, height: mask.height, seed: seed)
        return after == before ? fill : crop(after, width: fill.width, height: fill.height)
    }

    // MARK: - Steps

    static func seamFixed(_ fill: Planes, original: Planes, inside: [Bool], distOut: [Float], width w: Int, height h: Int) -> Planes {
        let ring: [Float] = (0..<inside.count).map { !inside[$0] && Double(distOut[$0]) <= NeuralBrushTuning.seamRing ? 1 : 0 }
        guard ring.contains(1) else { return fill }
        let sigma = max(NeuralBrushTuning.seamSigmaMinimum, Double(max(w, h)) / NeuralBrushTuning.seamSigmaDivisor)
        let weight = blur(ring, width: w, height: h, sigma: sigma)
        var out = fill
        for c in 0..<3 {
            let offset = blur((0..<ring.count).map { (original[c][$0] - fill[c][$0]) * ring[$0] }, width: w, height: h, sigma: sigma)
            for i in 0..<inside.count where inside[i] { out[c][i] += offset[i] / (weight[i] + 1e-6) }
        }
        return out
    }

    static func regrained(_ fill: Planes, original: Planes, inside: [Bool], distOut: [Float], width w: Int, height h: Int, seed: UInt64) -> Planes {
        let (stats, correlation) = grainStats(fill, original: original, inside: inside, distOut: distOut, width: w, height: h)
        guard stats.ratio < NeuralBrushTuning.regrainThreshold else { return fill }
        var rng = BrushNoise(seed: seed)
        let count = w * h
        let shared = (0..<count).map { _ in rng.gaussian() }
        let keep = correlation.squareRoot(), own = (1 - correlation).squareRoot()
        var out = fill
        for c in 0..<3 {
            let add = (max(stats.surround[c] * stats.surround[c] - stats.fill[c] * stats.fill[c], 0)).squareRoot()
            guard add > 0 else { continue }
            let raw: [Float] = (0..<count).map { Float(keep * shared[$0] + own * rng.gaussian()) }
            let noise = smoothed(raw, width: w, height: h)
            // Scale by the noise's own high-pass deviation, so the result measures like the surround.
            let level = deviation(highpass(noise, width: w, height: h), where: inside)
            guard level > 0 else { continue }
            let scale = Float(add / level)
            for i in 0..<count where inside[i] { out[c][i] += noise[i] * scale }
        }
        return out
    }

    static func grainStats(_ image: Planes, original: Planes, inside: [Bool], distOut: [Float], width w: Int, height h: Int) -> (stats: GrainStats, correlation: Double) {
        let ring: [Bool] = (0..<inside.count).map {
            !inside[$0] && Double(distOut[$0]) > NeuralBrushTuning.grainRingInner && Double(distOut[$0]) <= NeuralBrushTuning.grainRingOuter
        }
        let ringPass = original.map { highpass($0, width: w, height: h) }
        let fillPass = image.map { highpass($0, width: w, height: h) }
        let surround = ringPass.map { deviation($0, where: ring) }
        let fill = fillPass.map { deviation($0, where: inside) }
        let total = surround.reduce(0, +)
        let ratio = total > 1e-6 ? fill.reduce(0, +) / total : 1
        var correlations: [Double] = []
        for (a, b) in [(0, 1), (0, 2), (1, 2)] {
            let cov = covariance(ringPass[a], ringPass[b], where: ring)
            let denominator = surround[a] * surround[b]
            correlations.append(denominator > 1e-9 ? cov / denominator : 0)
        }
        let correlation = min(1, max(0, correlations.reduce(0, +) / 3))
        return (GrainStats(surround: surround, fill: fill, ratio: ratio), correlation)
    }

    // MARK: - Pixel helpers

    static func planes(_ crop: PixelCrop) -> Planes {
        let count = crop.width * crop.height
        return (0..<3).map { c in (0..<count).map { Float(crop.rgb[$0 * 3 + c]) } }
    }

    static func crop(_ planes: Planes, width: Int, height: Int) -> PixelCrop {
        var bytes = [UInt8](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            for c in 0..<3 { bytes[i * 3 + c] = byte(planes[c][i]) }
        }
        return PixelCrop(width: width, height: height, rgb: bytes)
    }

    static func byte(_ value: Float) -> UInt8 {
        UInt8(min(255, max(0, value.rounded())))
    }

    /// Chamfer distance (steps of 1 and the square root of 2) from every pixel to the nearest pixel in `set`;
    /// pixels in the set are 0, and every pixel is very far when the set is empty.
    static func distance(to set: [Bool], width w: Int, height h: Int) -> [Float] {
        let far = Float.greatestFiniteMagnitude / 4, diagonal: Float = 1.414_213_6
        var d = set.map { $0 ? 0 : far }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard d[i] > 0 else { continue }
                var v = d[i]
                if x > 0 { v = min(v, d[i - 1] + 1) }
                if y > 0 {
                    v = min(v, d[i - w] + 1)
                    if x > 0 { v = min(v, d[i - w - 1] + diagonal) }
                    if x < w - 1 { v = min(v, d[i - w + 1] + diagonal) }
                }
                d[i] = v
            }
        }
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in stride(from: w - 1, through: 0, by: -1) {
                let i = y * w + x
                guard d[i] > 0 else { continue }
                var v = d[i]
                if x < w - 1 { v = min(v, d[i + 1] + 1) }
                if y < h - 1 {
                    v = min(v, d[i + w] + 1)
                    if x < w - 1 { v = min(v, d[i + w + 1] + diagonal) }
                    if x > 0 { v = min(v, d[i + w - 1] + diagonal) }
                }
                d[i] = v
            }
        }
        return d
    }

    /// Gaussian blur approximated by three box passes each way (edges average over what is there).
    static func blur(_ plane: [Float], width w: Int, height h: Int, sigma: Double) -> [Float] {
        let radius = max(1, Int((((4 * sigma * sigma + 1).squareRoot() - 1) / 2).rounded()))
        var out = plane
        for _ in 0..<3 {
            out = boxMean(out, width: w, height: h, radius: radius, horizontal: true)
            out = boxMean(out, width: w, height: h, radius: radius, horizontal: false)
        }
        return out
    }

    static func highpass(_ plane: [Float], width w: Int, height h: Int) -> [Float] {
        let low = blur(plane, width: w, height: h, sigma: NeuralBrushTuning.highpassSigma)
        return (0..<plane.count).map { plane[$0] - low[$0] }
    }

    private static func boxMean(_ a: [Float], width w: Int, height h: Int, radius r: Int, horizontal: Bool) -> [Float] {
        var out = [Float](repeating: 0, count: a.count)
        let lines = horizontal ? h : w, length = horizontal ? w : h, step = horizontal ? 1 : w
        var prefix = [Double](repeating: 0, count: length + 1)
        for line in 0..<lines {
            let base = horizontal ? line * w : line
            for k in 0..<length { prefix[k + 1] = prefix[k] + Double(a[base + k * step]) }
            for k in 0..<length {
                let lo = max(0, k - r), hi = min(length - 1, k + r)
                out[base + k * step] = Float((prefix[hi + 1] - prefix[lo]) / Double(hi - lo + 1))
            }
        }
        return out
    }

    /// A light [1 2 1] smoothing each way, so added grain is not single-pixel sharp (the spike's 0.6 px blur).
    private static func smoothed(_ a: [Float], width w: Int, height h: Int) -> [Float] {
        func pass(_ src: [Float], horizontal: Bool) -> [Float] {
            var out = src
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    let (prev, next): (Int, Int) = horizontal
                        ? (x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i)
                        : (y > 0 ? i - w : i, y < h - 1 ? i + w : i)
                    out[i] = (src[prev] + 2 * src[i] + src[next]) / 4
                }
            }
            return out
        }
        return pass(pass(a, horizontal: true), horizontal: false)
    }

    private static func deviation(_ a: [Float], where region: [Bool]) -> Double {
        var n = 0.0, sum = 0.0, sum2 = 0.0
        for i in 0..<a.count where region[i] {
            let v = Double(a[i])
            n += 1
            sum += v
            sum2 += v * v
        }
        guard n > 1 else { return 0 }
        let mean = sum / n
        return max(0, sum2 / n - mean * mean).squareRoot()
    }

    private static func covariance(_ a: [Float], _ b: [Float], where region: [Bool]) -> Double {
        var n = 0.0, sa = 0.0, sb = 0.0, sab = 0.0
        for i in 0..<a.count where region[i] {
            let x = Double(a[i]), y = Double(b[i])
            n += 1
            sa += x
            sb += y
            sab += x * y
        }
        guard n > 1 else { return 0 }
        return sab / n - (sa / n) * (sb / n)
    }
}
