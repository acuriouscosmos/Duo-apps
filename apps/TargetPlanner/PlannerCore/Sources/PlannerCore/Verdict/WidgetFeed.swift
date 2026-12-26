import Foundation

/// What the widgets show, written by the app to the shared keychain after each recompute and read by
/// the widget extension, which never calls the network (spec, Screens and widgets).
public struct WidgetFeed: Codable, Sendable, Equatable {
    public static let key = "feed.v1"

    public struct Point: Codable, Sendable, Equatable {
        public var date: Date
        public var value: Double

        public init(date: Date, value: Double) {
            self.date = date
            self.value = value
        }
    }

    public struct FeedTarget: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var commonName: String?
        public var filter: String?
        public var score: Double
        public var transit: Date?
        public var usableHours: Double

        public init(id: String, name: String, commonName: String?, filter: String?, score: Double, transit: Date?,
                    usableHours: Double) {
            self.id = id
            self.name = name
            self.commonName = commonName
            self.filter = filter
            self.score = score
            self.transit = transit
            self.usableHours = usableHours
        }
    }

    public struct RigFeed: Codable, Sendable, Equatable {
        public var rigID: String
        public var rigName: String
        public var verdict: NightVerdict
        public var top: [FeedTarget]

        public init(rigID: String, rigName: String, verdict: NightVerdict, top: [FeedTarget]) {
            self.rigID = rigID
            self.rigName = rigName
            self.verdict = verdict
            self.top = top
        }
    }

    /// Hours captured with one filter for a plan entry.
    public struct FilterHours: Codable, Sendable, Equatable {
        public var filter: String
        public var logged: Double
        public var goal: Double?

        public init(filter: String, logged: Double, goal: Double?) {
            self.filter = filter
            self.logged = logged
            self.goal = goal
        }

        /// "D1 3.5 of 6 hours" or "L-Quad 2.25 hours".
        public var text: String {
            let l = FilterHours.hours(logged)
            return goal.map { "\(filter) \(l) of \(FilterHours.hours($0)) hours" } ?? "\(filter) \(l) hours"
        }

        static func hours(_ h: Double) -> String {
            let r = (h * 100).rounded() / 100
            return r == r.rounded() ? String(Int(r)) : String(format: r * 10 == (r * 10).rounded() ? "%.1f" : "%.2f", r)
        }
    }

    /// One entry of the active plan tonight (spec, Widgets: plan blocks and logged hours).
    public struct FeedBlock: Codable, Sendable, Equatable {
        public var name: String
        public var filter: String
        public var start: Date?
        public var end: Date?
        public var loggedHours: Double
        /// Hours to the entry's goal level, when known.
        public var goalHours: Double?
        /// Why the entry has no block tonight.
        public var dropped: String?
        /// Hours captured per filter, with the hours wanted when the entry has goals (Jake, 2026-12-16).
        /// nil in feeds written before this.
        public var filterHours: [FilterHours]?

        public init(name: String, filter: String, start: Date?, end: Date?, loggedHours: Double, goalHours: Double?,
                    dropped: String?, filterHours: [FilterHours]? = nil) {
            self.filterHours = filterHours
            self.name = name
            self.filter = filter
            self.start = start
            self.end = end
            self.loggedHours = loggedHours
            self.goalHours = goalHours
            self.dropped = dropped
        }
    }

    public var writtenAt: Date
    public var timeZoneID: String
    public var sunset: Date?
    public var sunrise: Date?
    public var darkStart: Date?
    public var darkEnd: Date?
    public var moonIllumination: Double
    /// Moon altitude through the dark window, every 30 minutes.
    public var moonCurve: [Point]
    /// Hourly cloud cover from about now, up to 24 hours.
    public var cloud: [Point]
    public var activeRigID: String
    public var rigs: [RigFeed]
    /// The active plan re-timed for tonight (nil when there is none).
    public var planName: String?
    public var plan: [FeedBlock]?
    /// The following nights the forecast reaches, in order, so the widget can move on to the coming night
    /// when this one is over without the app running (nil in feeds written before this existed).
    public var nextNights: [WidgetFeed]?

    /// When this night is over: the end of its dark window, or sunrise without one (`NightTimes.end` in the app).
    public var end: Date? { darkEnd ?? sunrise }

    /// The night to show at `date`: the first one that isn't over, or the last one written.
    public func night(at date: Date) -> WidgetFeed {
        let all = [self] + (nextNights ?? [])
        return all.first { $0.end.map { date < $0 } ?? true } ?? all[all.count - 1]
    }

    /// Plan entries with a block tonight, in order.
    public var planBlocks: [FeedBlock] { (plan ?? []).filter { $0.start != nil && $0.end != nil } }

    /// The block running at `date`, or the next one.
    public func currentOrNextBlock(at date: Date) -> (block: FeedBlock, running: Bool)? {
        for b in planBlocks {
            if let s = b.start, let e = b.end {
                if s <= date && date < e { return (b, true) }
                if date < s { return (b, false) }
            }
        }
        return nil
    }

    public init(writtenAt: Date, timeZoneID: String, sunset: Date?, sunrise: Date?, darkStart: Date?, darkEnd: Date?,
                moonIllumination: Double, moonCurve: [Point], cloud: [Point], activeRigID: String, rigs: [RigFeed],
                planName: String? = nil, plan: [FeedBlock]? = nil) {
        self.writtenAt = writtenAt
        self.timeZoneID = timeZoneID
        self.sunset = sunset
        self.sunrise = sunrise
        self.darkStart = darkStart
        self.darkEnd = darkEnd
        self.moonIllumination = moonIllumination
        self.moonCurve = moonCurve
        self.cloud = cloud
        self.activeRigID = activeRigID
        self.rigs = rigs
        self.planName = planName
        self.plan = plan
    }

    /// The feed for one rig id, or the active rig's when `rigID` is nil or unknown.
    public func rig(_ rigID: String?) -> RigFeed? {
        rigs.first { $0.rigID == (rigID ?? activeRigID) } ?? rigs.first { $0.rigID == activeRigID } ?? rigs.first
    }

    /// Cloud points for the `hours` hours starting at the hour that contains `date`.
    public func cloudStrip(from date: Date, hours: Int = 12) -> [Point] {
        let start = date.addingTimeInterval(-3600)
        return Array(cloud.filter { $0.date > start }.prefix(hours))
    }

    /// Widget timeline dates: now, then every 30 minutes until the last written night is over (at least one entry, at
    /// most 36 hours), and the moment each night is over, so the widget moves on then and not up to half an hour late.
    public func entryDates(from now: Date) -> [Date] {
        var dates = [now]
        guard let end = (nextNights?.last ?? self).end ?? self.end, end > now else { return dates }
        var t = now.addingTimeInterval(1800)
        while t < end, dates.count < 72 {
            dates.append(t)
            t = t.addingTimeInterval(1800)
        }
        let last = dates[dates.count - 1]
        let changes = ([self] + (nextNights ?? [])).compactMap(\.end).filter { $0 > now && $0 < last }
        return Set(dates + changes).sorted()
    }

    /// Builds the feed from tonight's context and the per-rig results.
    /// `cloudFrom` is where the hourly cloud strip starts (default `now`).
    public static func make(context c: NightContext, forecast: Forecast?, now: Date, activeRigID: String,
                            rigs: [RigFeed], cloudFrom: Date? = nil) -> WidgetFeed {
        var moon: [Point] = []
        for i in stride(from: 0, to: c.steps.count, by: 6) {
            moon.append(Point(date: c.steps[i], value: c.moonAlt[i]))
        }
        var cloud: [Point] = []
        if let f = forecast {
            let first = f.hourIndex(for: cloudFrom ?? now) ?? 0
            for h in first..<min(first + 24, f.hourCount) {
                if let v = f.value(.cloudCover, hour: h) { cloud.append(Point(date: f.date(ofHour: h), value: v)) }
            }
        }
        return WidgetFeed(writtenAt: now, timeZoneID: c.site.timeZoneID, sunset: c.times.sunset, sunrise: c.times.sunrise,
                          darkStart: c.darkStart, darkEnd: c.darkEnd, moonIllumination: c.moonIllumination,
                          moonCurve: moon, cloud: cloud, activeRigID: activeRigID, rigs: rigs)
    }
}

