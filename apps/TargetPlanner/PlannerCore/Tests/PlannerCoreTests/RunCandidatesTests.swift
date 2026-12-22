import Foundation
import Testing
@testable import PlannerCore

/// Run planner, Phase C: kinds, candidates and the suggestion.
@Suite struct RunCandidatesTests {
    static let sky = MoonRuleTests.sky
    static let targets = MoonRuleTests.catalog.targets
    static let apart = Rig.fra400.fovShortDeg

    static func make(_ kinds: [RunKind: ImagingFilter], flags: [String: TargetFlag] = [:], mineFirst: Bool = true,
                     limit: Int = RunCandidates.listLimit, targets: [Target] = targets) -> RunCandidates {
        make(kinds.mapValues { [$0] }, flags: flags, mineFirst: mineFirst, limit: limit, targets: targets)
    }

    static func make(_ kinds: [RunKind: [ImagingFilter]], flags: [String: TargetFlag] = [:], mineFirst: Bool = true,
                     limit: Int = RunCandidates.listLimit, targets: [Target] = targets) -> RunCandidates {
        RunCandidates(targets: targets, kinds: kinds, sky: sky, nights: 30, rules: MoonRules(), flags: flags, mineFirst: mineFirst,
                      limit: limit) { PlanWeight.standingQuality($0, rig: .fra400, site: .home) }
    }

    @Test func kindsAndFilters() throws {
        let ic443 = try PlanMoonTests.target("IC443"), ldn = try PlanMoonTests.target("LDN1622"), m81 = try PlanMoonTests.target("M81")
        #expect(RunKind.remnant.contains(ic443) && !RunKind.dark.contains(ic443))
        #expect(RunKind.dark.contains(ldn) && !RunKind.reflection.contains(ldn))
        #expect(RunKind.galaxy.contains(m81) && !RunKind.hydrogenRich.contains(m81))
        #expect(Set(RunKind.listingOrder) == Set(RunKind.allCases) && RunKind.listingOrder.count == RunKind.allCases.count)
        #expect(RunKind.sulfurRich.standardFilter(available: [.d1, .d2, .uvIRCut]) == .d2)
        #expect(RunKind.dark.standardFilter(available: [.d1, .d2, .uvIRCut]) == .uvIRCut)
        #expect(RunKind.dark.standardFilter(available: [.d1, .lQuad]) == .lQuad)
        #expect(RunKind.galaxy.standardFilter(available: [.d1]) == .d1)
        #expect(RunKind.galaxy.standardFilter(available: []) == nil)
    }

    @Test func eachTargetIsListedOnce() {
        let c = Self.make([.remnant: .d1, .sulfurRich: .d2, .hydrogenRich: .d1])
        #expect(Set(c.all.map(\.id)).count == c.all.count)
        #expect(c.groups.map(\.kind) == [.hydrogenRich, .sulfurRich, .remnant])
        #expect(c.groups.allSatisfy { $0.list.count <= RunCandidates.listLimit && !$0.list.isEmpty })
    }

