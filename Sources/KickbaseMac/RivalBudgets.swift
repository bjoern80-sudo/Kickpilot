import Foundation

/// Estimated budgets of the other managers (same logic as `budgets.py` in HA).
/// Kickbase hides other budgets. After a reset everybody starts with the same budget (the anchor):
/// budget = start + sales − purchases since the anchor + daily bonus + rest of the bonuses
/// (taken from our own account, scaled by points since the anchor).
struct BudgetAnchor: Codable, Equatable {
    let at: Date
    let start: Double
    let points: [String: Double]  // manager id → season points at the anchor
}

struct RivalBudget: Identifiable {
    let id: String
    let name: String
    let placement: Int
    let budget: Double
    let bonus: Double
    let bought: Double
    let sold: Double
    let transfers: Int
    let maxBid: Double  // budget + room down to the minus limit
    let isMe: Bool
}

enum RivalBudgets {
    static let dailyBonus = 100_000.0  // € per day for opening the app (user, 14.12.2026)

    /// Daily bonuses after the anchor day (the reset day's bonus is in the start budget).
    static func bonusDays(from anchor: Date, to now: Date) -> Int {
        let cal = AutoRules.berlin
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: anchor), to: cal.startOfDay(for: now)).day ?? 0
        return max(days, 0)
    }

    static func estimate(
        anchor: BudgetAnchor,
        entries: [String: [ManagerTransferEntry]],
        managers: [Manager],
        myId: String,
        myBudget: Double,
        days: Int
    ) -> [RivalBudget] {
        func net(_ uid: String) -> (bought: Double, sold: Double, count: Int) {
            let own = (entries[uid] ?? []).filter { $0.date >= anchor.at }
            return (own.filter(\.isBuy).reduce(0) { $0 + $1.price },
                    own.filter { !$0.isBuy }.reduce(0) { $0 + $1.price }, own.count)
        }
        func pointsSince(_ m: Manager) -> Double { max(m.seasonPoints - (anchor.points[m.id] ?? m.seasonPoints), 0) }

        let daily = dailyBonus * Double(days)
        let mine = net(myId)
        let rest = myBudget - (anchor.start + mine.sold - mine.bought + daily)
        let myPoints = managers.first { $0.id == myId }.map(pointsSince) ?? 0

        return managers.map { m in
            let n = net(m.id)
            let bonus = m.id == myId
                ? myBudget - anchor.start - n.sold + n.bought
                : daily + rest * (myPoints > 0 ? pointsSince(m) / myPoints : 1)
            let budget = anchor.start + n.sold - n.bought + bonus
            return RivalBudget(
                id: m.id, name: m.name, placement: m.placement, budget: budget, bonus: bonus,
                bought: n.bought, sold: n.sold, transfers: n.count,
                maxBid: budget + m.teamValue * AutoRules.maxDebtShareOfTeamValue, isMe: m.id == myId
            )
        }
        .sorted { $0.budget > $1.budget }
    }
}
