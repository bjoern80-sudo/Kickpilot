import Foundation

/// League rules and tuning of the transfer automation.
enum AutoRules {
    static let maxSquadSize = 18
    static let maxPerClub = 3
    /// Minimum players per position that must always stay in the squad
    /// (1 TW, 2 ABW, 3 MIT, 4 ST): at least 1 goalkeeper, 3 defenders, 1 striker.
    static let minPerPosition: [Int: Int] = [1: 1, 2: 3, 4: 1]

    static func positionName(_ pos: Int) -> String {
        switch pos {
        case 1: return "Torhüter"
        case 2: return "Abwehrspieler"
        case 3: return "Mittelfeldspieler"
        case 4: return "Stürmer"
        default: return "Spieler"
        }
    }
    /// Players that are never planned for sale (best by Ø points) – a full lineup.
    static let keepCore = 11
    /// Formations allowed by Kickbase (defenders-midfielders-forwards, always 1 goalkeeper).
    static let formations: [(Int, Int, Int)] = [(3, 4, 3), (3, 5, 2), (4, 2, 4), (4, 3, 3), (4, 4, 2), (4, 5, 1), (5, 3, 2), (5, 4, 1)]

    private static func need(_ f: (Int, Int, Int)) -> [Int: Int] { [1: 1, 2: f.0, 3: f.1, 4: f.2] }

    /// The core: best valid line-up by Ø points (positions respected, best formation).
    /// Falls back to the top 11 by Ø points if the squad cannot field any formation.
    static func coreEleven(_ squad: [Player]) -> Set<String> {
        let byPos = Dictionary(grouping: squad, by: \.position)
            .mapValues { $0.sorted { $0.averagePoints > $1.averagePoints } }
        var best: (total: Double, xi: [Player])? = nil
        for f in formations {
            let need = need(f)
            guard need.allSatisfy({ byPos[$0.key, default: []].count >= $0.value }) else { continue }
            let xi = need.flatMap { byPos[$0.key, default: []].prefix($0.value) }
            let total = xi.reduce(0) { $0 + $1.averagePoints }
            if best == nil || total > best!.total { best = (total, xi) }
        }
        let xi = best?.xi ?? Array(squad.sorted { $0.averagePoints > $1.averagePoints }.prefix(keepCore))
        return Set(xi.map(\.id))
    }

    /// Can one more player of `position` join starters with these counts per position
    /// in some allowed formation?
    static func canAdd(_ position: Int, to counts: [Int: Int]) -> Bool {
        formations.contains { f in
            need(f).allSatisfy { pos, n in counts[pos, default: 0] + (pos == position ? 1 : 0) <= n }
        }
    }
    /// Selling to Kickbase always pays 100 % of the market value (confirmed by the user).
    static let kickbaseSaleFactor = 1.0
    /// Margin on top of the strongest expected competitor bid (percentage points).
    static let bidMarginPct = 1.0
    /// Overpay assumed for managers without enough history.
    static let defaultOverpayPct = 3.0
    /// Minimum number of buys before a manager's profile counts.
    static let minSamples = 3
    /// Bid premium = this percentile of what all rivals paid above the market value in the
    /// last `premiumWindowDays` (≈ win probability; `ofc` only counts my own bids).
    static let winProbability = 0.8
    static let premiumWindowDays = 21
    /// Fewer rival buys in the window → all earlier rival buys.
    static let minPremiumSamples = 10
    /// Days of market value momentum used to judge a player.
    static let momentumDays = 3.0
    /// Planned holding period: sell after this many days of further growth.
    static let holdDays = 3.0
    /// Trend stability: at least this many rising days among the last 5.
    static let minRisingDays = 4
    /// Minimum expected profit per bid: at least this share of the bid (scales with price) …
    static let minProfitPct = 5.0
    /// … and never less than this absolute floor.
    static let minProfit = 100_000.0
    /// Value buy (user, 24.12.2026): cheap risers bought only to sell later with profit.
    static let valueBuyMaxMV = 2_000_000.0
    static let valueBuyMinRisePct = 5.0
    static let valueBuyBidPct = 10.0
    /// Trend reversal: the bottom lies within the last this many days …
    static let reversalWindow = 6
    /// … has been followed by at least this many rising days in a row …
    static let reversalMinRises = 2
    /// … and before the bottom the value fell by at least this much (percent, within 10 days).
    static let reversalMinDropPct = 5.0
    /// The relevant peak is the highest value within this many days before the current rise.
    static let peakLookbackDays = 30
    /// Small dips (in percent) that do not end a rising phase.
    static let riseTolerancePct = 0.5
    /// Backtest window in days.
    static let backtestDays = 120
    /// Budget deadline: every Friday 20:30 (German time). Purchases that complete after it
    /// count for the following week and may push the budget below zero again right away.
    static let deadlineWeekday = 6 // Sunday = 1 … Friday = 6
    static let deadlineHour = 20
    static let deadlineMinute = 30
    /// Kickbase updates all market values once a day at 22:00 (German time).
    static let marketValueUpdateHour = 22
    /// Total bids may push the budget down to −30 % of the team value (league rule).
    static let maxDebtShareOfTeamValue = 0.30
    /// From this many hours before the deadline the sale plan is pushed.
    static let deadlineWarningHours = 6.0

    static var berlin: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return c
    }

    /// Next Friday 20:30 Europe/Berlin (today if it is still before 20:30 on a Friday).
    static func nextDeadline(after now: Date = Date()) -> Date {
        berlin.nextDate(
            after: now,
            matching: DateComponents(hour: deadlineHour, minute: deadlineMinute, second: 0, weekday: deadlineWeekday),
            matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(7 * 86_400)
    }
}

/// Market value valid at a moment, from a (sorted ascending) history.
/// The history point of day d already holds the value of the 22:00 update on d
/// (checked 29.11.2026: buy 20:19 and sale to Kickbase 20:25 on the same day –
/// the sale price matched the point of the previous day). So before 22:00 the
/// point of the previous day applies, from 22:00 on the point of the same day.
func marketValue(in history: [MVPoint], at date: Date) -> Double? {
    let cutoff = mvPointDay(validAt: date)
    return history.last(where: { $0.date <= cutoff })?.value ?? history.first?.value
}