extension WidgetFeed.FeedTarget {
    public init(_ row: ScoredTarget) {
        self.init(id: row.target.id, name: row.target.displayName, commonName: row.target.commonName,
                  filter: row.filter?.rawValue, score: row.score, transit: row.track.transit,
                  usableHours: row.usableHours)
    }
}

/// Times and lines shared by the app, the notification and the widgets.
public struct NightFormatter: Sendable {
    public let timeZone: TimeZone

    public init(timeZone: TimeZone) {
        self.timeZone = timeZone
    }

    /// "9:10 PM"
    public func time(_ date: Date) -> String {
        DateLabels.string(date, format: "h:mm a", timeZone: timeZone, posix: true)
    }

    /// "9:10 PM to 3:40 AM"
    public func window(_ w: TimeWindow) -> String { "\(time(w.start)) to \(time(w.end))" }

    /// "1:05 PM" on the same date, else "Tuesday 1:05 PM"
    func moment(_ date: Date, at now: Date) -> String {
        func day(_ d: Date) -> String { DateLabels.string(d, format: "yyyy-MM-dd", timeZone: timeZone, posix: true) }
        return day(date) == day(now) ? time(date) : "\(DateLabels.string(date, format: "EEEE", timeZone: timeZone, posix: true)) \(time(date))"
    }

