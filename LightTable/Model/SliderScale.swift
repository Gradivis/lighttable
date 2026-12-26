import Foundation

/// How a slider thumb's position maps to a control's value: evenly (linear) or by equal ratios (logarithmic, for Kelvin).
enum SliderScale {
    case linear, logarithmic

    static func scale(forControl id: String) -> SliderScale {
        id == "wb.temp" ? .logarithmic : .linear
    }

    /// 0...1 position of `value` in `min...max`, clamped.
    func position(of value: Double, min: Double, max: Double) -> Double {
        guard max > min else { return 0 }
        let raw: Double
        if self == .logarithmic, min > 0 {
            raw = log(value.clamped(min, max) / min) / log(max / min)
        } else {
            raw = (value - min) / (max - min)
        }
        return raw.clamped(0, 1)
    }

    /// The value at a 0...1 `position` in `min...max`; the inverse of `position(of:min:max:)`, clamped.
    func value(at position: Double, min: Double, max: Double) -> Double {
        let p = position.clamped(0, 1)
        guard max > min else { return min }
        if self == .logarithmic, min > 0 {
            return min * pow(max / min, p)
        }
        return min + p * (max - min)
    }

    /// BATCH3B: the value under a pointer `x` points from a slider's leading edge, its track `inset` in from each end;
    /// a stepped logarithmic control lands on a step.
    func value(atX x: Double, width: Double, inset: Double, min: Double, max: Double, step: Double) -> Double {
        let raw = value(at: (x - inset) / Swift.max(width - 2 * inset, 1), min: min, max: max)
        return self == .logarithmic && step > 0 ? (raw / step).rounded() * step : raw
    }
}

private extension Double {
    func clamped(_ lower: Double, _ upper: Double) -> Double {
        Swift.min(Swift.max(self, lower), upper)
    }
}