/// Date (UTC midnight, like `MVPoint.date`) of the history point valid at `date`.
func mvPointDay(validAt date: Date) -> Date {
    let c = AutoRules.berlin.dateComponents([.year, .month, .day, .hour], from: date)
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC") ?? .current
    guard let day = utc.date(from: DateComponents(year: c.year, month: c.month, day: c.day)) else { return date }
    return (c.hour ?? 0) < AutoRules.marketValueUpdateHour ? day.addingTimeInterval(-86_400) : day
}

func percentile(_ values: [Double], _ p: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    let s = values.sorted()
    let idx = min(s.count - 1, max(0, Int((Double(s.count - 1) * p).rounded())))
    return s[idx]
}

// MARK: - Bidder profiles

/// How much a manager typically pays above the market value of the purchase day.
struct BidderProfile: Identifiable {
    let id: String
    let name: String
    let samples: Int
    let medianOverpay: Double?
    /// 75th percentile – used as "what they would roughly bid".
    let typicalHighOverpay: Double?
    let maxOverpay: Double?
    let buysPerWeek: Double

    var isReliable: Bool { samples >= AutoRules.minSamples }
    /// Expected bid premium in percent, falling back to a default.
    var expectedOverpay: Double { (isReliable ? typicalHighOverpay : nil) ?? AutoRules.defaultOverpayPct }

    init(manager: Manager, transfers: [Transfer], history: [String: [MVPoint]]) {
        id = manager.id
        name = manager.name
        let buys = transfers.filter { $0.buyerId == manager.id }
        let ratios: [Double] = buys.compactMap { t in
            guard let h = history[t.playerId], let mv = marketValue(in: h, at: t.date), mv > 0 else { return nil }
            return (t.price / mv - 1) * 100
        }
        samples = ratios.count
        medianOverpay = percentile(ratios, 0.5)
        typicalHighOverpay = percentile(ratios, 0.75)
        maxOverpay = ratios.max()
        if let oldest = transfers.map(\.date).min() {
            let weeks = max(1, Date().timeIntervalSince(oldest) / (7 * 86_400))
            buysPerWeek = Double(buys.count) / weeks
        } else {
            buysPerWeek = 0
        }
    }
}

// MARK: - Market premium

struct MarketPremium: Hashable {
    /// Premium above the market value needed to win (percent, without margin).
    let pct: Double
    let samples: Int
    /// 0 = all earlier buys (the window had too few).
    let windowDays: Int

    var basis: String {
        if samples == 0 { return "Standardwert" }
        let span = windowDays > 0 ? "\(windowDays) Tage" : "alle"
        return "\(Int(AutoRules.winProbability * 100))-%-Wert aus \(samples) Konkurrenzkäufen (\(span))"
    }
}

/// What rivals paid above the market value valid at the purchase – moving with time.
/// `at(_:)` only uses buys before the date, so the backtest sees what was known then.
final class PremiumModel {
    private let buys: [(date: Date, pct: Double)]
    private var cache: [Date: MarketPremium] = [:]

    init(transfers: [Transfer], history: [String: [MVPoint]], myUserId: String) {
        buys = transfers.compactMap { t -> (date: Date, pct: Double)? in
            guard let buyer = t.buyerId, buyer != myUserId,
                  let h = history[t.playerId], let mv = marketValue(in: h, at: t.date), mv > 0 else { return nil }
            return (t.date, (t.price / mv - 1) * 100)
        }
        .sorted { $0.date < $1.date }
    }

    func at(_ date: Date) -> MarketPremium {
        if let c = cache[date] { return c }
        let start = date.addingTimeInterval(-Double(AutoRules.premiumWindowDays) * 86_400)
        let before = buys.filter { $0.date < date }.map(\.pct)
        let recent = buys.filter { $0.date >= start && $0.date < date }.map(\.pct)
        let result: MarketPremium
        if recent.count >= AutoRules.minPremiumSamples {
            result = MarketPremium(pct: percentile(recent, AutoRules.winProbability) ?? 0,
                                   samples: recent.count, windowDays: AutoRules.premiumWindowDays)
        } else if before.count >= AutoRules.minSamples {
            result = MarketPremium(pct: percentile(before, AutoRules.winProbability) ?? 0,
                                   samples: before.count, windowDays: 0)
        } else {
            result = MarketPremium(pct: AutoRules.defaultOverpayPct, samples: 0, windowDays: 0)
        }
        cache[date] = result
        return result
    }
}

/// Number of daily 22:00 market value updates in (start, end].
func marketValueUpdates(from start: Date, to end: Date) -> Int {
    guard end > start else { return 0 }
    let cal = AutoRules.berlin
    var day = cal.startOfDay(for: start)
    var count = 0
    while day <= end {
        if let update = cal.date(bySettingHour: AutoRules.marketValueUpdateHour, minute: 0, second: 0, of: day),
           update > start, update <= end {
            count += 1
        }
        guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
        day = next
    }
    return count
}

/// Market value valid when the listing ends: + the daily trend for every 22:00 update
/// before then (bids are compared with the value at expiry).
func expectedMarketValue(_ p: Player, dailyGain: Double, now: Date) -> Double {
    guard let end = p.expiresAt else { return p.marketValue }
    return max(0, p.marketValue + Double(marketValueUpdates(from: now, to: end)) * dailyGain)
}

// MARK: - Trend & peaks

enum TrendPattern: String, Hashable {
    /// Rose on most of the last days.
    case steadyRise = "stabiler Anstieg"
    /// Fell to a bottom and is rising again since.
    case reversal = "Trendumkehr"
    case valueBuy = "Wertkauf"
    case none = "kein Muster"

    var short: String {
        switch self {
        case .steadyRise: return "Anstieg"
        case .reversal: return "Umkehr"
        case .valueBuy: return "Wert"
        case .none: return "–"
        }
    }
}

/// Market value trend of a player: current rise, previous peak and expected sale value.
struct TrendEvaluation: Hashable {
    let pattern: TrendPattern
    /// Bottom of a reversal and how far the value fell before it.
    let trough: Double?
    let dropBeforeTroughPct: Double?
    let current: Double
    /// Average absolute gain per day over the last `momentumDays`.
    let dailyGain: Double
    let momentumPct: Double
    /// Rising days among the last 5.
    let risingDays: Int
    /// Highest value within `peakLookbackDays` before the current rising phase – usually not exceeded.
    let peak: Double?
    let peakDate: Date?
    /// Expected value after `holdDays`, capped at the previous peak.
    let expectedSale: Double

