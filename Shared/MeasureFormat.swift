// One formatter per quantity, so the detail, inspector, list, panel, widget and alerts agree on
// precision, thresholds, the minus sign and unit names. Pure Foundation; unit-tested.

import Foundation

enum MeasureFormat {
    /// At or below this rate (either way) an aircraft is "Level", matching `ClimbState`.
    static let levelFPM = 300.0
    /// Vertical speeds are rounded to this step; finer is transponder noise.
    static let verticalStepFPM = 100.0
    /// Below this, distances keep one decimal ("3.7 nm"); from it, whole numbers ("12 nm").
    static let wholeDistanceFromNM = 9.95

    /// The real minus sign (U+2212), not a hyphen.
    static let minus = "\u{2212}"

    /// Vertical speed: "Level", "+1,800 fpm", "−800 fpm", or for metric users "+5.1 m/s".
    /// `led` gives the board's compact uppercase form ("+1,800FPM", "LEVEL").
    static func verticalSpeed(_ fpm: Double, units: UnitSystem, led: Bool = false,
                              locale: Locale = .autoupdatingCurrent) -> String {
        guard fpm.isFinite, abs(fpm) > levelFPM else { return led ? "LEVEL" : "Level" }
        let sign = fpm > 0 ? "+" : minus
        let value: String, unit: String
        if units == .metric {
            value = (abs(fpm) * 0.00508).formatted(.number.precision(.fractionLength(1)).locale(locale))
            unit = "m/s"
        } else {
            let rounded = Int((abs(fpm) / verticalStepFPM).rounded()) * Int(verticalStepFPM)
            value = rounded.formatted(.number.locale(locale))
            unit = "fpm"
        }
        return led ? "\(sign)\(value)\(unit.uppercased())" : "\(sign)\(value) \(unit)"
    }

    /// Distance: one decimal under 10 ("3.7 nm"), whole grouped numbers above ("1,320 nm").
    /// `led` gives the board's compact form ("3.7NM", "1,320KM").
    static func distance(_ nm: Double, units: UnitSystem, led: Bool = false,
                         locale: Locale = .autoupdatingCurrent) -> String {
        let metric = units == .metric
        let value = nm.isFinite ? max(0, metric ? nm * 1.852 : nm) : 0
        let number = value < wholeDistanceFromNM
            ? value.formatted(.number.precision(.fractionLength(1)).locale(locale))
            : Int(value.rounded()).formatted(.number.locale(locale))
        let unit = metric ? "km" : "nm"
        return led ? number + unit.uppercased() : "\(number) \(unit)"
    }

    /// `verticalSpeed` in the units and style of `o`.
    static func verticalSpeed(_ fpm: Double, _ o: DisplayOptions, locale: Locale = .autoupdatingCurrent) -> String {
        verticalSpeed(fpm, units: o.units, led: !o.isStandard, locale: locale)
    }

    /// `distance` in the units and style of `o`.
    static func distance(_ nm: Double, _ o: DisplayOptions, locale: Locale = .autoupdatingCurrent) -> String {
        distance(nm, units: o.units, led: !o.isStandard, locale: locale)
    }
}
