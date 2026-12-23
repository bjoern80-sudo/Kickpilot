import Foundation

/// Estimated budgets of the other managers (same logic as `budgets.py` in HA).
/// Kickbase hides other budgets. After a reset everybody starts with the same budget (the anchor):
/// budget = start + sales − purchases since the anchor + bonuses, derived per manager from his own data:
/// daily login bonus, matchday achievements (win, 500/1.000/1.500/2.000 points, best single player
/// 200/300/400/500 – highest tier only –, MVP, Tormaschine from season goals before/after the matchday),
/// transfer profit achievements (3/5/10/25 Mio.) and Transfer King bronze (50 transfers per season).
/// Not derivable or already paid before a soft reset: team value / season point tiers, first deal,
/// profile achievements, admin bonuses. Our own real budget shows how far the model is off (`deviation`).
struct BudgetAnchor: Codable, Equatable {
    let at: Date
    let start: Double
    let points: [String: Double]  // manager id → season points at the anchor
    /// Manager id → season transfers at the anchor (nil for anchors set before 21.12.2026).
    var transfers: [String: Int]? = nil
    /// Manager id → team value right after the reset. Kickbase fills every new team up to the same capital
    /// (21.12.2026: 99.123.773 € team + 876.227 € extra = 100 Mio. + 50 Mio.), so start budgets differ.
    var teamValues: [String: Double]? = nil

    func start(of managerId: String, myId: String) -> Double {
        guard let tv = teamValues, let mine = tv[myId], let his = tv[managerId] else { return start }
        return start + mine - his
    }
}

/// A finished matchday after the anchor, recorded from the ranking (`mdp`, `lp`).
struct MatchdayRecord: Codable, Equatable {
    let day: Int
    let points: [String: Double]      // manager id → matchday points
    let bestPlayer: [String: Double]  // manager id → best single player points in his lineup
    /// Manager id → goals of his lineup (nil/empty: no goal baseline, Tormaschine unknown).
    var goals: [String: Double]? = nil
}

struct RivalBudget: Identifiable {
    let id: String
    let name: String
    let placement: Int
    let budget: Double
    /// Sum of the parts below (real value for us).
    let bonus: Double
    let daily: Double
    let matchdayBonus: Double
    let transferBonus: Double
    let bought: Double
    let sold: Double
    let transfers: Int
    let maxBid: Double  // budget + room down to the minus limit
    let isMe: Bool
    /// Us only: real − modelled bonuses.
    let deviation: Double?
}

enum RivalBudgets {
    static let dailyBonus = 100_000.0  // € per day for opening the app (user, 14.12.2026)
    static let dailyRamp = 10  // after a reset: day 1 10.000 €, day 2 20.000 € … from day 10 100.000 € (user, 23.12.2026)

    /// Login bonus summed over `days` days since the reset, with the ramp-up.
    static func dailyBonusTotal(_ days: Int) -> Double {
        let ramp = Double(min(days, dailyRamp))
        return dailyBonus / Double(dailyRamp) * ramp * (ramp + 1) / 2 + dailyBonus * Double(max(days - dailyRamp, 0))
    }
    static let matchdayWin = 1_000_000.0
    static let mvpBonus = 1_000_000.0
    static let goalMachine = 250_000.0
    /// Kickbase help (Gold 500.000 €); bronze 500 points from the API catalog (kickbasekumpel).
    static let teamPointBonuses: [(Double, Double)] = [(500, 100_000), (1000, 250_000), (1500, 500_000), (2000, 1_000_000)]
    /// Transfers (buys + sales) in a season.
    static let transferKing = (count: 50, bonus: 250_000.0)