    func with(pattern: TrendPattern, expectedSale: Double) -> TrendEvaluation {
        TrendEvaluation(pattern: pattern, trough: trough, dropBeforeTroughPct: dropBeforeTroughPct, current: current,
                        dailyGain: dailyGain, momentumPct: momentumPct, risingDays: risingDays, peak: peak,
                        peakDate: peakDate, expectedSale: expectedSale)
    }

    var headroomPct: Double? {
        guard let peak, current > 0 else { return nil }
        return (peak / current - 1) * 100
    }

    /// - Parameter points: daily history, ascending; the last point is "today".
    static func evaluate(_ points: [MVPoint]) -> TrendEvaluation? {
        let v = points.map(\.value)
        let n = v.count
        let back = Int(AutoRules.momentumDays)
        guard n >= max(6, back + 1), let current = v.last, current > 0 else { return nil }

        let base = v[n - 1 - back]
        var dailyGain = (current - base) / Double(back)
        let momentumPct = base > 0 ? (current / base - 1) * 100 : 0
        let risingDays = (n - 5..<n).filter { v[$0] > v[$0 - 1] }.count

        // Trend reversal: recent bottom, clear fall before it, rising every day since.
        var pattern: TrendPattern = risingDays >= AutoRules.minRisingDays && momentumPct > 0 ? .steadyRise : .none
        var trough: Double? = nil
        var drop: Double? = nil
        let window = min(AutoRules.reversalWindow, n - 1)
        if n >= 12, let t = (n - window..<n).min(by: { v[$0] < v[$1] }),
           n - 1 - t >= AutoRules.reversalMinRises,
           (t + 1..<n).allSatisfy({ v[$0] > v[$0 - 1] }),
           let before = v[max(0, t - 10)..<t].max(), v[t] > 0 {
            let fell = (before / v[t] - 1) * 100
            if fell >= AutoRules.reversalMinDropPct {
                trough = v[t]
                drop = fell
                if pattern == .none {
                    pattern = .reversal
                    // Momentum since the bottom.
                    dailyGain = (current - v[t]) / Double(n - 1 - t)
                }
            }
        }

        // Walk back to the start of the current rising phase (small dips tolerated).
        var start = n - 1
        while start > 0, v[start - 1] <= v[start] * (1 + AutoRules.riseTolerancePct / 100) {
            start -= 1
        }
        var peak: Double? = nil
        var peakDate: Date? = nil
        let lookFrom = max(0, start - AutoRules.peakLookbackDays)
        if start > 0, let idx = v[lookFrom..<start].indices.max(by: { v[$0] < v[$1] }) {
            peak = v[idx]
            peakDate = points[idx].date
        }

        let projected = current + max(0, dailyGain) * AutoRules.holdDays
        let expectedSale = peak.map { $0 > current ? min($0, projected) : current } ?? current
        return TrendEvaluation(
            pattern: pattern, trough: trough, dropBeforeTroughPct: drop,
            current: current, dailyGain: dailyGain, momentumPct: momentumPct,
            risingDays: risingDays, peak: peak, peakDate: peakDate, expectedSale: expectedSale
        )
    }
}

/// History with today's market value appended – only if it is a new value.
/// Kickbase updates market values once a day at 22:00; before that the current
/// value equals the last history point and appending it would fake a "flat" day.
func historyWithCurrent(_ h: [MVPoint], current: Double, now: Date) -> [MVPoint] {
    guard current > 0 else { return h }
    guard let last = h.last else { return [MVPoint(date: now, value: current)] }
    if abs(last.value - current) < 1 { return h }
    if Calendar.current.isDate(last.date, inSameDayAs: now) {
        return h.dropLast() + [MVPoint(date: last.date, value: current)]
    }
    return h + [MVPoint(date: now, value: current)]
}

enum BidCheck {
    case ok(profit: Double)
    case skip(String)

    /// The buy rules shared by live planning and the backtest.
    static func check(_ t: TrendEvaluation, bid: Double, isFit: Bool) -> BidCheck {
        if !isFit { return .skip("nicht fit") }
        if t.pattern == .none {
            return .skip(t.dailyGain > 0
                ? "weder stabiler Anstieg (\(t.risingDays)/5 Tage) noch Trendumkehr"
                : "kein Aufwärtstrend")
        }
        guard let peak = t.peak else { return .skip("zu wenig Verlauf für einen Hochpunkt") }
        if peak <= t.current { return .skip("liegt schon über dem letzten Hochpunkt (\(Fmt.mio(peak)))") }
        let profit = t.expectedSale - bid
        let required = max(AutoRules.minProfit, bid * AutoRules.minProfitPct / 100)
        if profit < required {
            return .skip("Gewinn bis Hochpunkt zu klein (\(Fmt.signedEur(profit)))")
        }
        return .ok(profit: profit)
    }
}

/// Value buy: MV < 2 Mio., ≥ 5 % up since the last update, value after `holdDays` (last gain
/// continued) ≥ bid + 5 %. Points do not matter. Same as value_check in planner.py.
enum ValueBuy {
    static func bid(_ p: Player) -> Double {
        roundBid(max(p.marketValue * (1 + AutoRules.valueBuyBidPct / 100), p.effectivePrice))
    }

    static func check(_ h: [MVPoint], bid: Double, isFit: Bool) -> (expectedSale: Double, profit: Double)? {
        guard isFit, h.count >= 2, h[h.count - 2].value > 0 else { return nil }
        let cur = h[h.count - 1].value, prev = h[h.count - 2].value
        guard cur < AutoRules.valueBuyMaxMV, (cur / prev - 1) * 100 >= AutoRules.valueBuyMinRisePct else { return nil }
        let expected = cur + (cur - prev) * AutoRules.holdDays
        let profit = expected - bid
        return profit >= bid * AutoRules.minProfitPct / 100 ? (expected, profit) : nil
    }
}

