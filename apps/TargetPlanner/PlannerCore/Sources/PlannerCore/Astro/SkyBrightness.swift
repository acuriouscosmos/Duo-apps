import Foundation

/// Sky surface brightness in V mag/arcsec².
public enum SkyBrightness {
    /// Bortle class midpoints, zenith V mag/arcsec² (spec, Settings model).
    public static func zenith(bortle: Int) -> Double {
        let table: [Int: Double] = [1: 21.9, 2: 21.8, 3: 21.5, 4: 20.9, 5: 20.0, 6: 19.2, 7: 18.7, 8: 18.2, 9: 17.8]
        return table[min(9, max(1, bortle))]!
    }

    /// Light-pollution sky at a given airmass: half the extinction-law slope (dome approximation).
    public static func atAirmass(zenith: Double, airmass x: Double) -> Double {
        zenith - 2.5 * log10(x) * 0.5
    }

    /// Krisciunas & Schaefer 1991 (PASP 103, 1033) moonlight at the target, V mag/arcsec².
    /// Returns nil when the Moon is down. `phaseAngle` 0 = full; `separation` Moon–target, degrees.
    public static func moonlight(phaseAngle: Double, separation: Double, moonAltitude: Double,
                                 targetAltitude: Double, k: Double = 0.20) -> Double? {
        guard moonAltitude > 0, targetAltitude > 0 else { return nil }
        let a = abs(phaseAngle)
        let illuminance = pow(10, -0.4 * (3.84 + 0.026 * a + 4e-9 * pow(a, 4)))
        let rho = max(separation, 0.1)
        let scattering = pow(10, 5.36) * (1.06 + pow(AstroMath.cosd(rho), 2)) + pow(10, 6.15 - rho / 40)
        func x(_ zenithDistance: Double) -> Double { pow(1 - 0.96 * pow(AstroMath.sind(zenithDistance), 2), -0.5) }
        let nanoLamberts = scattering * illuminance * pow(10, -0.4 * k * x(90 - moonAltitude))
            * (1 - pow(10, -0.4 * k * x(90 - targetAltitude)))
        guard nanoLamberts > 0 else { return nil }
        return (20.7233 - log(nanoLamberts / 34.08)) / 0.92104
    }

    /// Adds surface brightnesses (as fluxes).
    public static func combine(_ mags: Double?...) -> Double {
        let flux = mags.compactMap { $0 }.reduce(0) { $0 + pow(10, -0.4 * $1) }
        return -2.5 * log10(flux)
    }
}