    /// "5 hours old", "40 minutes old"
    public static func age(from fetched: Date, to now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(fetched) / 60))
        if minutes < 60 { return "\(minutes) minutes old" }
        let hours = Int((Double(minutes) / 60).rounded())
        return hours == 1 ? "1 hour old" : "\(hours) hours old"
    }

    /// Spec example: "GO, 9:10 PM to 3:40 AM. Plan: NGC 6888 then Sh2-129. Dew from 11:20 PM."
    /// Before plans exist (Phase 4) it names the top targets instead. `ahead`: scheduled before it is shown, so it says
    /// which forecast it stands on, and how old that is by then.
    public func notificationBody(_ v: NightVerdict, top: [WidgetFeed.FeedTarget], at fireDate: Date,
                                 plan: [WidgetFeed.FeedBlock] = [], ahead: Bool = false) -> String {
        var parts: [String] = []
        let level = v.level?.rawValue ?? "No forecast"
        if let w = v.bestWindow { parts.append("\(level), \(window(w)).") } else { parts.append("\(level).") }
        if let clear = VerdictText.clear(v.clear, time: time) { parts.append(clear + ".") }
        let blocks = plan.filter { $0.start != nil }
        if !blocks.isEmpty {
            parts.append("Plan: " + blocks.map { b in
                "\(b.name) with \(b.filter)" + (b.start.map { " from \(time($0))" } ?? "")
            }.joined(separator: " then ") + ".")
        } else if !top.isEmpty {
            parts.append("Top: " + top.prefix(2).map { t in t.filter.map { "\(t.name) with \($0)" } ?? t.name }
                .joined(separator: " then ") + ".")
        }
        if let rain = v.rain { parts.append(VerdictText.rain(rain, time: time) + ".") }
        if let fog = v.fog { parts.append(VerdictText.fog(fog, time: time) + ".") }
        if let a = v.agreement, !a.agree { parts.append(VerdictText.agreement(a) + ".") }
        if let dew = v.dew.first { parts.append("Dew from \(time(dew.from)).") }
        if let wind = v.wind { parts.append(VerdictText.wind(wind, time: time) + ".") }
        if let fetched = v.forecastFetchedAt {
            parts.append(ahead ? "As of the forecast from \(moment(fetched, at: fireDate)), \(Self.age(from: fetched, to: fireDate))."
                         : "Forecast \(Self.age(from: fetched, to: fireDate)).")
        }
        return parts.joined(separator: " ")
    }
}

extension WidgetFeed {
    /// Widget gallery placeholder: a plausible GO night.
    public static func sample(now: Date = .now) -> WidgetFeed {
        let dusk = now.addingTimeInterval(3600), dawn = now.addingTimeInterval(11 * 3600)
        let hours = (0..<10).map { NightVerdict.HourMark(start: dusk.addingTimeInterval(Double($0) * 3600),
                                                        hourClass: $0 < 7 ? .good : .fair, cloud: $0 < 7 ? 5 : 30) }
        let verdict = NightVerdict(level: .go, bestWindow: TimeWindow(start: dusk, end: dusk.addingTimeInterval(7 * 3600)),
                                   goodHours: 7, dew: [DewAlert(level: .watch, from: dusk.addingTimeInterval(4 * 3600))],
                                   wind: nil, forecastFetchedAt: now.addingTimeInterval(-3600), hours: hours,
                                   clear: [ClearSpell(window: TimeWindow(start: dusk, end: dusk.addingTimeInterval(7 * 3600)),
                                                      fromDark: true, untilDawn: false)])
        let top = [FeedTarget(id: "NGC6888", name: "NGC 6888", commonName: "Crescent Nebula", filter: "D1", score: 92,
                              transit: dusk, usableHours: 3.5),
                   FeedTarget(id: "Sh2-129", name: "Sh2-129", commonName: nil, filter: "D1", score: 88,
                              transit: dusk.addingTimeInterval(3600), usableHours: 5)]
        return WidgetFeed(writtenAt: now, timeZoneID: TimeZone.current.identifier, sunset: now, sunrise: dawn.addingTimeInterval(3600),
                          darkStart: dusk, darkEnd: dawn, moonIllumination: 0.3,
                          moonCurve: (0..<20).map { Point(date: dusk.addingTimeInterval(Double($0) * 1800), value: 40 - Double($0) * 4) },
                          cloud: (0..<24).map { Point(date: now.addingTimeInterval(Double($0) * 3600), value: $0 < 9 ? 5 : 40) },
                          activeRigID: "FRA400",
                          rigs: [RigFeed(rigID: "FRA400", rigName: "FRA400", verdict: verdict, top: top)])
    }
}