func roundBid(_ raw: Double) -> Double { (raw / 10_000).rounded(.up) * 10_000 + 1_111 }

// MARK: - Backtest

/// How the buy rule would have done in the past: buy at day d (MV + premium),
/// sell after `holdDays` at the then market value.
struct BacktestStats: Hashable {
    var signals = 0
    var wins = 0
    var totalProfitPct = 0.0
    /// Sold value reached the predicted target.
    var targetReached = 0

    var hitRate: Double { signals > 0 ? Double(wins) / Double(signals) * 100 : 0 }
    var avgProfitPct: Double { signals > 0 ? totalProfitPct / Double(signals) : 0 }
    var targetRate: Double { signals > 0 ? Double(targetReached) / Double(signals) * 100 : 0 }

    mutating func add(bid: Double, sold: Double, target: Double) {
        signals += 1
        if sold > bid { wins += 1 }
        if sold >= target { targetReached += 1 }
        totalProfitPct += (sold / bid - 1) * 100
    }
}

struct BacktestResult: Hashable {
    var all = BacktestStats()
    var steady = BacktestStats()
    var reversal = BacktestStats()

    /// The premium moves with time: on day d only rival buys before d count.
    static func run(histories: [[MVPoint]], premiums: PremiumModel) -> BacktestResult {
        var r = BacktestResult()
        let hold = Int(AutoRules.holdDays)
        for h in histories where h.count > 30 {
            let firstDay = max(10, h.count - AutoRules.backtestDays)
            guard firstDay < h.count - hold else { continue }
            for d in firstDay..<(h.count - hold) {
                guard let t = TrendEvaluation.evaluate(Array(h[0...d])) else { continue }
                let premium = premiums.at(h[d].date).pct + AutoRules.bidMarginPct
                let bid = roundBid(t.current * (1 + premium / 100))
                guard case .ok = BidCheck.check(t, bid: bid, isFit: true) else { continue }
                let sold = h[d + hold].value
                r.all.add(bid: bid, sold: sold, target: t.expectedSale)
                if t.pattern == .reversal {
                    r.reversal.add(bid: bid, sold: sold, target: t.expectedSale)
                } else {
                    r.steady.add(bid: bid, sold: sold, target: t.expectedSale)
                }
            }
        }
        return r
    }
}

// MARK: - Plan

struct BuyProposal: Identifiable, Hashable {
    let player: Player
    let bid: Double
    /// Market value growth over `AutoRules.momentumDays` in percent.
    let momentumPct: Double
    /// Premium needed to beat the rivals in percent (and what it is based on).
    let competitorPct: Double
    let premiumBasis: String
    /// Expected sale value (capped at the last peak) minus the bid.
    let expectedGain: Double
    let trend: TrendEvaluation
    /// Auction ends after Friday 20:30 – does not count for this week's balance.
    let afterDeadline: Bool
    var id: String { player.id }
    var bidOverMVPct: Double { player.marketValue > 0 ? (bid / player.marketValue - 1) * 100 : 0 }
}

struct SaleProposal: Identifiable, Hashable {
    let player: Player
    let expectedProceeds: Double
    /// Gain vs. own purchase price (or 7-day growth if unknown), in percent.
    let gainPct: Double
    let gainBasis: String
    var id: String { player.id }
}

struct SkippedCandidate: Identifiable, Hashable {
    let player: Player
    let reason: String
    var id: String { player.id }
}

struct AutoPlan {
    var buys: [BuyProposal] = []
    var skipped: [SkippedCandidate] = []
    var sales: [SaleProposal] = []
    /// Overall room: budget − all open bids + 30 % of the team value.
    var globalLimit: Double = 0
    var debtLimit: Double = 0
    /// All my open bids, including auctions ending after the deadline.
    var allOpenBids: Double = 0
    var deadline = AutoRules.nextDeadline()
    var budgetAfterSales: Double = 0
    /// Budget minus open bids ending before the deadline (basis of the Friday balance).
    var committedBudget: Double = 0
    /// Premium needed to beat the rivals (percent) and what it is based on.
    var competitorPct: Double = AutoRules.defaultOverpayPct
    var premiumBasis = "–"
    /// Daily market value trend of market players (for the value at expiry).
    var dailyGain: [String: Double] = [:]
    var created = Date()
    var backtest = BacktestResult()

    /// Bid the model would place on this player (same formula as for proposals): premium on
    /// the market value valid at expiry (listings ending after 22:00 see the next update),
    /// never below the asking price.
    func recommendedBid(for p: Player) -> Double {
        let mv = expectedMarketValue(p, dailyGain: dailyGain[p.id] ?? 0, now: created)
        return roundBid(max(mv * (1 + (competitorPct + AutoRules.bidMarginPct) / 100), p.effectivePrice))
    }
    /// My open bids on players whose auction ends before the deadline.
    var openBids: Double = 0

    var totalBids: Double { buys.reduce(0) { $0 + $1.bid } }
}