    /// Stopping early changes nothing: the short list is the head of the long one.
    @Test func shortListIsTheHeadOfTheFullOne() {
        let some = Self.targets.filter { $0.kind == .galaxy }.prefix(1500)
        let short = Self.make([.galaxy: .uvIRCut], limit: 10, targets: Array(some))
        let full = Self.make([.galaxy: .uvIRCut], limit: 1500, targets: Array(some))
        #expect(short.all.map(\.id) == Array(full.all.prefix(10)).map(\.id))
        for (a, b) in zip(full.all, full.all.dropFirst()) { #expect(a.value >= b.value) }
    }

    @Test func ownTargetsLeadAndSaysWhyNot() throws {
        // M 8 is behind the Sun in January; IC 443 is well placed.
        let flags: [String: TargetFlag] = ["M8": .shortlist, "NGC7000": .shortlist, "NGC2237": .done]
        let c = Self.make([.hydrogenRich: .d1], flags: flags)
        let list = c.groups[0].list
        #expect(list.first?.id == "NGC7000" && list.first?.isMine == true)
        #expect(!list.contains { $0.id == "NGC2237" })
        let m8 = try #require(list.last)
        #expect(m8.id == "M8" && !m8.isPossible)
        #expect(m8.impossibleReason == "Below your horizon on every night while it is dark")
    }

    @Test func suggestionCoversKindsAndSharesNoFrame() {
        for kinds: [RunKind: ImagingFilter] in [[.dark: .uvIRCut, .remnant: .d2, .sulfurRich: .d2], [.hydrogenRich: .d1],
                                                [.galaxy: .uvIRCut, .cluster: .uvIRCut, .planetary: .d1, .oxygenRich: .d1]] {
            let c = Self.make(kinds), s = c.suggestion(apart: Self.apart)
            #expect(s.count == Plan.maxRunEntries)
            // One of each sort where the ticked kinds have both, else from different kinds where there are two.
            let sorts = Set(c.groups.map(\.takesMoonlight))
            #expect(Set(s.map(\.takesMoonlight)) == sorts && Set(s.map(\.kind)).count == min(kinds.count, 2))
            #expect((RunCandidates.pairNote(s) == nil) == (sorts.count == 2))
            for (i, a) in s.enumerated() {
                #expect(a.isPossible)
                for b in s.dropFirst(i + 1) { #expect(!RunCandidates.shareFrame(a.target, b.target, apart: Self.apart)) }
            }
        }
    }

    @Test func suggestionStartsFromOwnTargets() {
        let c = Self.make([.hydrogenRich: .d1], flags: ["IC410": .inProgress])
        #expect(c.suggestion(apart: Self.apart).first?.id == "IC410")
    }

    @Test func sortsFollowTheMoonRules() {
        let c = Self.make([.hydrogenRich: [.d1], .dark: [.uvIRCut, .irPass], .galaxy: [.uvIRCut, .d1]])
        #expect(Dictionary(uniqueKeysWithValues: c.groups.map { ($0.kind, $0.takesMoonlight) }) == [.hydrogenRich: true, .dark: false, .galaxy: true])
        #expect(c.all.allSatisfy { a in a.takesMoonlight == c.groups.first { $0.kind == a.kind }!.takesMoonlight })
        #expect(MoonRule(maxLit: 0.9, minSeparation: 45).takesMoonlight && !MoonRule(maxLit: 0.5, minSeparation: 45).takesMoonlight)
    }

    /// The standby's hours are its own allowed ones that no chosen target could use.
    @Test func standbysCountIdleHoursOnly() throws {
        let c = Self.make([.remnant: .d2, .dark: .uvIRCut, .hydrogenRich: .d1])
        let chosen = c.suggestion(apart: Self.apart)
        let list = c.standbys(for: chosen, apart: Self.apart)
        #expect(!list.isEmpty && list.count <= 6)
        for s in list {
            #expect(!chosen.contains { RunCandidates.shareFrame($0.target, s.candidate.target, apart: Self.apart) })
            var hours = 0.0, nights = 0
            for (k, n) in s.candidate.hours.nights.enumerated() {
                let idle = SeasonSky.hours(n.allowed.indices.map { i in n.allowed[i] && !chosen.contains { $0.hours.nights[k].allowed[i] } })
                if idle >= 1 { hours += idle; nights += 1 }
            }
            #expect(abs(hours - s.idleHours) < 1e-9 && nights == s.nights && nights > 0)
        }
        #expect(c.standbys(for: [], apart: Self.apart).isEmpty)
        // One that is the user's own leads.
        let last = try #require(list.last)
        let mine = Self.make([.remnant: .d2, .dark: .uvIRCut, .hydrogenRich: .d1], flags: [last.id: .shortlist])
        #expect(mine.standbys(for: chosen, apart: Self.apart).first?.id == last.id)
    }

    /// Two filters on a kind (Jake, 2026-12-22): the candidate's hours are the steps either allows, each once.
    @Test func severalFiltersOnAKind() throws {
        let mine: [String: TargetFlag] = ["LDN1622": .shortlist]     // listed whatever its rank
        let both = Self.make([.dark: [.uvIRCut, .irPass]], flags: mine)
        let uv = Self.make([.dark: .uvIRCut], flags: mine), ir = Self.make([.dark: .irPass], flags: mine)
        func hours(_ c: RunCandidates) throws -> SkyHours { try #require(c.all.first { $0.id == "LDN1622" }).hours }
        let a = try hours(both), u = try hours(uv), i = try hours(ir)
        #expect(a.total >= max(u.total, i.total) && a.total < u.total + i.total)
        for k in a.nights.indices {
            #expect(a.nights[k].allowed == zip(u.nights[k].allowed, i.nights[k].allowed).map { $0 || $1 })
        }
        #expect(both.groups[0].filters == [.uvIRCut, .irPass] && [ImagingFilter.uvIRCut, .irPass].words == "UV/IR cut and IR pass")
        #expect([ImagingFilter.d1, .d2, .irPass].words == "D1, D2 and IR pass" && [ImagingFilter.d1].words == "D1")
    }

    @Test func nothingTicked() {
        let c = Self.make([RunKind: [ImagingFilter]]())
        #expect(c.all.isEmpty && c.suggestion(apart: Self.apart).isEmpty)
    }
}
