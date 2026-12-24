import SwiftUI

/// Transfer automation: buy proposals from bidder profiles + Friday balance sales.
/// Nothing is executed without the confirmation dialog.
struct AutoTransferView: View {
    @EnvironmentObject var state: AppState
    @State private var selectedBuys: Set<String> = []
    @State private var selectedSales: Set<String> = []
    @State private var confirmBuys = false
    @State private var confirmSales = false
    @State private var executing = false
    @State private var log: [String] = []
    @State private var detailPlayer: Player? = nil
    @State private var withdrawPlayer: Player? = nil
    @State private var confirmUpgrade: UpgradeProposal? = nil
    @State private var confirmTrend: TrendSale? = nil

    private var plan: AutoPlan? { state.autoPlan }

    var body: some View {
        Page(title: "Automatik",
             subtitle: "Vorschläge bis zum Stichtag \(Fmt.deadline(plan?.deadline ?? AutoRules.nextDeadline())) – nichts passiert ohne deine Bestätigung",
             scrolls: true) {
            headerControls
        } content: {
                header
                DeadlineBanner(budget: state.budget, plan: plan)
                if let plan {
                    openBidSection(plan)
                    buySection(plan)
                    saleSection(plan)
                    upgradeSection
                    trendSection
                    bonusSection
                    profileSection
                } else if state.autoLoading {
                    ProgressView(state.autoStatus).frame(maxWidth: .infinity)
                } else {
                    Text("Berechne den Plan, um Gebots- und Verkaufsvorschläge zu sehen.")
                        .foregroundColor(.secondary)
                }
                if !log.isEmpty {
                    InsightBox(title: "Protokoll", lines: log)
                }
        }
        .task {
            if state.autoPlan == nil { await state.buildAutoPlan() }
        }
        .onChange(of: plan?.buys.map(\.id) ?? []) { ids in selectedBuys = Set(ids) }
        .onChange(of: plan?.sales.map(\.id) ?? []) { ids in selectedSales = Set(ids) }
        .onAppear {
            selectedBuys = Set(plan?.buys.map(\.id) ?? [])
            selectedSales = Set(plan?.sales.map(\.id) ?? [])
        }
        .sheet(item: $detailPlayer) { p in
            PlayerDetailView(player: p).environmentObject(state)
        }
        .confirmationDialog(confirmBuysTitle, isPresented: $confirmBuys) {
            Button("Verbindlich bieten", role: .destructive) {
                run { await state.executeBuys(chosenBuys) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(chosenBuys.map { "\($0.player.fullName): \(Fmt.eur($0.bid))" }.joined(separator: "\n")
                 + "\n\nDas sind echte Transaktionen in deiner Kickbase-Liga.")
        }
        .confirmationDialog(
            "Gebot über \(Fmt.eur(withdrawPlayer?.myOfferPrice ?? 0)) auf \(withdrawPlayer?.fullName ?? "") zurückziehen?",
            isPresented: Binding(get: { withdrawPlayer != nil }, set: { if !$0 { withdrawPlayer = nil } }),
            presenting: withdrawPlayer
        ) { p in
            Button("Gebot zurückziehen", role: .destructive) {
                run { [await state.withdrawMyBid(p)] }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text("Das ist eine echte Aktion in deiner Kickbase-Liga.")
        }
        .confirmationDialog(confirmSalesTitle, isPresented: $confirmSales) {
            Button("Verbindlich verkaufen", role: .destructive) {
                run { await state.executeSales(chosenSales) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(chosenSales.map { "\($0.player.fullName): ca. \(Fmt.eur($0.expectedProceeds))" }.joined(separator: "\n")
                 + "\n\nDie Spieler werden sofort an Kickbase verkauft – das ist nicht rückgängig zu machen.")
        }
    }

    // MARK: Header

    private var headerControls: some View {
            HStack(spacing: 12) {
                if state.autoLoading {
                    ProgressView().controlSize(.small)
                    Text(state.autoStatus).font(.caption).foregroundColor(.secondary)
                }
                Toggle("Alle 15 min neu berechnen", isOn: $state.autoRefreshEnabled)
                    .help("Rechnet den Plan im Hintergrund neu, solange die App läuft. Ausgeführt wird nichts ohne deine Bestätigung.")
                Button {
                    Task { await state.buildAutoPlan() }
                } label: {
                    Label("Plan berechnen", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.autoLoading || executing)
            }
    }

    private var header: some View {
            HStack(spacing: Theme.gap) {
                StatCard(title: "Budget", value: Fmt.eur(state.budget), color: state.budget < 0 ? .loss : nil,
                         icon: "eurosign.circle")
                StatCard(title: "Gesamtrahmen", value: Fmt.eur(plan?.globalLimit ?? 0), icon: "gauge.with.dots.needle.33percent")
                    .help("Alle Gebote zusammen: Budget darf höchstens auf −\(Int(AutoRules.maxDebtShareOfTeamValue * 100)) % des Teamwerts fallen.")
                StatCard(title: "Offene Gebote", value: Fmt.eur(plan?.openBids ?? 0), icon: "clock")
                StatCard(title: "Kader", value: "\(state.squad.count) / \(AutoRules.maxSquadSize)",
                         color: state.squad.count >= AutoRules.maxSquadSize ? .warn : nil, icon: "person.3")
            }
    }

    // MARK: Buys

    private var chosenBuys: [BuyProposal] { plan?.buys.filter { selectedBuys.contains($0.id) } ?? [] }
    private var chosenSales: [SaleProposal] { plan?.sales.filter { selectedSales.contains($0.id) } ?? [] }

    private var confirmBuysTitle: String {
        "\(chosenBuys.count) Gebote über insgesamt \(Fmt.eur(chosenBuys.reduce(0) { $0 + $1.bid })) abgeben?"
    }

    private var confirmSalesTitle: String {
        "\(chosenSales.count) Spieler an Kickbase verkaufen (ca. \(Fmt.eur(chosenSales.reduce(0) { $0 + $1.expectedProceeds })))?"
    }

    @ViewBuilder
    private func buySection(_ plan: AutoPlan) -> some View {
        Card(title: "Gebotsvorschläge",
             detail: plan.buys.isEmpty ? nil : "\(plan.buys.count)",
             info: "Spieler mit stabilem Anstieg (4 von 5 Tagen) oder Trendumkehr nach einem Boden, noch unter dem letzten Hochpunkt, mit erwartetem Gewinn nach \(Int(AutoRules.holdDays)) Tagen von mindestens \(Fmt.eur(AutoRules.minProfit)) bzw. \(Int(AutoRules.minProfitPct)) %. Gebot = Marktwert bei Ablauf (Angebote nach 22 Uhr mit dem erwarteten Update) + Konkurrenz-Aufpreis \(Fmt.pct(plan.competitorPct, signed: true)) (\(plan.premiumBasis)) + \(Int(AutoRules.bidMarginPct)) Pp. Dazu Wertkäufe: günstige Steiger unter 2 Mio. € (mindestens +5 % seit dem letzten Update, nach \(Int(AutoRules.holdDays)) Tagen mindestens 5 % über dem Gebot), nur zum Weiterverkauf, Gebot Marktwert + 10 %. Vorschläge erscheinen erst am Ablauftag des Angebots.") {
                Button("Ausgewählte Gebote abgeben …") { confirmBuys = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(chosenBuys.isEmpty || executing)
        } content: {
            BacktestBox(result: plan.backtest)
            if plan.buys.isEmpty {
                Text("Aktuell kein Spieler, bei dem sich ein Gebot lohnt.").foregroundColor(.secondary)
            } else {
                Table(plan.buys) {
                    TableColumn("") { b in
                        Toggle("\(b.player.fullName) auswählen", isOn: binding(b.id, in: $selectedBuys)).labelsHidden()
                    }
                    .width(24)
                    TableColumn("Spieler") { b in
                        HStack(spacing: 4) {
                            PlayerNameCell(player: b.player)
                            Badge(text: b.trend.pattern.short,
                                  color: b.trend.pattern == .reversal ? .reversal : .gain,
                                  help: b.trend.pattern.rawValue + ": " + (b.trend.pattern == .reversal
                                      ? "Boden bei \(b.trend.trough.map(Fmt.eur) ?? "–") nach \(b.trend.dropBeforeTroughPct.map { Fmt.pct($0) } ?? "–") Rückgang"
                                      : "\(b.trend.risingDays) von 5 Tagen gestiegen"))
                        }
                    }
                    .width(min: 230, ideal: 260)
                    TableColumn("Marktwert") { b in Text(Fmt.eur(b.player.marketValue)).monospacedDigit() }
                    TableColumn("Zuwachs \(Int(AutoRules.momentumDays)) T") { b in
                        Text(Fmt.pct(b.momentumPct, signed: true)).monospacedDigit().foregroundColor(.gain)
                    }
                    TableColumn("Gebot") { b in Text(Fmt.eur(b.bid)).monospacedDigit().fontWeight(.semibold) }
                    TableColumn("über MW") { b in Text(Fmt.pct(b.bidOverMVPct, signed: true)).monospacedDigit() }
                    TableColumn("Letzter Hochpunkt") { b in
                        HStack(spacing: 4) {
                            Text(b.trend.peak.map(Fmt.eur) ?? "–").monospacedDigit()
                            if let h = b.trend.headroomPct {
                                Text(Fmt.pct(h, signed: true)).font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .help(b.trend.peakDate.map { "Hochpunkt vom \($0.formatted(date: .numeric, time: .omitted))" } ?? "")
                    }
                    TableColumn("Erw. Verkauf (\(Int(AutoRules.holdDays)) T)") { b in
                        Text(Fmt.eur(b.trend.expectedSale)).monospacedDigit()
                    }
                    TableColumn("Endet") { b in
                        HStack(spacing: 4) {
                            Text(Fmt.remaining(b.player.expiresAt))
                            if b.afterDeadline {
                                Badge(text: "nach Stichtag", color: .info,
                                      help: "Endet nach Freitag 20:30 Uhr – zählt erst für die nächste Woche")
                            }
                        }
                    }
                    TableColumn("Erw. Gewinn") { b in TrendText(value: b.expectedGain) }
                }
                .fittedTableHeight(rows: plan.buys.count)
                .scrollContentBackground(.hidden)
                Text("Summe ausgewählt: \(Fmt.eur(chosenBuys.reduce(0) { $0 + $1.bid })) · Gesamtrahmen: \(Fmt.eur(plan.globalLimit))")
                    .font(.caption).foregroundColor(.secondary)
            }
            if !plan.skipped.isEmpty {
                DisclosureGroup("Nicht berücksichtigt (\(plan.skipped.count))") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(plan.skipped) { s in
                            Text("\(s.player.fullName) – \(s.reason)").font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout)
            }
        }
    }

    // MARK: Sales

    @ViewBuilder
    private func saleSection(_ plan: AutoPlan) -> some View {
        Card(title: "Freitags-Ausgleich",
             info: "Damit das Budget am Freitag um 20:30 Uhr mindestens 0 ist: zuerst die schwächsten Spieler (Ø-Punkte) mit dem besten Wertzuwachs, die Top 11 zuletzt. Verkauf sofort an Kickbase zu 100 % des Marktwerts. Im Kader bleiben immer mindestens 1 TW, 3 ABW und 1 ST.") {
                Button("Ausgewählte an Kickbase verkaufen …") { confirmSales = true }
                    .disabled(chosenSales.isEmpty || executing)
        } content: {
            if plan.sales.isEmpty {
                Label("Budget ist ausgeglichen – kein Verkauf nötig.", systemImage: "checkmark.circle")
                    .foregroundColor(.gain)
            } else {
                Table(plan.sales) {
                    TableColumn("") { s in
                        Toggle("\(s.player.fullName) auswählen", isOn: binding(s.id, in: $selectedSales)).labelsHidden()
                    }
                    .width(24)
                    TableColumn("Spieler") { s in PlayerNameCell(player: s.player) }
                        .width(min: 180, ideal: 220)
                    TableColumn("Ø Punkte") { s in Text(Fmt.int(s.player.averagePoints)).monospacedDigit() }
                    TableColumn("Wertzuwachs") { s in
                        HStack(spacing: 4) {
                            Text(Fmt.pct(s.gainPct, signed: true)).monospacedDigit()
                                .foregroundColor(s.gainPct >= 0 ? .gain : .loss)
                            Text(s.gainBasis).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    TableColumn("Marktwert") { s in Text(Fmt.eur(s.player.marketValue)).monospacedDigit() }
                    TableColumn("Erlös ca.") { s in Text(Fmt.eur(s.expectedProceeds)).monospacedDigit() }
                }
                .fittedTableHeight(rows: plan.sales.count)
                .scrollContentBackground(.hidden)
                saleImpact(plan)
                if plan.budgetAfterSales < 0 {
                    Label("Selbst mit allen erlaubten Verkäufen bleibt das Budget bei ca. \(Fmt.eur(plan.budgetAfterSales)). Mindestbesetzung (1 TW, 3 ABW, 1 ST) wird nicht unterschritten.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.loss)
                }
                Text("Budget danach ca. \(Fmt.eur(plan.budgetAfterSales))\(plan.openBids > 0 ? ", falls deine offenen Gebote (\(Fmt.eur(plan.openBids))) gewinnen" : "") (Verkauf an Kickbase zum vollen Marktwert)")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    /// Live budget for the current selection; unchecked players show what keeping them costs.
    // MARK: Upgrades (points forecast) and sell signals

    private var upgradeSection: some View {
        Card(title: "Verstärkungen für die Startelf",
             detail: state.forecastMatchday.map { "\($0). Spieltag" },
             info: "Prognose: ½ Saison-Ø + ½ Ø der letzten 4 Spieltage × Einsatzquote (½ Einsätze der letzten 4 Spieltage + ½ Startelfquote der Saison), angepasst an den Gegner (±20 %) und Heim/Auswärts (±5 %). Vorgeschlagen werden Marktspieler mit heutigem Ablauf, die mindestens \(Int(ForecastRules.upgradeMinGain)) Punkte mehr bringen als dein schwächster Starter derselben Position – oder, wenn deine Startelf unvollständig ist, als dein bester Bankspieler auf dem freien Platz.") {
            VStack(alignment: .leading, spacing: 6) {
                if state.upgrades.isEmpty {
                    Text("Kein Marktspieler mit heutigem Ablauf bringt laut Prognose mindestens \(Int(ForecastRules.upgradeMinGain)) Punkte mehr als dein schwächster Starter.")
                        .font(.callout).foregroundColor(.secondary)
                }
                ForEach(state.upgrades) { u in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(u.player.fullName) (\(u.player.positionName))").fontWeight(.semibold)
                            Text("Prognose \(Int(u.forecast.rounded())) statt \(u.replacesName) (\(Int(u.replacesForecast.rounded()))) · +\(Int(u.gain.rounded())) Pkt.")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(Fmt.eur(u.bid)).monospacedDigit()
                        Button("Bieten …") { confirmUpgrade = u }.disabled(executing)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog(
            "\(Fmt.eur(confirmUpgrade?.bid ?? 0)) auf \(confirmUpgrade?.player.fullName ?? "") bieten?",
            isPresented: Binding(get: { confirmUpgrade != nil }, set: { if !$0 { confirmUpgrade = nil } }),
            presenting: confirmUpgrade
        ) { u in
            Button("Verbindlich bieten", role: .destructive) {
                run {
                    let err = await state.placeOffer(u.player, price: Int(u.bid.rounded()))
                    return [err.map { "✗ \(u.player.fullName): \($0)" } ?? "✓ Gebot \(Fmt.eur(u.bid)) für \(u.player.fullName)"]
                }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text("Das ist eine echte Transaktion in deiner Kickbase-Liga.")
        }
    }

    private func trendText(_ t: TrendSale) -> String {
        switch t.kind {
        case .injured: return "Verletzt – vor dem MW-Update um 22:00 Uhr verkaufen"
        case .doubtful: return "Angeschlagen – Ausfall droht, Marktwert gefährdet"
        case .falling:
            let pct = String(format: "%.1f", t.dropPct).replacingOccurrences(of: ".", with: ",")
            return "\(pct) % unter dem Hoch (\(t.peak.map(Fmt.eur) ?? "–")) – seit 2 Tagen fallend"
        }
    }

    @ViewBuilder
    private func trendRow(_ t: TrendSale) -> some View {
    HStack {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text("\(t.player.fullName) (\(t.player.positionName))").fontWeight(.semibold)
                if t.kind != .falling {
                    Badge(text: t.player.statusShort, color: .loss, help: t.player.statusText)
                }
            }
            Text(trendText(t))
                .font(.caption).foregroundColor(.secondary)
            if !t.sellable {
                Text("Verkauf nicht möglich: \(t.reason).").font(.caption).foregroundColor(.loss)
            }
        }
        Spacer()
        VStack(alignment: .trailing, spacing: 1) {
            Text(Fmt.eur(t.value)).monospacedDigit()
            Text("Wert").font(.caption).foregroundColor(.secondary)
        }
        VStack(alignment: .trailing, spacing: 1) {
            Text(t.profit.map(Fmt.signedEur) ?? "–").monospacedDigit()
                .foregroundColor(Theme.signColor(t.profit ?? 0))
            Text(profitLabel(t)).font(.caption).foregroundColor(.secondary)
        }
        .frame(minWidth: 110, alignment: .trailing)
        Button("Verkaufen …") { confirmTrend = t }.disabled(executing || !t.sellable)
    }
    }

    private var trendSection: some View {
        Card(title: "Verkaufssignale",
             info: "Verletzte und angeschlagene Spieler sofort (auch aus deiner Top 11), außerdem Spieler außerhalb deiner Top 11, deren Marktwert seit 2 Tagen fällt und mindestens 3 % unter dem Hoch der letzten 14 Tage liegt. Gewinn/Verlust = Marktwert-Änderung seit dem Kauf. Verkauf an Kickbase bringt 100 % des aktuellen Marktwerts; die Mindestbesetzung bleibt erhalten.") {
            VStack(alignment: .leading, spacing: 6) {
                if state.trendSales.isEmpty {
                    Text("Kein verletzter oder angeschlagener Spieler, und niemand außerhalb deiner Top 11 verliert gerade deutlich an Wert.")
                        .font(.callout).foregroundColor(.secondary)
                }
                ForEach(state.trendSales) { t in
                    trendRow(t)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog(
            "\(confirmTrend?.player.fullName ?? "") an Kickbase verkaufen?",
            isPresented: Binding(get: { confirmTrend != nil }, set: { if !$0 { confirmTrend = nil } }),
            presenting: confirmTrend
        ) { t in
            Button("Für ca. \(Fmt.eur(t.proceeds)) verkaufen", role: .destructive) {
                run { await state.executeSales([SaleProposal(player: t.player, expectedProceeds: t.proceeds, gainPct: 0, gainBasis: "")]) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text(confirmTrendMessage)
        }
    }

    private var bonusSection: some View {
        Card(title: "Prämien in Reichweite",
             info: "Kickbase-Erfolgsprämien: Transfergewinn ab 3/5/10/25 Mio. € bringt 250.000/500.000 €/1 Mio./2 Mio. € (nur selbst gekaufte Spieler, Verkauf an Kickbase = 100 % Marktwert). Ein Spieler mit 200/300/400/500 Punkten an einem Spieltag bringt 100.000/500.000 €/1 Mio./2 Mio. € – hier als Ø je Spieltag aus den letzten 4 Spieltagen. Gezählt wird nur die höchste Stufe.") {
            VStack(alignment: .leading, spacing: 6) {
                if state.bonuses.isEmpty {
                    Text("Gerade keine Prämie in Reichweite.").font(.callout).foregroundColor(.secondary)
                }
                ForEach(state.bonuses) { b in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(b.player.fullName) (\(b.player.positionName))\(b.mine ? "" : " – Markt")").fontWeight(.semibold)
                            Text(bonusText(b)).font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(b.profit.map(Fmt.signedEur) ?? "–").monospacedDigit()
                                .foregroundColor(Theme.signColor(b.profit ?? 0))
                            Text("Gewinn").font(.caption).foregroundColor(.secondary)
                        }
                        .frame(minWidth: 110, alignment: .trailing)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bonusText(_ b: PlayerBonus) -> String {
        var parts: [String] = []
        if b.onSale > 0 { parts.append("Verkauf jetzt: +\(Fmt.eur(b.onSale)) Prämie") }
        if b.inReach, let gap = b.nextGap, let bonus = b.nextBonus {
            parts.append("noch \(Fmt.eur(gap)) bis \(Fmt.eur(bonus)) Prämie")
        }
        if b.expectedPointsBonus > 0 { parts.append("Punkte-Prämie Ø \(Fmt.eur(b.expectedPointsBonus))/Spieltag") }
        return parts.joined(separator: " · ")
    }

    private func profitLabel(_ t: TrendSale) -> String {
        guard let g = t.profit else { return "seit Kauf" }
        return g >= 0 ? "Gewinn" : "Verlust"
    }

    private var confirmTrendMessage: String {
        var text = "Der Spieler wird sofort an Kickbase verkauft – das ist nicht rückgängig zu machen."
        if let g = confirmTrend?.profit {
            text += " " + (g >= 0 ? "Gewinn" : "Verlust") + " seit Kauf: \(Fmt.signedEur(g))."
        }
        return text
    }

    @ViewBuilder
    private func saleImpact(_ plan: AutoPlan) -> some View {
        let withSelection = plan.committedBudget + chosenSales.reduce(0) { $0 + $1.expectedProceeds }
        let kept = plan.sales.filter { !selectedSales.contains($0.id) }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: withSelection >= 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                Text("Budget am Stichtag mit deiner Auswahl: \(Fmt.eur(withSelection))")
                    .fontWeight(.semibold).monospacedDigit()
                if withSelection < 0 {
                    Text("– es fehlen noch \(Fmt.eur(-withSelection))")
                }
            }
            .foregroundColor(withSelection >= 0 ? .gain : .loss)
            ForEach(kept) { s in
                Text("Ohne Verkauf von \(s.player.fullName): \(Fmt.signedEur(-s.expectedProceeds)) Budget")
                    .font(.callout).monospacedDigit().foregroundColor(.secondary)
            }
        }
        .bannerSurface(withSelection >= 0 ? .gain : .loss)
    }

    // MARK: Open bids

    @ViewBuilder
    private func openBidSection(_ plan: AutoPlan) -> some View {
        let bids = state.market.filter { $0.myOfferPrice != nil }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        Card(title: "Deine offenen Gebote",
             detail: bids.isEmpty ? nil : "\(bids.count)",
             info: "Einschätzung gegen den Konkurrenz-Aufpreis von \(Fmt.pct(plan.competitorPct, signed: true)) über dem Marktwert bei Ablauf (\(plan.premiumBasis)).") {
            if bids.isEmpty {
                Text("Du hast aktuell keine offenen Gebote.").foregroundColor(.secondary)
            } else {
                Table(bids) {
                    TableColumn("") { p in
                        Button("Zurückziehen …") { withdrawPlayer = p }
                            .controlSize(.small)
                            .disabled(executing)
                    }
                    .width(110)
                    TableColumn("Spieler") { p in PlayerNameCell(player: p) }
                        .width(min: 180, ideal: 220)
                    TableColumn("Marktwert") { p in Text(Fmt.eur(p.marketValue)).monospacedDigit() }
                    TableColumn("Angebotspreis") { p in Text(Fmt.eur(p.effectivePrice)).monospacedDigit() }
                    TableColumn("Dein Gebot") { p in
                        Text(Fmt.eur(p.myOfferPrice ?? 0)).monospacedDigit().fontWeight(.semibold)
                    }
                    TableColumn("über MW") { p in
                        let pct = p.marketValue > 0 ? ((p.myOfferPrice ?? 0) / p.marketValue - 1) * 100 : 0
                        Text(Fmt.pct(pct, signed: true)).monospacedDigit()
                    }
                    TableColumn("Einschätzung") { p in
                        let mine = p.myOfferPrice ?? 0
                        let rec = plan.recommendedBid(for: p)
                        if mine >= rec {
                            Label("reicht vermutlich", systemImage: "checkmark.circle").foregroundColor(.gain)
                        } else {
                            Text("zu niedrig, empf. \(Fmt.mio(rec))").foregroundColor(.warn).help("Empfohlenes Gebot: \(Fmt.eur(rec))")
                        }
                    }
                    TableColumn("Endet") { p in
                        HStack(spacing: 4) {
                            Text(Fmt.remaining(p.expiresAt))
                            if (p.expiresAt ?? .distantFuture) > plan.deadline {
                                Badge(text: "nach Stichtag", color: .info,
                                      help: "Endet nach Freitag 20:30 Uhr – zählt erst für die nächste Woche")
                            }
                        }
                    }
                }
                .fittedTableHeight(rows: bids.count)
                .scrollContentBackground(.hidden)
                Text("Summe: \(Fmt.eur(plan.allOpenBids)) · davon vor dem Stichtag fällig: \(Fmt.eur(plan.openBids))")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    // MARK: Profiles

    private var profileSection: some View {
        Card(title: "Bieterprofile",
             info: "Aufpreis gegenüber dem Marktwert am Kauftag, ausgewertet aus den geladenen Transfers. Dein empfohlenes Gebot nutzt die Käufe aller Konkurrenten der letzten 21 Tage (80-%-Wert).") {
            Table(state.bidderProfiles) {
                TableColumn("Manager") { p in
                    Text(p.id == state.myUserId ? "\(p.name) (du)" : p.name)
                }
                TableColumn("Käufe ausgewertet") { p in
                    Text("\(p.samples)").foregroundColor(p.isReliable ? .primary : .secondary)
                }
                TableColumn("Median") { p in OverpayText(value: p.medianOverpay) }
                TableColumn("Typisch hoch (75 %)") { p in OverpayText(value: p.typicalHighOverpay) }
                TableColumn("Maximum") { p in OverpayText(value: p.maxOverpay) }
                TableColumn("Käufe/Woche") { p in Text(Fmt.dec(p.buysPerWeek)).monospacedDigit() }
            }
            .fittedTableHeight(rows: state.bidderProfiles.count)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: Helpers

    private func binding(_ id: String, in set: Binding<Set<String>>) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(id) },
            set: { on in
                if on { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
            }
        )
    }

    private func run(_ action: @escaping () async -> [String]) {
        Task {
            executing = true
            log = await action()
            executing = false
            await state.buildAutoPlan()
        }
    }
}

/// How the buy rule performed on past market values.
struct BacktestBox: View {
    let result: BacktestResult

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").foregroundColor(.secondary)
            if result.all.signals == 0 {
                Text("Backtest: In den letzten \(AutoRules.backtestDays) Tagen hätte die Regel kein Gebot ausgelöst.")
                    .font(.callout).foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Backtest der letzten \(AutoRules.backtestDays) Tage: \(result.all.signals) Gebote nach dieser Regel, Verkauf nach \(Int(AutoRules.holdDays)) Tagen")
                        .font(.callout.weight(.semibold))
                    line("Stabiler Anstieg", result.steady)
                    line("Trendumkehr", result.reversal)
                    Text("Annahme: jedes Gebot gewinnt zum heute üblichen Aufpreis; Verkauf zum vollen Marktwert.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .bannerSurface(.info)
    }
}

extension BacktestBox {
    @ViewBuilder
    fileprivate func line(_ title: String, _ s: BacktestStats) -> some View {
        if s.signals > 0 {
            Text("\(title): \(s.signals) × · mit Gewinn \(Fmt.pct(s.hitRate)) · Ø \(Fmt.pct(s.avgProfitPct, signed: true)) · Ziel erreicht \(Fmt.pct(s.targetRate))")
                .font(.callout).monospacedDigit()
                .foregroundColor(s.avgProfitPct > 0 ? .gain : .loss)
        } else {
            Text("\(title): keine Signale").font(.callout).foregroundColor(.secondary)
        }
    }
}

/// Warning before the Friday 20:30 budget deadline.
struct DeadlineBanner: View {
    let budget: Double
    let plan: AutoPlan?

    var body: some View {
        let deadline = plan?.deadline ?? AutoRules.nextDeadline()
        let hours = deadline.timeIntervalSinceNow / 3600
        if budget < 0 {
            let urgent = hours <= AutoRules.deadlineWarningHours
            Label {
                Text(urgent
                     ? "Budget negativ (\(Fmt.eur(budget))) – Stichtag in \(Fmt.remaining(deadline))! Jetzt Verkäufe bestätigen."
                     : "Budget negativ (\(Fmt.eur(budget))). Bis \(Fmt.deadline(deadline)) muss es ausgeglichen sein.")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.callout.weight(.semibold))
            .foregroundColor(urgent ? .white : .warn)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((urgent ? Color.loss : Color.warn.opacity(Theme.subtleFill)),
                        in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
    }
}