enum AutoPlanner {
    /// - Parameters:
    ///   - openBidPlayerIds: players I already bid on (skipped for new bids).
    static func plan(
        budget: Double,
        squad: [Player],
        market: [Player],
        myUserId: String,
        transfers: [Transfer],
        profiles: [BidderProfile],
        history: [String: [MVPoint]],
        openBidPlayerIds: Set<String>,
        now: Date = Date()
    ) -> AutoPlan {
        var plan = AutoPlan()
        plan.created = now
        plan.deadline = AutoRules.nextDeadline(after: now)
        // Open bids that may still win before the deadline count as already spent.
        plan.openBids = market
            .filter { ($0.expiresAt ?? .distantFuture) <= plan.deadline }
            .compactMap(\.myOfferPrice)
            .reduce(0, +)
        let committedBudget = budget - plan.openBids
        plan.committedBudget = committedBudget

        // League rule: all bids together may push the budget to at most −30 % of the team value.
        let teamValue = squad.reduce(0) { $0 + $1.marketValue }
        plan.debtLimit = teamValue * AutoRules.maxDebtShareOfTeamValue
        plan.allOpenBids = market.compactMap(\.myOfferPrice).reduce(0, +)
        plan.globalLimit = max(0, budget - plan.allOpenBids + plan.debtLimit)

        // Premium needed to beat the rivals: what they paid recently (all of them, moving).
        let premiums = PremiumModel(transfers: transfers, history: history, myUserId: myUserId)
        let marketPremium = premiums.at(now)
        let competitorPct = marketPremium.pct
        let premiumBasis = marketPremium.basis
        plan.competitorPct = competitorPct
        plan.premiumBasis = premiumBasis

        // Players I already bid on may still join the squad.
        let pending = market.filter { $0.myOfferPrice != nil }
        var squadCount = squad.count + pending.count
        var perClub = Dictionary(grouping: squad + pending, by: \.teamId).mapValues(\.count)
        var globalRemaining = plan.globalLimit

        plan.backtest = BacktestResult.run(histories: Array(history.values), premiums: premiums)

        // Evaluate every market player (not my own listings); best expected profit first.
        var trends: [(Player, TrendEvaluation, [MVPoint])] = []
        for p in market where p.sellerUserId != myUserId && p.marketValue > 0 {
            let h = historyWithCurrent(history[p.id] ?? [], current: p.marketValue, now: now)
            guard let t = TrendEvaluation.evaluate(h) else {
                plan.skipped.append(.init(player: p, reason: "kein Marktwertverlauf"))
                continue
            }
            plan.dailyGain[p.id] = t.dailyGain
            trends.append((p, t, h))
        }
        let evaluated: [(Player, TrendEvaluation, Double, BidCheck)] = trends.map { p, t, h in
            // Odd amount just above a round number beats "round" bids of others.
            let bid = plan.recommendedBid(for: p)
            let check = BidCheck.check(t, bid: bid, isFit: p.isFit)
            // shortcut: value buys are not in the backtest yet, add them if the rule stays.
            if case .skip = check, let v = ValueBuy.check(h, bid: ValueBuy.bid(p), isFit: p.isFit) {
                return (p, t.with(pattern: .valueBuy, expectedSale: v.expectedSale), ValueBuy.bid(p), .ok(profit: v.profit))
            }
            return (p, t, bid, check)
        }
        .sorted { a, b in
            func profit(_ c: BidCheck) -> Double { if case .ok(let x) = c { return x } else { return -.infinity } }
            return profit(a.3) > profit(b.3)
        }

        for (p, trend, bid, check) in evaluated {
            let momentum = trend.momentumPct
            let expectedGain: Double
            switch check {
            case .skip(let reason):
                plan.skipped.append(.init(player: p, reason: reason))
                continue
            case .ok(let profit):
                expectedGain = profit
            }
            let ends = p.expiresAt ?? .distantFuture
            let afterDeadline = ends > plan.deadline

            // Only bid on the day the listing ends: by then the trend is more reliable.
            let endsToday = p.expiresAt.map { AutoRules.berlin.isDate($0, inSameDayAs: now) } ?? false

            if openBidPlayerIds.contains(p.id) {
                plan.skipped.append(.init(player: p, reason: "Du hast schon geboten"))
            } else if !endsToday {
                plan.skipped.append(.init(player: p, reason: "Angebot endet nicht heute"))
            } else if squadCount >= AutoRules.maxSquadSize {
                plan.skipped.append(.init(player: p, reason: "Kader voll (\(AutoRules.maxSquadSize))"))
            } else if perClub[p.teamId, default: 0] >= AutoRules.maxPerClub {
                plan.skipped.append(.init(player: p, reason: "Schon \(AutoRules.maxPerClub) Spieler dieses Vereins"))
            } else if bid > globalRemaining {
                plan.skipped.append(.init(player: p, reason: "Über der Minus-Grenze (−\(Int(AutoRules.maxDebtShareOfTeamValue * 100)) % Teamwert)"))
            } else {
                plan.buys.append(.init(
                    player: p, bid: bid, momentumPct: momentum,
                    competitorPct: competitorPct, premiumBasis: premiumBasis,
                    expectedGain: expectedGain, trend: trend, afterDeadline: afterDeadline
                ))
                squadCount += 1
                perClub[p.teamId, default: 0] += 1
                globalRemaining -= bid
            }
        }
        plan.buys.sort { $0.expectedGain > $1.expectedGain }

        // Friday balance: sell the players outside the best line-up (Ø points) first.
        let core = AutoRules.coreEleven(squad)
        plan.sales = saleProposals(
            budget: committedBudget, squad: squad, core: core, myUserId: myUserId,
            transfers: transfers, history: history, now: now
        )
        plan.budgetAfterSales = committedBudget + plan.sales.reduce(0) { $0 + $1.expectedProceeds }
        return plan
    }

    /// Weakest players with the best value gain, until the budget is ≥ 0.
    static func saleProposals(
        budget: Double,
        squad: [Player],
        core: Set<String>,
        myUserId: String,
        transfers: [Transfer],
        history: [String: [MVPoint]],
        now: Date
    ) -> [SaleProposal] {
        guard budget < 0 else { return [] }

        let lastBuy: [String: Transfer] = Dictionary(
            transfers.filter { $0.buyerId == myUserId }.map { ($0.playerId, $0) },
            uniquingKeysWith: { a, b in a.date > b.date ? a : b }
        )
        let weekAgo = now.addingTimeInterval(-7 * 86_400)

        func gain(_ p: Player) -> (Double, String) {
            if let g = p.gainSincePurchase, p.marketValue - g > 0 {
                return (g / (p.marketValue - g) * 100, "seit Kauf")
            }
            if let t = lastBuy[p.id], t.price > 0 {
                return ((p.marketValue / t.price - 1) * 100, "ggü. Kaufpreis")
            }
            if let h = history[p.id], let then = marketValue(in: h, at: weekAgo), then > 0 {
                return ((p.marketValue / then - 1) * 100, "7 Tage")
            }
            return (0, "unbekannt")
        }

        // Rank: weak (low Ø points) and high gain first; core players only as last resort.
        let byPoints = squad.sorted { $0.averagePoints < $1.averagePoints }.map(\.id)
        let byGain = squad.sorted { gain($0).0 > gain($1).0 }.map(\.id)
        func rank(_ p: Player) -> Int {
            (byPoints.firstIndex(of: p.id) ?? 0) + (byGain.firstIndex(of: p.id) ?? 0)
        }
        let ordered = squad.filter { !core.contains($0.id) }.sorted { rank($0) < rank($1) }
            + squad.filter { core.contains($0.id) }.sorted { rank($0) < rank($1) }

        var result: [SaleProposal] = []
        var balance = budget
        // Remaining players per position – never go below the minimum line-up.
        var perPosition = Dictionary(grouping: squad, by: \.position).mapValues(\.count)
        for p in ordered where balance < 0 {
            let minimum = AutoRules.minPerPosition[p.position] ?? 0
            guard perPosition[p.position, default: 0] > minimum else { continue }
            perPosition[p.position, default: 0] -= 1
            let proceeds = p.marketValue * AutoRules.kickbaseSaleFactor
            let g = gain(p)
            result.append(.init(player: p, expectedProceeds: proceeds, gainPct: g.0, gainBasis: g.1))
            balance += proceeds
        }
        return result
    }
}

