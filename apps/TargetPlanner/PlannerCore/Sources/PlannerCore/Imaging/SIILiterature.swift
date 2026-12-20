import Foundation

/// Published [S II] 6717+6731 / Hα ratios for popular targets (spec, Target brightness inputs:
/// confidence "literature"). Each value is a typical figure for the bright filaments or the main body;
/// real nebulae vary across the face, and the narrowband survey outranks these wherever it measured sulfur.
/// Collected 2026-12-13; southern entries 2026-12-20. Line ratios this close in wavelength barely change with reddening.
public enum SIILiterature {
    public struct Entry: Sendable {
        public let ids: [String]          // catalog ids that share this value
        public let ratio: Double
        public let source: String
    }

    public static let entries: [Entry] = [
        Entry(ids: ["IC443"], ratio: 1.0,
              source: "Bakış et al. 2024, MNRAS 532, 2570: 0.4 to 2.9 on the northeast rim, 0.5 to 1.4 in its filaments"),
        Entry(ids: ["Sh2-240"], ratio: 1.1,
              source: "Ren et al. 2018, RAA 18, 111 (LAMOST): Hα/[S II] peaks near 0.77; Fesen et al. 1985: 0.90 to 0.93"),
        Entry(ids: ["NGC6960", "NGC6992", "NGC6995", "NGC6979", "NGC6974", "Sh2-103"], ratio: 0.6,
              source: "Patnaude et al. 2002, arXiv astro-ph/0206492: 0.53 to 0.59 in radiative filaments; sulfur-bright knots reach 2 to 3"),
        Entry(ids: ["NGC2237", "NGC2246", "NGC2239"], ratio: 0.15,
              source: "Zhang et al., AJ (LAMOST; arXiv 2510.08950): 0.05 to 0.3 inside the Rosette's optical boundary"),
        Entry(ids: ["NGC6888"], ratio: 0.15,
              source: "Fernández-Martín et al. 2012, A&A 541, A119: about 0.1 to 0.26; Esteban et al. 2016, MNRAS (arXiv 1605.07800): 0.03 to 0.13"),
        Entry(ids: ["NGC7635"], ratio: 0.08,
              source: "Esteban et al. 2016, MNRAS (arXiv 1605.07800): 0.04 to 0.19 across six apertures"),
        Entry(ids: ["Sh2-308"], ratio: 0.07,
              source: "Esteban et al. 2016, MNRAS (arXiv 1605.07800): 0.066"),
        // Sulfur options C (2026-12-20): popular targets between declination −16° and −37°, south of the narrowband
        // survey, where every other line target has only an estimate by type. Ratios from (6717 + 6731) / 6563.
        Entry(ids: ["M8", "NGC6530", "Sh2-25"], ratio: 0.13,
              source: "Singh et al. 2026, ApJ (SDSS-V Local Volume Mapper; arXiv 2603.22382): 0.13 averaged over the whole field, 0.11 around Herschel 36; Mavromatakis et al. 2004 (ratio imaging): about 0.3"),
        Entry(ids: ["M20"], ratio: 0.16,
              source: "García-Rojas et al. 2006, MNRAS 368, 253 (arXiv astro-ph/0601595): 0.16 near the centre; Mavromatakis et al. 2004, A&A 426, 567: 0.1 in the centre to 0.25 outside"),
        Entry(ids: ["NGC2467", "Sh2-311"], ratio: 0.18,
              source: "García-Rojas et al. 2005, MNRAS 362, 301 (arXiv astro-ph/0506409, S 311): 0.18"),
        Entry(ids: ["NGC7293"], ratio: 0.10,
              source: "Sánchez et al., SDSS-V Local Volume Mapper Helix release (arXiv 2602.10072): 0.10 integrated; Henry et al. 1999, ApJ 517, 782: 0.02 to 0.13 by position"),
        Entry(ids: ["G6.4-0.1", "W28"], ratio: 0.7,
              source: "Mavromatakis, Xilouris & Boumis 2004, A&A 426, 567: about 0.7 on the bright filaments, 0.6 to 1.1 across the remnant (ratio imaging)"),
    ]

    private static let byID: [String: Entry] = {
        var out: [String: Entry] = [:]
        for e in entries { for id in e.ids { out[id] = e } }
        return out
    }()

    /// The published value for a target, by its id or any alias.
    public static func value(for t: Target) -> Entry? {
        if let e = byID[t.id] { return e }
        for a in t.aliases { if let e = byID[a] { return e } }
        return nil
    }
}
