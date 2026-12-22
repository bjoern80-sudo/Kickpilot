import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var isLoggedIn = false
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var userName = ""
    @Published var myUserId = ""

    @Published var leagues: [League] = []
    @Published var selectedLeagueId: String? {
        didSet {
            if oldValue != selectedLeagueId, isLoggedIn {
                Task { await refreshAll() }
            }
        }
    }

    @Published var budget: Double = 0
    @Published var squad: [Player] = [] {
        didSet {
            updateInjuries()
            // Injured/doubtful players get a sell signal right away, without waiting for the plan.
            trendSales = TrendSale.signals(squad: squad, history: mvHistory)
        }
    }
    /// Own players newly reported injured – shown in the team view until sold or dismissed.
    @Published var injuryAlerts: [InjuryAlert] = []
    /// Points forecast for the next matchday (player id → points), sporting buys and sell signals.
    @Published var forecasts: [String: Double] = [:]
    @Published var forecastMatchday: Int?
    @Published var upgrades: [UpgradeProposal] = []
    @Published var trendSales: [TrendSale] = []
    @Published var bonuses: [PlayerBonus] = []
    /// /players/{id} details (squad + market, for `ap`, `ph`, `smc`/`smdc`), cached 6 h.
    private var playerForms: [String: (PlayerForm, Date)] = [:]
    @Published var market: [Player] = []
    @Published var managers: [Manager] = []
    @Published var teams: [String: Team] = [:]
    /// Season schedule (kick-off times) for the lineup guard.
    @Published var matchdays: [Matchday] = []
    @Published var managerSquads: [String: [Player]] = [:]
    @Published var lastUpdate: Date?
    @Published var budgetAnchor: BudgetAnchor?
    @Published var rivalBudgets: [RivalBudget] = []
    @Published var rivalBudgetsAt: Date?

    // Transfers of all managers (see loadTransfers)
    @Published var transfers: [Transfer] = []
    @Published var transfersLoading = false
    @Published var transfersLoadedAt: Date?
    @Published var transfersHaveMore = false
    /// Player details fetched for transfer rows (current market value, detail view).
    @Published var playerInfo: [String: Player] = [:]
    private var transferEntries: [String: [ManagerTransferEntry]] = [:]
    private var transferNextStart: [String: Int] = [:]
    private var playerInfoFailed: Set<String> = []
    private static let transferPageSize = 25

    // Transfer automation (proposals only – execution needs confirmation in the UI)
    @Published var autoPlan: AutoPlan?
    @Published var bidderProfiles: [BidderProfile] = []
    @Published var autoLoading = false
    @Published var autoStatus = ""
    /// Market value histories (365 days) per player, cached per session.
    @Published private(set) var mvHistory: [String: [MVPoint]] = [:]
    /// Budget negative and Friday 20:30 deadline close.
    @Published var deadlineAlert = false
    @Published var autoRefreshEnabled = false {
        didSet { if autoRefreshEnabled != oldValue { restartAutoLoop() } }
    }
    private var autoLoop: Task<Void, Never>?
    private var deadlineWatch: Task<Void, Never>?

    private var api: KickbaseAPI?
    private let emailKey = "kickbaseEmail"
    private let leagueKey = "selectedLeague"

    var currentLeague: League? { leagues.first { $0.id == selectedLeagueId } }
    var savedEmail: String { UserDefaults.standard.string(forKey: emailKey) ?? "" }

    // MARK: - Login

    func tryAutoLogin() async {
        guard !isLoggedIn else { return }
        let email = savedEmail
        guard !email.isEmpty, let pw = Keychain.load(account: email) else { return }
        await login(email: email, password: pw, remember: true)
    }

    func login(email: String, password: String, remember: Bool) async {
        isLoading = true
        errorMessage = nil
        let client = KickbaseAPI(email: email, password: password)
        do {
            try await client.login()
            userName = await client.userName
            myUserId = await client.userId
            let ls = try await client.leagues()
            api = client
            leagues = ls
            let saved = UserDefaults.standard.string(forKey: leagueKey)
            selectedLeagueId = ls.first(where: { $0.id == saved })?.id ?? ls.first?.id
            UserDefaults.standard.set(email, forKey: emailKey)
            if remember {
                Keychain.save(account: email, password: password)
            } else {
                Keychain.delete(account: email)
            }
            isLoggedIn = true
            isLoading = false
            await refreshAll()
            startDeadlineWatch()
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    func logout() {
        autoRefreshEnabled = false
        deadlineWatch?.cancel()
        deadlineAlert = false
        let email = savedEmail
        if !email.isEmpty { Keychain.delete(account: email) }
        isLoggedIn = false
        api = nil
        leagues = []
        selectedLeagueId = nil
        squad = []
        market = []
        managers = []
        managerSquads = [:]
        budget = 0
        budgetAnchor = nil
        rivalBudgets = []
        bonuses = []
        resetTransfers()
    }

    /// Lineup guard for the current matchday (read-only hints, never changes the lineup).
    var lineupCheck: LineupCheck? {
        matchdays.isEmpty ? nil : LineupCheck.check(squad: squad, matchday: Matchday.current(matchdays))
    }

    /// Compares the squad with the injured players seen last time (stored per league).
    /// First run: remembers current injuries without warning.
    private func updateInjuries() {
        guard !squad.isEmpty, let league = currentLeague else { return }
        let key = "knownInjured.\(league.id)"
        let current = InjuryAlert.injuredIds(squad)
        guard let stored = UserDefaults.standard.array(forKey: key) as? [String] else {
            UserDefaults.standard.set(Array(current), forKey: key)
            return
        }
        let fresh = InjuryAlert.alerts(squad: squad, knownInjured: Set(stored))
        if Set(stored) != current { UserDefaults.standard.set(Array(current), forKey: key) }
        // Refresh open alerts; drop players no longer injured or no longer in the squad.
        let all = InjuryAlert.alerts(squad: squad, knownInjured: [])
        injuryAlerts = injuryAlerts.compactMap { old in all.first { $0.player.id == old.player.id } }
        if !fresh.isEmpty {
            injuryAlerts += fresh.filter { f in !injuryAlerts.contains { $0.player.id == f.player.id } }
            NSApp.requestUserAttention(.criticalRequest)
        }
    }

    func dismissInjury(_ alert: InjuryAlert) {
        injuryAlerts.removeAll { $0.player.id == alert.player.id }
    }

    /// REAL transaction: sells a newly injured player to Kickbase (after confirmation in the UI).
    func sellInjured(_ alert: InjuryAlert) async -> String {
        let check = InjuryAlert.alerts(squad: squad, knownInjured: []).first { $0.player.id == alert.player.id }
        guard let check, check.sellable else {
            return "– \(alert.player.fullName): \(check?.reason ?? "nicht mehr als verletzt gemeldet"), nicht verkauft"
        }
        let log = await executeSales([SaleProposal(
            player: check.player, expectedProceeds: check.proceeds, gainPct: 0, gainBasis: ""
        )])
        dismissInjury(alert)
        return log.joined(separator: "\n")
    }

    // MARK: - Loading

    func refreshAll() async {
        guard let api, let league = currentLeague else { return }
        isLoading = true
        errorMessage = nil
        UserDefaults.standard.set(league.id, forKey: leagueKey)
        let reloadTransfers = transfersLoadedAt != nil
        resetTransfers()
        do {
            async let b = api.budget(league: league.id)
            async let s = api.squad(league: league.id)
            async let m = api.market(league: league.id)
            async let r = api.ranking(league: league.id)
            async let t = api.competitionTable(competitionId: league.competitionId)
            async let md = api.matchdays(competitionId: league.competitionId)
            budget = try await b
            squad = try await s
            market = try await m
            managers = try await r
            if let table = try? await t { teams = table }
            if let days = try? await md { matchdays = days }
            managerSquads = [:]
            lastUpdate = Date()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
        if reloadTransfers { await loadTransfers() }
        await refreshRivalBudgets()
    }

    // MARK: - Rival budgets (estimate since the last league reset)

    private var anchorKey: String { "budgetAnchor.\(currentLeague?.id ?? "")" }
    private var recordsKey: String { "budgetRecords.\(currentLeague?.id ?? "")" }
    private var goalsKey: String { "budgetGoals.\(currentLeague?.id ?? "")" }

    /// Reset moment: everybody starts with the same budget (our budget now).
    func setBudgetAnchor() async {
        let now = Date(), season = RivalBudgets.seasonStart(now)
        if transferEntries.isEmpty { await loadTransfers(pages: 4) }
        await loadAllManagerSquads()
        budgetAnchor = BudgetAnchor(
            at: now, start: budget,
            points: Dictionary(managers.map { ($0.id, $0.seasonPoints) }, uniquingKeysWith: { a, _ in a }),
            transfers: Dictionary(managers.map { m in
                (m.id, (transferEntries[m.id] ?? []).filter { $0.date >= season && $0.date < now }.count)
            }, uniquingKeysWith: { a, _ in a }),
            teamValues: managerSquads.mapValues { $0.reduce(0) { $0 + $1.marketValue } }
        )
        UserDefaults.standard.set(try? JSONEncoder().encode(budgetAnchor), forKey: anchorKey)
        UserDefaults.standard.removeObject(forKey: recordsKey)
        UserDefaults.standard.removeObject(forKey: goalsKey)
        await refreshRivalBudgets()
    }

    func refreshRivalBudgets() async {
        budgetAnchor = UserDefaults.standard.data(forKey: anchorKey)
            .flatMap { try? JSONDecoder().decode(BudgetAnchor.self, from: $0) }
        guard let api, let league = currentLeague, let anchor = budgetAnchor else {
            rivalBudgets = []
            return
        }
        var entries: [String: [ManagerTransferEntry]] = [:]
        for m in managers {
            var got: [ManagerTransferEntry] = []
            for page in 0..<8 {
                guard let items = try? await api.managerTransfers(league: league.id, userId: m.id, start: page * 25)
                else { break }
                got += items
                if items.count < 25 || (items.map(\.date).min() ?? .distantPast) < anchor.at { break }
            }
            entries[m.id] = got
        }
        var records = UserDefaults.standard.data(forKey: recordsKey)
            .flatMap { try? JSONDecoder().decode([MatchdayRecord].self, from: $0) } ?? []
        if let record = await recordMatchday(anchor: anchor) {
            records = records.filter { $0.day != record.day } + [record]
            UserDefaults.standard.set(try? JSONEncoder().encode(records), forKey: recordsKey)
        }
        await recordGoalBaseline()
        rivalBudgets = RivalBudgets.estimate(
            anchor: anchor, entries: entries, managers: managers, myId: myUserId, myBudget: budget,
            days: RivalBudgets.bonusDays(from: anchor.at, to: Date()), records: records
        )
        rivalBudgetsAt = Date()
    }

    /// After a finished matchday: matchday points and best single player per manager (same as HA).
    private func recordMatchday(anchor: BudgetAnchor) async -> MatchdayRecord? {
        guard let api, let league = currentLeague else { return nil }
        if matchdays.isEmpty, let days = try? await api.matchdays(competitionId: league.competitionId) { matchdays = days }
        guard let day = RivalBudgets.recordWindow(matchdays, anchorAt: anchor.at, now: Date()),
              managers.contains(where: { $0.matchDayPoints != 0 }) else { return nil }
        let ids = Set(managers.flatMap(\.lineupIds))
        let forms = await playerForms(ids, league: league.id)
        // ph[0] = this matchday (checked: own mdp = sum of ph[0] of the lineup)
        let points = forms.mapValues { ($0.recent.first ?? nil) ?? 0 }
        let base = goalBaselines()[String(day)] ?? [:]
        let goals: [String: Double] = forms.reduce(into: [:]) { out, kv in
            if let g = kv.value.goals, let b = base[kv.key] { out[kv.key] = g - b }
        }
        return MatchdayRecord(
            day: day,
            points: Dictionary(managers.map { ($0.id, $0.matchDayPoints) }, uniquingKeysWith: { a, _ in a }),
            bestPlayer: Dictionary(managers.map { m in (m.id, m.lineupIds.compactMap { points[$0] }.max() ?? 0) },
                                   uniquingKeysWith: { a, _ in a }),
            // Without a goal baseline the Tormaschine stays unknown.
            goals: base.isEmpty ? nil : Dictionary(managers.map { m in
                (m.id, m.lineupIds.compactMap { goals[$0] }.reduce(0, +))
            }, uniquingKeysWith: { a, _ in a })
        )
    }

    private func playerForms(_ ids: Set<String>, league: String) async -> [String: PlayerForm] {
        guard let api else { return [:] }
        var out: [String: PlayerForm] = [:]
        await withTaskGroup(of: (String, PlayerForm?).self) { group in
            for id in ids { group.addTask { (id, try? await api.playerForm(league: league, playerId: id)) } }
            for await (id, f) in group { if let f { out[id] = f } }
        }
        return out
    }

    private func goalBaselines() -> [String: [String: Double]] {
        UserDefaults.standard.data(forKey: goalsKey)
            .flatMap { try? JSONDecoder().decode([String: [String: Double]].self, from: $0) } ?? [:]
    }

    /// Season goals of every squad player shortly (≤ 30 h) before a matchday, for the Tormaschine.
    private func recordGoalBaseline() async {
        guard let league = currentLeague, let next = Matchday.current(matchdays),
              let first = next.matches.map(\.kickoff).min(),
              !next.matches.contains(where: \.started), first.timeIntervalSinceNow <= 30 * 3600 else { return }
        await loadAllManagerSquads()
        let ids = Set(managerSquads.values.flatMap { $0.map(\.id) } + squad.map(\.id))
        let goals = (await playerForms(ids, league: league.id)).compactMapValues(\.goals)
        var all = goalBaselines()
        all[String(next.day), default: [:]].merge(goals) { _, new in new }
        let keep = all.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }.suffix(2)
        UserDefaults.standard.set(try? JSONEncoder().encode(all.filter { keep.contains($0.key) }), forKey: goalsKey)
    }

    func refreshMarketAndBudget() async {
        guard let api, let league = currentLeague else { return }
        do {
            async let b = api.budget(league: league.id)
            async let m = api.market(league: league.id)
            budget = try await b
            market = try await m
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadManagerSquad(_ id: String) async {
        guard let api, let league = currentLeague else { return }
        do {
            managerSquads[id] = try await api.managerSquad(league: league.id, userId: id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Own squad with purchase price and gain: `/squad` has no `prc`, the manager squad
    /// endpoint (`/managers/{me}/squad`) has both `prc` and `mvgl`.
    var squadWithPurchase: [Player] {
        guard let mine = managerSquads[myUserId] else { return squad }
        let byId = Dictionary(mine.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return squad.map { p in
            guard p.purchasePrice == nil, let m = byId[p.id] else { return p }
            var q = p
            q.price = m.price
            q.gainSincePurchase = p.gainSincePurchase ?? m.gainSincePurchase
            return q
        }
    }

    func loadAllManagerSquads() async {
        for m in managers {
            await loadManagerSquad(m.id)
        }
    }

    func offers(for player: Player) async -> [Offer] {
        guard let api, let league = currentLeague else { return [] }
        return (try? await api.offers(league: league.id, playerId: player.id)) ?? []
    }

    func recentStarts(for player: Player) async -> (starts: Int, matches: Int)? {
        guard let api, let league = currentLeague else { return nil }
        return try? await api.recentStarts(competitionId: league.competitionId, playerId: player.id)
    }

    /// Why an own player may not be sold right now (minimum per position), nil = sellable.
    func sellBlocker(_ p: Player) -> String? {
        let minimum = AutoRules.minPerPosition[p.position] ?? 0
        let count = squad.filter { $0.position == p.position }.count
        return count <= minimum ? "Mindestbesetzung: nur noch \(count) Spieler dieser Position im Kader" : nil
    }

    /// REAL transaction: sells an own player to Kickbase for 100 % of the market value (after confirmation in the UI).
    func sellToKickbase(_ p: Player) async -> String {
        if let reason = sellBlocker(p) { return "– \(p.fullName): \(reason), nicht verkauft" }
        let log = await executeSales([SaleProposal(player: p, expectedProceeds: p.marketValue, gainPct: 0, gainBasis: "")])
        return log.joined(separator: "\n")
    }

    func marketValueHistory(for player: Player) async -> [MVPoint] {
        guard let api, let league = currentLeague else { return [] }
        return (try? await api.marketValueHistory(league: league.id, playerId: player.id)) ?? []
    }

    // MARK: - Transfers (read only)

    private func resetTransfers() {
        transfers = []
        transferEntries = [:]
        transferNextStart = [:]
        transfersLoadedAt = nil
        transfersHaveMore = false
        playerInfo = [:]
        playerInfoFailed = []
        autoPlan = nil
        bidderProfiles = []
        mvHistory = [:]
    }

    /// Loads the newest `pages` pages (25 entries each) of every manager's transfers.
    func loadTransfers(pages: Int = 2) async {
        guard !transfersLoading else { return }
        transferEntries = [:]
        transferNextStart = Dictionary(uniqueKeysWithValues: managers.map { ($0.id, 0) })
        await fetchTransferPages(pages)
    }

    /// Loads further, older pages for managers that have more.
    func loadOlderTransfers(pages: Int = 2) async {
        guard !transfersLoading else { return }
        await fetchTransferPages(pages)
    }

    private func fetchTransferPages(_ pages: Int) async {
        guard let api, let league = currentLeague else { return }
        transfersLoading = true
        let pageSize = Self.transferPageSize
        let pending = transferNextStart
        var failure: String? = nil

        await withTaskGroup(of: (String, [ManagerTransferEntry], Int?, String?).self) { group in
            for (uid, start) in pending {
                group.addTask {
                    var got: [ManagerTransferEntry] = []
                    var next: Int? = start
                    do {
                        for _ in 0..<pages {
                            guard let s = next else { break }
                            let page = try await api.managerTransfers(league: league.id, userId: uid, start: s)
                            got += page
                            next = page.count < pageSize ? nil : s + pageSize
                        }
                        return (uid, got, next, nil)
                    } catch {
                        return (uid, got, next, error.localizedDescription)
                    }
                }
            }
            for await (uid, got, next, err) in group {
                transferEntries[uid, default: []] += got
                transferNextStart[uid] = next
                if let err { failure = err }
            }
        }

        // View closed meanwhile (task cancelled) or league switched: discard the result
        // silently – the next visit loads again.
        guard !Task.isCancelled, currentLeague?.id == league.id else {
            transfersLoading = false
            return
        }
        transfers = Transfer.merge(transferEntries.values.flatMap { $0 })
        transfersHaveMore = !transferNextStart.isEmpty
        transfersLoadedAt = Date()
        transfersLoading = false
        if let failure { errorMessage = failure }
    }

    /// Oldest loaded transfer date (for "seit …" hints).
    var transfersOldest: Date? { transfers.last?.date }

    /// Current market value from the freshest source available.
    func currentMarketValue(_ playerId: String) -> Double? {
        if let p = playerInfo[playerId] { return p.marketValue }
        if let p = market.first(where: { $0.id == playerId }) { return p.marketValue }
        if let p = squad.first(where: { $0.id == playerId }) { return p.marketValue }
        for players in managerSquads.values {
            if let p = players.first(where: { $0.id == playerId }) { return p.marketValue }
        }
        return nil
    }

    /// Fetches details for players without a known market value (max. 4 parallel requests).
    func loadPlayerInfo(for ids: [String]) async {
        guard let api, let league = currentLeague else { return }
        let missing = Array(Set(ids)).filter {
            currentMarketValue($0) == nil && !playerInfoFailed.contains($0)
        }
        guard !missing.isEmpty else { return }
        var index = 0
        while index < missing.count {
            let batch = missing[index..<min(index + 4, missing.count)]
            index += 4
            await withTaskGroup(of: (String, Player?).self) { group in
                for id in batch {
                    group.addTask { (id, try? await api.playerDetail(league: league.id, playerId: id)) }
                }
                for await (id, player) in group {
                    if let player { playerInfo[id] = player } else { playerInfoFailed.insert(id) }
                }
            }
            if currentLeague?.id != league.id { return }
        }
    }

    /// Player for the detail sheet: cached data or a fresh detail request.
    func player(forId id: String) async -> Player? {
        if let p = playerInfo[id] { return p }
        if let p = market.first(where: { $0.id == id }) ?? squad.first(where: { $0.id == id }) { return p }
        for players in managerSquads.values {
            if let p = players.first(where: { $0.id == id }) { return p }
        }
        guard let api, let league = currentLeague else { return nil }
        do {
            let p = try await api.playerDetail(league: league.id, playerId: id)
            playerInfo[id] = p
            return p
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func transferStats(period: TransferPeriod) -> [ManagerTransferStats] {
        let inPeriod = transfers.filter { period.contains($0.date) }
        return managers.map { m in
            ManagerTransferStats(
                manager: m,
                isMe: m.id == myUserId,
                transfers: inPeriod,
                all: transfers,
                marketValueAtTransfer: { self.marketValueAtTransfer($0) }
            )
        }
    }

    /// Market value on the day of the transfer (from the cached history), nil while not loaded.
    func marketValueAtTransfer(_ t: Transfer) -> Double? {
        guard let h = mvHistory[t.playerId], !h.isEmpty else { return nil }
        return marketValue(in: h, at: t.date)
    }

    /// Loads the market value histories of all players bought in the loaded transfers.
    func loadTransferHistories(for transfers: [Transfer]) async {
        await loadHistories(transfers.filter { $0.buyerId != nil }.map(\.playerId), showStatus: false)
    }

    // MARK: - Transfer automation

    /// Market value histories (365 days), max. 4 parallel requests, cached per session.
    private func loadHistories(_ ids: [String], showStatus: Bool = true) async {
        guard let api, let league = currentLeague else { return }
        let missing = Array(Set(ids)).filter { mvHistory[$0] == nil }
        var index = 0
        while index < missing.count {
            let batch = missing[index..<min(index + 4, missing.count)]
            index += 4
            if showStatus { autoStatus = "Marktwertverläufe \(min(index, missing.count))/\(missing.count) …" }
            await withTaskGroup(of: (String, [MVPoint]).self) { group in
                for id in batch {
                    group.addTask {
                        let h = (try? await api.marketValueHistory(league: league.id, playerId: id)) ?? []
                        return (id, h.sorted { $0.date < $1.date })
                    }
                }
                for await (id, h) in group { mvHistory[id] = h }
            }
        }
    }

    /// Players on the market that I already bid on (`uop` in the market list).
    private var myOpenBidIds: Set<String> {
        Set(market.filter { $0.myOfferPrice != nil }.map(\.id))
    }

    /// Computes bidder profiles and the current buy/sale plan. Read-only.
    func buildAutoPlan() async {
        guard !autoLoading else { return }
        autoLoading = true
        defer { autoLoading = false; autoStatus = "" }

        autoStatus = "Lade Markt und Kader …"
        await refreshMarketAndBudget()
        if let api, let league = currentLeague, let s = try? await api.squad(league: league.id) { squad = s }
        if transfersLoadedAt == nil {
            autoStatus = "Lade Transfers …"
            await loadTransfers(pages: 4)
        }
        let boughtIds = transfers.filter { $0.buyerId != nil }.map(\.playerId)
        await loadHistories(boughtIds + market.map(\.id) + squad.map(\.id))

        let openBids = myOpenBidIds

        bidderProfiles = managers.map { BidderProfile(manager: $0, transfers: transfers, history: mvHistory) }
        autoPlan = AutoPlanner.plan(
            budget: budget,
            squad: squad,
            market: market,
            myUserId: myUserId,
            transfers: transfers,
            profiles: bidderProfiles,
            history: mvHistory,
            openBidPlayerIds: openBids
        )
        autoStatus = "Berechne Punkteprognose …"
        await buildForecasts()
        if let plan = autoPlan {
            upgrades = UpgradeProposal.proposals(plan: plan, squad: squad, market: market, myUserId: myUserId,
                                                 forecasts: forecasts)
        }
        trendSales = TrendSale.signals(squad: squad, history: mvHistory)
        bonuses = PlayerBonus.list(squad: squad, market: market, myUserId: myUserId, transfers: transfers,
                                   forms: playerForms.mapValues(\.0))
    }

    /// Expected points for the next matchday that has not started (own squad + market).
    private func buildForecasts() async {
        guard let api, let league = currentLeague else { return }
        if matchdays.isEmpty, let days = try? await api.matchdays(competitionId: league.competitionId) { matchdays = days }
        let now = Date()
        guard let upcoming = matchdays.sorted(by: { $0.day < $1.day })
            .first(where: { d in !d.matches.isEmpty && d.matches.allSatisfy { $0.status == 0 && $0.kickoff > now } })
        else { forecasts = [:]; forecastMatchday = nil; return }
        let forms = (try? await api.lineupForms(league: league.id)) ?? [:]
        let missing = (squad.map(\.id) + market.map(\.id)).filter { id in
            playerForms[id].map { now.timeIntervalSince($0.1) > 6 * 3600 } ?? true
        }
        await withTaskGroup(of: (String, PlayerForm?).self) { group in
            for id in missing {
                group.addTask { (id, try? await api.playerForm(league: league.id, playerId: id)) }
            }
            for await (id, form) in group { if let form { playerForms[id] = (form, now) } }
        }
        let place = teams.compactMapValues { $0.placement > 0 ? $0.placement : nil }
        func fixture(_ teamId: String) -> Fixture? {
            guard let m = upcoming.match(of: teamId) else { return nil }
            let home = m.homeId == teamId
            return Fixture(opponentId: home ? m.awayId : m.homeId, home: home)
        }
        var out: [String: Double] = [:]
        for p in squad { out[p.id] = PointsForecast.points(p, form: playerForms[p.id]?.0 ?? forms[p.id], fixture: fixture(p.teamId), tablePlace: place) }
        for p in market {
            out[p.id] = PointsForecast.points(p, form: playerForms[p.id]?.0, fixture: fixture(p.teamId), tablePlace: place)
        }
        forecasts = out
        forecastMatchday = upcoming.day
    }

    /// REAL transactions: places the given bids one after another. Returns a log.
    func executeBuys(_ buys: [BuyProposal]) async -> [String] {
        var log: [String] = []
        for b in buys {
            if let err = await placeOffer(b.player, price: Int(b.bid.rounded())) {
                log.append("✗ \(b.player.fullName): \(err)")
            } else {
                log.append("✓ Gebot \(Fmt.eur(b.bid)) für \(b.player.fullName)")
            }
        }
        return log
    }

    /// REAL transaction: withdraws my bid on a market player.
    /// Kickbase exposes no offer id; the market list only carries my user id (`uoid`) in
    /// the offer, so the user id is used as offer id (confirmed working, see CLAUDE.md).
    func withdrawMyBid(_ player: Player) async -> String {
        guard let api, let league = currentLeague, !myUserId.isEmpty else { return "Nicht angemeldet." }
        do {
            try await api.withdrawOffer(league: league.id, playerId: player.id, offerId: myUserId)
            await refreshMarketAndBudget()
            if market.first(where: { $0.id == player.id })?.myOfferPrice != nil {
                return "⚠︎ Kickbase hat geantwortet, dein Gebot auf \(player.fullName) steht aber noch auf dem Markt."
            }
            return "✓ Gebot auf \(player.fullName) zurückgezogen"
        } catch {
            return "✗ Zurückziehen bei \(player.fullName) fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    /// REAL transactions: lists each player and accepts Kickbase's instant offer.
    func executeSales(_ sales: [SaleProposal]) async -> [String] {
        guard let api, let league = currentLeague else { return ["Nicht angemeldet."] }
        var log: [String] = []
        for s in sales {
            do {
                if !s.player.onMarket {
                    try await api.listForSale(
                        league: league.id, playerId: s.player.id, price: Int(s.player.marketValue.rounded())
                    )
                }
                try await api.sellToKickbase(league: league.id, playerId: s.player.id)
                log.append("✓ \(s.player.fullName) an Kickbase verkauft")
            } catch {
                log.append("✗ \(s.player.fullName): \(error.localizedDescription)")
            }
        }
        do {
            async let b = api.budget(league: league.id)
            async let q = api.squad(league: league.id)
            budget = try await b
            squad = try await q
        } catch {
            log.append("Budget/Kader konnten nicht neu geladen werden: \(error.localizedDescription)")
        }
        return log
    }

    /// Recomputes the plan every 15 minutes while enabled. Never executes anything.
    private func restartAutoLoop() {
        autoLoop?.cancel()
        guard autoRefreshEnabled else { return }
        autoLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
                guard !Task.isCancelled, let self, self.isLoggedIn else { continue }
                await self.buildAutoPlan()
                self.checkDeadline()
            }
        }
    }

    /// Checks every 5 minutes whether the budget must be balanced soon.
    func startDeadlineWatch() {
        deadlineWatch?.cancel()
        deadlineWatch = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkDeadline()
                try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
            }
        }
    }

    private func checkDeadline() {
        let hours = AutoRules.nextDeadline().timeIntervalSinceNow / 3600
        let alert = isLoggedIn && budget < 0 && hours <= AutoRules.deadlineWarningHours
        if alert && !deadlineAlert {
            NSApp.requestUserAttention(.criticalRequest)
        }
        deadlineAlert = alert
    }

    // MARK: - Transactions (REAL)

    /// Returns nil on success, otherwise an error message.
    func placeOffer(_ player: Player, price: Int) async -> String? {
        guard let api, let league = currentLeague else { return "Nicht angemeldet." }
        do {
            try await api.placeOffer(league: league.id, playerId: player.id, price: price)
            await refreshMarketAndBudget()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func withdrawOffer(_ player: Player, offer: Offer) async -> String? {
        guard let api, let league = currentLeague else { return "Nicht angemeldet." }
        do {
            try await api.withdrawOffer(league: league.id, playerId: player.id, offerId: offer.id)
            await refreshMarketAndBudget()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Lookups

    func teamName(_ id: String) -> String {
        if let t = teams[id] { return t.name }
        return id.isEmpty ? "–" : "#\(id)"
    }

    /// Manager name for a transfer party; nil = Kickbase.
    func partyName(_ id: String?) -> String {
        guard let id else { return "Kickbase" }
        guard let m = managers.first(where: { $0.id == id }) else { return "Manager" }
        return m.id == myUserId ? "\(m.name) (du)" : m.name
    }

    func sellerName(_ p: Player) -> String {
        guard let id = p.sellerUserId else { return "Kickbase" }
        return managers.first(where: { $0.id == id })?.name ?? "Manager"
    }
}