// MARK: - Injury warning
// Same as injury_alerts in planner.py. Kickbase updates market values at 22:00; an
// injured player usually loses value from the next update on, so selling before 22:00
// still brings today's market value (100 % on a sale to Kickbase).

struct InjuryAlert: Identifiable, Hashable {
    static let injuredStatus = 1 // `st` 1 = verletzt

    let player: Player
    let proceeds: Double
    let sellable: Bool
    /// Why a sale is not possible, otherwise "".
    let reason: String
    /// Among the best 11 by Ø points.
    let inCore: Bool
    var id: String { player.id }

    /// Own players newly reported injured since the last check (`knownInjured`).
    static func alerts(squad: [Player], knownInjured: Set<String>) -> [InjuryAlert] {
        let byAvg = squad.sorted { $0.averagePoints > $1.averagePoints }
        let core = AutoRules.coreEleven(squad)
        var perPosition = Dictionary(grouping: squad, by: \.position).mapValues(\.count)
        return byAvg.filter { $0.status == injuredStatus && !knownInjured.contains($0.id) }.map { p in
            let minimum = AutoRules.minPerPosition[p.position] ?? 0
            let sellable = perPosition[p.position, default: 0] > minimum
            // Two injured players of one position must not both be sold below the minimum.
            if sellable { perPosition[p.position, default: 0] -= 1 }
            return InjuryAlert(
                player: p, proceeds: p.marketValue * AutoRules.kickbaseSaleFactor, sellable: sellable,
                reason: sellable ? "" : "Mindestbesetzung (\(minimum) \(p.positionName))",
                inCore: core.contains(p.id)
            )
        }
    }

    static func injuredIds(_ squad: [Player]) -> Set<String> {
        Set(squad.filter { $0.status == injuredStatus }.map(\.id))
    }
}

// MARK: - Points forecast
// Same as forecast_points in planner.py. Transparent rule of thumb: half season average,
// half form of the last 4 matchdays, scaled by how often the player played (half recent
// appearances, half season starting-XI rate), the opponent's table position and home advantage.

/// Points history: `ap` and `ph` (last 5 matchdays, NEWEST first; nil = not played).
/// `smc` starts / `smdc` matchdays so far only come from /players/{id}, not from /lineup.
struct PlayerForm: Hashable, Sendable {
    let playerId: String
    let averagePoints: Double
    let recent: [Double?]
    let starts: Int?
    let matchdays: Int?
    /// `g` season goals (only /players/{id}).
    let goals: Double?

    init(json j: JSONObject, playerId: String? = nil) {
        self.playerId = playerId ?? J.str(j["i"]) ?? ""
        averagePoints = J.dbl(j["ap"]) ?? 0
        recent = J.arr(j["ph"]).map { J.bool($0["hp"]) ? (J.dbl($0["p"]) ?? 0) : nil }
        starts = J.int(j["smc"])
        matchdays = J.int(j["smdc"])
        goals = J.dbl(j["g"])
    }

    /// Share of this season's matchdays in the starting XI (nil if unknown).
    var startRate: Double? {
        guard let starts, let matchdays, matchdays > 0 else { return nil }
        return min(1, Double(starts) / Double(matchdays))
    }
}

enum ForecastRules {
    static let formWindow = 4
    static let opponentSpread = 0.20
    static let homeFactor = 1.05
    static let awayFactor = 0.95
    static let strickenFactor = 0.5
    static let leagueSize = 18
    /// Upgrade buys: forecast must beat the weakest starter of the same position by this much.
    static let upgradeMinGain = 20.0
}

struct Fixture: Hashable { let opponentId: String; let home: Bool }

enum PointsForecast {
    /// Expected points of `player` on the next matchday (0 if he cannot play).
    static func points(_ player: Player, form: PlayerForm?, fixture: Fixture?, tablePlace: [String: Int]) -> Double {
        guard let fixture else { return 0 }
        let statusFactor: Double
        switch player.status {
        case 0: statusFactor = 1
        case 2: statusFactor = ForecastRules.strickenFactor
        default: return 0
        }
        let avg = (form?.averagePoints ?? 0) > 0 ? form!.averagePoints : player.averagePoints
        var recent = form?.recent ?? []
        // ph[0] = current matchday; "not played" there usually means "not yet played".
        if let first = recent.first, first == nil { recent.removeFirst() }
        let window = Array(recent.prefix(ForecastRules.formWindow))
        let played = window.compactMap { $0 }
        var share: Double, base: Double
        if window.isEmpty {
            share = 1; base = avg
        } else {
            share = Double(played.count) / Double(window.count)
            // No recent games: the low share already says so – keep the season average as base
            // (otherwise e.g. a starter back from injury would always be forecast 0).
            base = played.isEmpty ? avg : 0.5 * avg + 0.5 * played.reduce(0, +) / Double(played.count)
        }
        if let rate = form?.startRate { share = window.isEmpty ? rate : 0.5 * share + 0.5 * rate }
        let mid = Double(ForecastRules.leagueSize + 1) / 2
        let opponent = tablePlace[fixture.opponentId].map {
            1 + ForecastRules.opponentSpread * (Double($0) - mid) / (Double(ForecastRules.leagueSize) - mid)
        } ?? 1
        let venue = fixture.home ? ForecastRules.homeFactor : ForecastRules.awayFactor
        return max(0, base * share * opponent * venue * statusFactor)
    }
}

