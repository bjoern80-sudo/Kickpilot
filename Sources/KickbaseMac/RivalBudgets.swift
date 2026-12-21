import Foundation

/// Estimated budgets of the other managers (same logic as `budgets.py` in HA).
/// Kickbase hides other budgets. After a reset everybody starts with the same budget (the anchor):
/// budget = start + sales − purchases since the anchor + bonuses, derived per manager from his own data:
/// daily login bonus, 1.000 € per matchday point, matchday achievements (win, 1.000/1.500/2.000 points,
/// best single player 200+ – highest tier only) and transfer profit achievements (3/5/10/25 Mio.).
/// Not derivable: MVP, Tormaschine, team value tiers, admin bonuses. Our own real budget shows how far
/// the model is off (`deviation`).
struct BudgetAnchor: Codable, Equatable {
    let at: Date
    let start: Double
    let points: [String: Double]  // manager id → season points at the anchor
}

/// A finished matchday after the anchor, recorded from the ranking (`mdp`, `lp`).
struct MatchdayRecord: Codable, Equatable {
    let day: Int
    let points: [String: Double]      // manager id → matchday points
    let bestPlayer: [String: Double]  // manager id → best single player points in his lineup
}

struct RivalBudget: Identifiable {
    let id: String
    let name: String
    let placement: Int
    let budget: Double
    /// Sum of the parts below (real value for us).
    let bonus: Double
    let daily: Double
    let pointMoney: Double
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
    static let pointMoney = 1_000.0    // € per matchday point (own account 21.12.2026: +2,41 Mio. at 1.210 points)
    static let matchdayWin = 1_000_000.0
    static let teamPointBonuses: [(Double, Double)] = [(1000, 250_000), (1500, 500_000), (2000, 1_000_000)]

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
        return team + win + Bonuses.pointBonus(r.bestPlayer[managerId] ?? 0)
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
        let daily = dailyBonus * Double(days)
        return managers.map { m in
            let own = (entries[m.id] ?? []).filter { $0.date >= anchor.at }
            let bought = own.filter(\.isBuy).reduce(0) { $0 + $1.price }
            let sold = own.filter { !$0.isBuy }.reduce(0) { $0 + $1.price }
            let points = max(m.seasonPoints - (anchor.points[m.id] ?? m.seasonPoints), 0)
            let money = pointMoney * points
            let md = records.reduce(0) { $0 + matchdayBonus($1, managerId: m.id) }
            let tb = transferBonuses(own)
            let modelled = daily + money + md + tb
            let isMe = m.id == myId
            let bonus = isMe ? myBudget - anchor.start - sold + bought : modelled
            let budget = anchor.start + sold - bought + bonus
            return RivalBudget(
                id: m.id, name: m.name, placement: m.placement, budget: budget, bonus: bonus,
                daily: daily, pointMoney: money, matchdayBonus: md, transferBonus: tb,
                bought: bought, sold: sold, transfers: own.count,
                maxBid: budget + m.teamValue * AutoRules.maxDebtShareOfTeamValue, isMe: isMe,
                deviation: isMe ? bonus - modelled : nil
            )
        }
        .sorted { $0.budget > $1.budget }
    }
}