    /// 1 July of the Bundesliga season `date` belongs to (UTC).
    static func seasonStart(_ date: Date) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month], from: date)
        let year = (c.month ?? 1) >= 7 ? c.year! : c.year! - 1
        return cal.date(from: DateComponents(year: year, month: 7, day: 1))!
    }

    static func transferKingBonus(atAnchor: Int, sinceAnchor: Int) -> Double {
        atAnchor < transferKing.count && transferKing.count <= atAnchor + sinceAnchor ? transferKing.bonus : 0
    }

    /// Daily bonuses after the anchor day (the reset day's bonus is in the start budget).
    static func bonusDays(from anchor: Date, to now: Date) -> Int {
        let cal = AutoRules.berlin
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: anchor), to: cal.startOfDay(for: now)).day ?? 0
        return max(days, 0)
    }

    /// Matchday whose ranking can be recorded now: all its matches finished, it started after the
    /// anchor, and the next matchday has not kicked off yet.
    static func recordWindow(_ matchdays: [Matchday], anchorAt: Date, now: Date) -> Int? {
        let done = matchdays.filter { !$0.matches.isEmpty && $0.matches.allSatisfy { $0.status == 2 } }
        guard let last = done.max(by: { $0.day < $1.day }),
              let first = last.matches.map(\.kickoff).min(), first >= anchorAt else { return nil }
        let later = matchdays.filter { $0.day > last.day }.flatMap(\.matches)
        guard !later.contains(where: { $0.kickoff <= now || $0.status != 0 }) else { return nil }
        return last.day
    }

    static func matchdayBonus(_ r: MatchdayRecord, managerId: String) -> Double {
        let pts = r.points[managerId] ?? 0
        let best = r.points.values.max() ?? 0
        let team = teamPointBonuses.filter { pts >= $0.0 }.map(\.1).max() ?? 0
        let win = pts > 0 && pts >= best ? matchdayWin : 0
        let player = r.bestPlayer[managerId] ?? 0
        let mvp = player > 0 && player >= (r.bestPlayer.values.max() ?? 0) ? mvpBonus : 0
        let goals = r.goals?[managerId] ?? 0
        let machine = goals > 0 && goals >= (r.goals?.values.max() ?? 0) ? goalMachine : 0
        return team + win + Bonuses.pointBonus(player) + mvp + machine
    }

    /// Profit achievements: each sale against the latest earlier buy of the same player.
    static func transferBonuses(_ entries: [ManagerTransferEntry]) -> Double {
        var total = 0.0
        var lastBuy: [String: Double] = [:]
        for e in entries.sorted(by: { $0.date < $1.date }) {
            if e.isBuy {
                lastBuy[e.playerId] = e.price
            } else if let price = lastBuy.removeValue(forKey: e.playerId) {
                total += Bonuses.transferBonus(e.price - price)
            }
        }
        return total
    }

    static func estimate(
        anchor: BudgetAnchor,
        entries: [String: [ManagerTransferEntry]],
        managers: [Manager],
        myId: String,
        myBudget: Double,
        days: Int,
        records: [MatchdayRecord] = []
    ) -> [RivalBudget] {
        let daily = dailyBonusTotal(days)
        return managers.map { m in
            let own = (entries[m.id] ?? []).filter { $0.date >= anchor.at }
            let bought = own.filter(\.isBuy).reduce(0) { $0 + $1.price }
            let sold = own.filter { !$0.isBuy }.reduce(0) { $0 + $1.price }
            let md = records.reduce(0) { $0 + matchdayBonus($1, managerId: m.id) }
            var tb = transferBonuses(own)
            if let before = anchor.transfers?[m.id] { tb += transferKingBonus(atAnchor: before, sinceAnchor: own.count) }
            let modelled = daily + md + tb
            let isMe = m.id == myId
            let start = anchor.start(of: m.id, myId: myId)
            let bonus = isMe ? myBudget - start - sold + bought : modelled
            let budget = start + sold - bought + bonus
            return RivalBudget(
                id: m.id, name: m.name, placement: m.placement, budget: budget, bonus: bonus,
                daily: daily, matchdayBonus: md, transferBonus: tb,
                bought: bought, sold: sold, transfers: own.count,
                maxBid: budget + m.teamValue * AutoRules.maxDebtShareOfTeamValue, isMe: isMe,
                deviation: isMe ? bonus - modelled : nil
            )
        }
        .sorted { $0.budget > $1.budget }
    }
}