struct UpgradeProposal: Identifiable, Hashable {
    let player: Player
    let bid: Double
    let forecast: Double
    /// Starter being replaced – or, for a free starting slot, the bench player who would
    /// fill it otherwise (nil: nobody, the slot stays empty).
    let replaces: Player?
    let replacesForecast: Double
    /// Fills a free slot of an incomplete starting eleven instead of replacing a starter.
    let fillsGap: Bool
    let afterDeadline: Bool
    var gain: Double { forecast - replacesForecast }
    var id: String { player.id }
    var replacesName: String {
        guard let r = replaces else { return "leerem Startelf-Platz" }
        return fillsGap ? "Bankspieler \(r.fullName)" : r.fullName
    }

    /// Market players that clearly beat my weakest starter of the same position, or fill a free
    /// slot of an incomplete starting eleven better than my best bench player (sporting buys).
    /// Same budget rules as the trading buys. Read-only. Same as upgrade_proposals in planner.py.
    static func proposals(plan: AutoPlan, squad: [Player], market: [Player], myUserId: String,
                          forecasts: [String: Double], now: Date = Date()) -> [UpgradeProposal] {
        let starters = squad.filter { $0.lineupSlot != nil }
        let bench = squad.filter { $0.lineupSlot == nil }
        var counts = Dictionary(grouping: starters, by: \.position).mapValues(\.count)
        var freeSlots = max(0, AutoRules.keepCore - starters.count)
        let taken = Set(plan.buys.map(\.player.id))
        var globalRemaining = plan.globalLimit - plan.totalBids
        var squadCount = squad.count + plan.buys.count
        var perClub = Dictionary(grouping: squad + plan.buys.map(\.player), by: \.teamId).mapValues(\.count)
        func fc(_ p: Player) -> Double { forecasts[p.id] ?? 0 }
        // Best bench player that could take a free slot anyway (any position that fits a formation).
        let filler = freeSlots > 0
            ? bench.filter { AutoRules.canAdd($0.position, to: counts) }.max { fc($0) < fc($1) }
            : nil

        var candidates: [(gain: Double, player: Player, replaces: Player?, gap: Bool)] = []
        for p in market {
            guard !taken.contains(p.id), p.myOfferPrice == nil, p.sellerUserId != myUserId, p.isFit,
                  let ends = p.expiresAt, AutoRules.berlin.isDate(ends, inSameDayAs: now) else { continue }
            var best: (gain: Double, replaces: Player?, gap: Bool)? = nil
            if let weakest = starters.filter({ $0.position == p.position }).min(by: { fc($0) < fc($1) }) {
                best = (fc(p) - fc(weakest), weakest, false)
            }
            if freeSlots > 0, AutoRules.canAdd(p.position, to: counts) {
                let gain = fc(p) - (filler.map(fc) ?? 0)
                if best == nil || gain > best!.gain { best = (gain, filler, true) }
            }
            if let best, best.gain >= ForecastRules.upgradeMinGain {
                candidates.append((best.gain, p, best.replaces, best.gap))
            }
        }
        var result: [UpgradeProposal] = []
        var replaced = Set<String>()
        for c in candidates.sorted(by: { $0.gain > $1.gain }) {
            let p = c.player
            if c.gap {
                guard freeSlots > 0, AutoRules.canAdd(p.position, to: counts) else { continue }
            } else if let r = c.replaces, replaced.contains(r.id) {
                continue
            }
            let bid = plan.recommendedBid(for: p)
            let afterDeadline = (p.expiresAt ?? .distantFuture) > plan.deadline
            guard squadCount < AutoRules.maxSquadSize, perClub[p.teamId, default: 0] < AutoRules.maxPerClub,
                  bid <= globalRemaining else { continue }
            result.append(.init(player: p, bid: bid, forecast: fc(p), replaces: c.replaces,
                                replacesForecast: c.replaces.map(fc) ?? 0, fillsGap: c.gap,
                                afterDeadline: afterDeadline))
            if c.gap {
                freeSlots -= 1
                counts[p.position, default: 0] += 1
            } else if let r = c.replaces {
                replaced.insert(r.id)
            }
            squadCount += 1
            perClub[p.teamId, default: 0] += 1
            globalRemaining -= bid
        }
        return result
    }
}

// MARK: - Sell signals: injured / doubtful players and falling market value
// Same as trend_sales in planner.py.
// 1. Injured (`st` 1) or doubtful (`st` 2) players: always, immediately, also in the best 11.
//    Not sellable if the minimum per position would be broken (still listed, with reason).
// 2. Players outside the best 11 whose market value has fallen two days in a row and is
//    clearly below its recent peak.

enum TrendSaleRules {
    static let fallingDays = 2
    static let peakLookbackDays = 14
    static let minDropPct = 3.0
    /// `st` values that trigger a sell signal right away: 1 verletzt, 2 angeschlagen.
    static let statusSignals: [Int] = [1, 2]
}

struct TrendSale: Identifiable, Hashable {
    enum Kind: String, Hashable { case injured = "verletzt", doubtful = "angeschlagen", falling = "abwaertstrend" }

    let player: Player
    let kind: Kind
    let proceeds: Double
    let dropPct: Double
    let peak: Double?
    let peakDate: Date?
    let sellable: Bool
    /// Why a sale is not possible, otherwise "".
    let reason: String
    var id: String { player.id }
    /// Current market value (= proceeds on a sale to Kickbase).
    var value: Double { player.marketValue }
    /// Gain or loss since purchase (`mvgl`), nil if Kickbase does not say.
    var profit: Double? { player.gainSincePurchase }

