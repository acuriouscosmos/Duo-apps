import Foundation

/// Fields read from one coupon's text.
nonisolated struct ParsedCoupon: Sendable, Equatable {
    var store: String?
    var kind: CouponKind = .other
    var title = ""
    var value = ""
    var expires: Date?
    var looksLikeCoupon = false
}

/// Turns the OCR'd lines of one coupon into store, type, value, description and expiry.
/// Pure Foundation, so it is unit-tested on the CI Mac (LogicTests).
nonisolated enum CouponParser {

    static let knownStores: [(pattern: String, name: String)] = [
        (#"\bCVS\b|EXTRACARE|EXTRA ?BUCKS"#, "CVS"),
        (#"WALGREENS"#, "Walgreens"),
        (#"RITE ?AID"#, "Rite Aid"),
        (#"\bTARGET\b"#, "Target"),
        (#"WAL-?MART"#, "Walmart"),
        (#"STOP ?(&|AND) ?SHOP"#, "Stop & Shop"),
        (#"\bSHAW'?S\b"#, "Shaw's"),
        (#"WHOLE ?FOODS"#, "Whole Foods"),
        (#"MARKET ?BASKET"#, "Market Basket"),
        (#"HANNAFORD"#, "Hannaford"),
        (#"TRADER ?JOE"#, "Trader Joe's"),
        (#"\bALDI\b"#, "Aldi"),
        (#"\bKOHL'?S\b"#, "Kohl's"),
        (#"\bULTA\b"#, "Ulta"),
        (#"SEPHORA"#, "Sephora"),
        (#"MICHAELS"#, "Michaels"),
        (#"JO-?ANN"#, "Joann"),
        (#"\bSTAPLES\b"#, "Staples"),
        (#"HOME ?DEPOT"#, "Home Depot"),
        (#"\bLOWE'?S\b"#, "Lowe's"),
        (#"BEST ?BUY"#, "Best Buy"),
        (#"\bCOSTCO\b"#, "Costco"),
        (#"\bBJ'?S\b"#, "BJ's"),
        (#"\bPETCO\b"#, "Petco"),
        (#"PETSMART"#, "PetSmart"),
        (#"\bT\.?J\.? ?MAXX\b"#, "TJ Maxx"),
        (#"MARSHALLS"#, "Marshalls"),
        (#"DOLLAR ?GENERAL"#, "Dollar General"),
        (#"DUNKIN"#, "Dunkin'"),
    ]

    static let expiryKeyword =
        #"\bEXP(?:IRES|IRATION|\.|\b)|VALID\s+(?:THRU|THROUGH|UNTIL|TIL|TO)\b|\bUSE\s+BY\b|GOOD\s+(?:THRU|THROUGH|UNTIL)\b|REDEEM\s+BY\b|\bENDS\b|\bVALID\b"#

    // MARK: Store

    static func detectStore(in text: String) -> String? {
        let upper = text.uppercased()
        for entry in knownStores where firstMatch(entry.pattern, in: upper) != nil {
            return entry.name
        }
        return nil
    }

    // MARK: Coupon

    static func parse(lines: [String], now: Date = .now, calendar: Calendar = .current) -> ParsedCoupon {
        let upper = normalize(lines.joined(separator: " "))
        var result = ParsedCoupon()
        result.store = detectStore(in: upper)

        let amount = #"(\d{1,3}(?:\.\d{2})?)"#
        let percent = firstMatch(#"(\d{1,2})\s?%\s?OFF"#, in: upper)
        let rewards = firstMatch(#"\$\s?"# + amount + #"\s?(?:IN\s+)?(?:EXTRA\s?BUCKS|EB\b|REWARDS?\b)"#, in: upper)
        let dollarsOff = firstMatch(#"\$\s?"# + amount + #"\s?OFF\b"#, in: upper)
        // The amount must not itself be followed by OFF: "$3.00 OFF $3 OFF ANY…" is a repeated value, not "$3 off $3".
        let spend = #"\$\s?(\d{1,4}(?:\.\d{2})?)(?![\d.]|\s?OFF)"#
        let minSpend = firstMatch(#"\bOFF\s+(?:A\s+|YOUR\s+|ANY\s+|AN\s+)?(?:(?:PURCHASE|ORDER|TRANSACTION)\s+)?(?:OF\s+)?"# + spend, in: upper)
            ?? firstMatch(#"(?:\bSPEND|PURCHASE\s+OF|\bMIN(?:IMUM)?(?:\s+PURCHASE)?(?:\s+OF)?)\s+"# + spend, in: upper)
            ?? firstMatch(#"\$\s?(\d{1,4}(?:\.\d{2})?)\s+OR\s+MORE"#, in: upper)
        let purchaseWords = firstMatch(#"\b(?:PURCHASE|ORDER|TRANSACTION|ENTIRE)\b"#, in: upper) != nil
        let isExtraBucks = upper.contains("EXTRABUCKS") || upper.contains("EXTRA BUCKS")

        if rewards != nil || isExtraBucks {
            result.kind = .rewards
            let unit = (result.store == "CVS" || isExtraBucks) ? "ExtraBucks" : "reward"
            if let a = rewards?[1] ?? dollarsOff?[1] {
                result.value = "\(money(a)) \(unit)"
            } else {
                result.value = unit
            }
        } else if let p = percent {
            result.kind = .percentOff
            result.value = "\(p[1])% off"
            if let m = minSpend { result.value += " \(money(m[1]))+" }
        } else if let d = dollarsOff {
            if let m = minSpend {
                result.kind = .offPurchase
                result.value = "\(money(d[1])) off \(money(m[1]))"
            } else if purchaseWords {
                result.kind = .offPurchase
                result.value = "\(money(d[1])) off purchase"
            } else {
                result.kind = .offItem
                result.value = "\(money(d[1])) off"
            }
        } else if firstMatch(#"\bBUY\s+(?:ONE|1)\s*,?\s*GET\s+(?:ONE|1)\b|\bBOGO\b"#, in: upper) != nil {
            result.kind = .freeItem
            result.value = "BOGO"
        } else if firstMatch(#"\bFREE\b"#, in: upper) != nil {
            result.kind = .freeItem
            result.value = "Free"
        }

        result.expires = expiry(in: lines, now: now, calendar: calendar)
        result.title = title(from: lines, store: result.store)
        result.looksLikeCoupon = result.kind != .other
            || firstMatch(#"\bCOUPON\b|\bOFF\b|\bSAVE\b|\bREWARD"#, in: upper) != nil
            || result.expires != nil
        return result
    }

    // MARK: Expiry

    static func expiry(in lines: [String], now: Date, calendar: Calendar) -> Date? {
        var keywordDates: [Date] = []
        var otherDates: [Date] = []
        let uppers = lines.map { $0.uppercased() }
        for (i, line) in uppers.enumerated() {
            let isKeyword = firstMatch(expiryKeyword, in: line) != nil
            var found = dates(in: line, now: now, calendar: calendar, allowNoYear: isKeyword)
            if isKeyword && found.isEmpty && i + 1 < uppers.count {
                // "EXPIRES" on one line, the date on the next.
                found = dates(in: uppers[i + 1], now: now, calendar: calendar, allowNoYear: true)
            }
            if isKeyword { keywordDates += found } else { otherDates += found }
        }
        if let d = keywordDates.max() { return d }
        let today = calendar.startOfDay(for: now)
        let future = Set(otherDates.filter { $0 >= today })
        return future.count == 1 ? future.first : nil
    }

    static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    static func dates(in line: String, now: Date, calendar: Calendar, allowNoYear: Bool) -> [Date] {
        var out: [Date] = []
        for m in allMatches(#"(?<!\d)(\d{1,2})\s?[/\-.]\s?(\d{1,2})\s?[/\-.]\s?(\d{4}|\d{2})(?!\d)"#, in: line) {
            if let d = makeDate(year: Int(m[3]), month: Int(m[1]), day: Int(m[2]), calendar: calendar) {
                out.append(d)
            }
        }
        for m in allMatches(#"\b(JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC)[A-Z]*\.?\s+(\d{1,2})(?:ST|ND|RD|TH)?,?\s+(\d{4})\b"#, in: line) {
            if let month = months.firstIndex(of: m[1]),
               let d = makeDate(year: Int(m[3]), month: month + 1, day: Int(m[2]), calendar: calendar) {
                out.append(d)
            }
        }
        if out.isEmpty && allowNoYear {
            // "EXP 12/31": the next time that date comes round.
            for m in allMatches(#"(?<![\d/])(\d{1,2})/(\d{1,2})(?![\d/])"#, in: line) {
                let year = calendar.component(.year, from: now)
                guard var d = makeDate(year: year, month: Int(m[1]), day: Int(m[2]), calendar: calendar) else { continue }
                if d < calendar.startOfDay(for: now),
                   let next = makeDate(year: year + 1, month: Int(m[1]), day: Int(m[2]), calendar: calendar) {
                    d = next
                }
                out.append(d)
            }
        }
        return out
    }

    static func makeDate(year: Int?, month: Int?, day: Int?, calendar: Calendar) -> Date? {
        guard var year, let month, let day, (1...12).contains(month), (1...31).contains(day) else { return nil }
        if year < 100 { year += 2000 }
        guard (2000...2100).contains(year) else { return nil }
        let comps = DateComponents(year: year, month: month, day: day)
        guard comps.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: comps)
    }

    // MARK: Title

    static func title(from lines: [String], store: String?) -> String {
        let valueWords = #"\bOFF\b|\bFREE\b|%|EXTRA\s?B[AUO]CKS|\bBOGO\b|\bSAVE\b|\bREWARD"#
        // Header-only lines ("40% off", "$4.00", "rewards") are dropped when a description line repeats
        // the value ("40% off one full-price item!"); otherwise they carry it ("$1 OFF" / "BOUNTY …").
        let candidates = lines.filter { isDescriptive($0, store: store) && !isBoilerplate($0) }
        let describedValue = candidates.contains {
            !isHeaderOnly($0) && firstMatch(valueWords, in: $0.uppercased()) != nil
        }
        let descriptive = describedValue ? candidates.filter { !isHeaderOnly($0) } : candidates
        let start = descriptive.firstIndex { firstMatch(valueWords, in: $0.uppercased()) != nil } ?? 0
        let picked = descriptive.dropFirst(start).prefix(4)
        var text = picked.joined(separator: " ")
            .replacingOccurrences(of: #"(?<![A-Za-z0-9$])S(?=\d{1,3}(?:\.\d{2})?\s?(?:OFF|off|Off|EXTRA|EB\b))"#,
                                  with: "$", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)extra\s?b[ao]cks"#, with: "ExtraBucks", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if text.count > 160 {
            let cut = text.prefix(160)
            text = (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + "…"
        }
        return prettify(text)
    }

    static func isDescriptive(_ line: String, store: String?) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        let up = t.uppercased()
        if t.count < 2 || isSeparator(t) || isMostlyDigits(t) { return false }
        if firstMatch(expiryKeyword, in: up) != nil { return false }
        // A bare date (e.g. the line after "EXPIRES").
        let withoutDates = up.replacingOccurrences(of: #"\d{1,2}\s?[/\-.]\s?\d{1,2}(?:\s?[/\-.]\s?\d{2,4})?"#,
                                                   with: "", options: .regularExpression)
        if withoutDates.filter({ $0.isLetter || $0.isNumber }).count < 2 { return false }
        if firstMatch(#"^(?:CPN|COUPON|SCAN|BARCODE|CARD\b|CASHIER|STORE\s*#|EXTRACARE(?:\s+CARD)?\s*#?)"#, in: up) != nil
            && firstMatch(#"\bOFF\b|%|\bFREE\b"#, in: up) == nil {
            return false
        }
        if let store, detectStore(in: up) == store,
           up.replacingOccurrences(of: #"[^A-Z]"#, with: "", options: .regularExpression).count <= 14,
           firstMatch(#"\bOFF\b|%|\bFREE\b|\$"#, in: up) == nil {
            return false   // a line that is just the store name / logo
        }
        return true
    }

    /// Only a value/logo: "40% off", "$4.00", "rewards", "$4.00 ExtraBucks Rewards", "CVS pharmacy".
    static func isHeaderOnly(_ line: String) -> Bool {
        let rest = line.uppercased().replacingOccurrences(
            of: #"\$\s?\d+(?:\.\d{2})?|\d{1,3}\s?%|\bOFF\b|EXTRA\s?B[AUO]CKS|\bREWARDS?\b|\bCVS\b|\bPHARMACY\b|\bCOUPON\b|[^A-Z]"#,
            with: "", options: .regularExpression)
        return rest.count < 3
    }

    /// Store fine print printed with every coupon.
    static func isBoilerplate(_ line: String) -> Bool {
        firstMatch(#"CARD\s+REQUIRED|COUPON\s?POLICY|WWW\.|\.COM\b|FOR\s+DETAILS|EXTRACARE\s+CARD|\bCPN\s?#|^SEE\b|EXCLUDES\s+SALE|^\s*ITEMS\.|^REGISTER\b"#,
                   in: line.uppercased()) != nil
    }

    /// Title Case for all-caps receipt text; small words stay lowercase.
    static func prettify(_ text: String) -> String {
        let letters = text.filter(\.isLetter)
        guard !letters.isEmpty, letters.filter(\.isUppercase).count * 10 >= letters.count * 7 else { return text }
        let small: Set<String> = ["off", "of", "or", "on", "a", "an", "and", "the", "with", "for", "to", "in", "at", "by"]
        let keepUpper: Set<String> = ["CVS", "BOGO", "EB", "RX", "CT", "OZ", "ML", "LB", "ID", "TV", "TJ", "BJ'S"]
        return text.split(separator: " ").enumerated().map { pair in
            let (i, w) = (pair.offset, String(pair.element))
            if keepUpper.contains(w.uppercased()) { return w.uppercased() }
            if w.uppercased() == "EXTRABUCKS" { return "ExtraBucks" }
            if w.uppercased() == "EXTRACARE" { return "ExtraCare" }
            let lower = w.lowercased()
            if i > 0 && small.contains(lower) { return lower }
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }.joined(separator: " ")
    }

    // MARK: Helpers

    static func normalize(_ text: String) -> String {
        var s = text.uppercased()
        // OCR often reads "$" as "S" in front of an amount: "S5.00 OFF".
        s = s.replacingOccurrences(of: #"(?<![A-Z0-9$])S(?=\d{1,3}(?:\.\d{2})?\s?(?:OFF|EXTRA|EB\b|IN\s+EXTRA))"#,
                                   with: "$", options: .regularExpression)
        s = s.replacingOccurrences(of: #"EXTRA\s?B[AO]CKS"#, with: "EXTRABUCKS", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s
    }

    static func money(_ s: String) -> String {
        guard let v = Double(s) else { return "$" + s }
        return v == v.rounded() ? "$\(Int(v))" : String(format: "$%.2f", v)
    }

    static func isSeparator(_ line: String) -> Bool {
        let t = line.replacingOccurrences(of: " ", with: "")
        return t.count >= 4 && t.allSatisfy { "-=*_~.•·✂>x".contains($0) }
    }

    static func isMostlyDigits(_ line: String) -> Bool {
        let t = line.filter { !$0.isWhitespace && $0 != "-" }
        guard t.count >= 6 else { return false }
        let digits = t.filter { $0.isASCII && $0.isNumber }.count
        return digits * 10 >= t.count * 8
    }

    static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        allMatches(pattern, in: text, limit: 1).first
    }

    static func allMatches(_ pattern: String, in text: String, limit: Int = .max) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        var out: [[String]] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out.append((0..<m.numberOfRanges).map { i in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r).uppercased()
            })
            if out.count >= limit { break }
        }
        return out
    }
}