    static func signals(squad: [Player], history: [String: [MVPoint]], now: Date = Date()) -> [TrendSale] {
        let byAvg = squad.sorted { $0.averagePoints > $1.averagePoints }
        let core = AutoRules.coreEleven(squad)
        var perPosition = Dictionary(grouping: squad, by: \.position).mapValues(\.count)
        var result: [TrendSale] = []
        // 1. Status signals (injured first, then doubtful; weakest Ø first within a status).
        for st in TrendSaleRules.statusSignals {
            for p in byAvg.reversed() where p.status == st && !p.onMarket {
                let minimum = AutoRules.minPerPosition[p.position] ?? 0
                let sellable = perPosition[p.position, default: 0] > minimum
                result.append(.init(player: p, kind: st == 1 ? .injured : .doubtful,
                                    proceeds: p.marketValue * AutoRules.kickbaseSaleFactor,
                                    dropPct: 0, peak: nil, peakDate: nil, sellable: sellable,
                                    reason: sellable ? "" : "Mindestbesetzung (\(minimum) \(p.positionName))"))
                if sellable { perPosition[p.position, default: 0] -= 1 }
            }
        }
        // 2. Falling market value.
        var falling: [TrendSale] = []
        let flagged = Set(result.map(\.id))
        for p in squad where !core.contains(p.id) && !p.onMarket && !flagged.contains(p.id) {
            guard perPosition[p.position, default: 0] > (AutoRules.minPerPosition[p.position] ?? 0) else { continue }
            let h = historyWithCurrent(history[p.id] ?? [], current: p.marketValue, now: now)
            let n = TrendSaleRules.fallingDays
            guard h.count >= n + 2 else { continue }
            let tail = h.suffix(n + 1).map(\.value)
            guard zip(tail, tail.dropFirst()).allSatisfy({ $1 < $0 }) else { continue }
            let window = h.suffix(TrendSaleRules.peakLookbackDays)
            guard let peak = window.max(by: { $0.value < $1.value }), peak.value > 0, let last = h.last else { continue }
            let drop = (1 - last.value / peak.value) * 100
            guard drop >= TrendSaleRules.minDropPct else { continue }
            falling.append(.init(player: p, kind: .falling, proceeds: p.marketValue * AutoRules.kickbaseSaleFactor,
                                 dropPct: drop, peak: peak.value, peakDate: peak.date, sellable: true, reason: ""))
            perPosition[p.position, default: 0] -= 1
        }
        return result + falling.sorted { $0.dropPct > $1.dropPct }
    }
}

// MARK: - Achievement bonuses
// Same as player_bonuses in planner.py. Kickbase help "Welche Erfolge gibt es" (Nov. 2026):
// bonus cash for a transfer profit (bought and sold again via the market, drafted players do
// not count) and for a single player's points on a matchday. Only the highest tier counts here
// (conservative: whether tiers add up is not documented).

enum Bonuses {
    static let transfer: [(Double, Double)] = [(3_000_000, 250_000), (5_000_000, 500_000), (10_000_000, 1_000_000), (25_000_000, 2_000_000)]
    static let points: [(Double, Double)] = [(200, 100_000), (300, 500_000), (400, 1_000_000), (500, 2_000_000)]
    /// A tier counts as "in reach" when this much profit is still missing.
    static let reach = 1_500_000.0

    private static func tier(_ value: Double, _ tiers: [(Double, Double)]) -> Double {
        tiers.filter { value >= $0.0 }.map(\.1).max() ?? 0
    }
    static func transferBonus(_ profit: Double) -> Double { tier(profit, transfer) }
    static func pointBonus(_ points: Double) -> Double { tier(points, Bonuses.points) }
    /// (missing profit, bonus) of the next tier not reached yet, nil above the top tier.
    static func nextTransferBonus(_ profit: Double) -> (gap: Double, bonus: Double)? {
        transfer.first { profit < $0.0 }.map { ($0.0 - profit, $0.1) }
    }
    /// Average point bonus per matchday over the last completed matchdays (not played = 0).
    static func expectedPointBonus(_ form: PlayerForm?) -> Double {
        var recent = form?.recent ?? []
        if let first = recent.first, first == nil { recent.removeFirst() }  // ph[0] = current matchday
        let window = recent.prefix(ForecastRules.formWindow)
        guard !window.isEmpty else { return 0 }
        return window.map { pointBonus($0 ?? 0) }.reduce(0, +) / Double(window.count)
    }
}

struct PlayerBonus: Identifiable, Hashable {
    let player: Player
    let mine: Bool
    /// Market value − own purchase price (nil: not bought on the market).
    let profit: Double?
    /// Bonus if sold now (100 % MV to Kickbase).
    let onSale: Double
    let nextGap: Double?
    let nextBonus: Double?
    /// Ø € per matchday from single-player points.
    let expectedPointsBonus: Double
    var id: String { player.id }

    var inReach: Bool { (nextGap ?? .infinity) <= Bonuses.reach }
    var interesting: Bool { onSale > 0 || inReach || expectedPointsBonus > 0 }

    /// Squad (transfer profit + points) and market players (points only).
    static func list(squad: [Player], market: [Player], myUserId: String, transfers: [Transfer],
                     forms: [String: PlayerForm]) -> [PlayerBonus] {
        let lastBuy: [String: Transfer] = Dictionary(
            transfers.filter { $0.buyerId == myUserId }.map { ($0.playerId, $0) },
            uniquingKeysWith: { a, b in a.date > b.date ? a : b }
        )
        var result: [PlayerBonus] = squad.map { p in
            let profit = lastBuy[p.id].flatMap { $0.price > 0 ? p.marketValue * AutoRules.kickbaseSaleFactor - $0.price : nil }
            let next = profit.flatMap(Bonuses.nextTransferBonus)
            return PlayerBonus(player: p, mine: true, profit: profit, onSale: profit.map(Bonuses.transferBonus) ?? 0,
                               nextGap: next?.gap, nextBonus: next?.bonus,
                               expectedPointsBonus: Bonuses.expectedPointBonus(forms[p.id]))
        }
        let owned = Set(squad.map(\.id))
        for p in market where !owned.contains(p.id) {
            let e = Bonuses.expectedPointBonus(forms[p.id])
            if e > 0 {
                result.append(PlayerBonus(player: p, mine: false, profit: nil, onSale: 0, nextGap: nil, nextBonus: nil,
                                          expectedPointsBonus: e))
            }
        }
        return result.filter(\.interesting).sorted {
            if $0.mine != $1.mine { return $0.mine }
            let a = $0.onSale + $0.expectedPointsBonus, b = $1.onSale + $1.expectedPointsBonus
            if a != b { return a > b }
            return ($0.nextGap ?? .infinity) < ($1.nextGap ?? .infinity)
        }
    }
}
