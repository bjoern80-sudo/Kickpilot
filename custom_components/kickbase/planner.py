"""Transfer automation – 1:1 port of AutoTransfer.swift (macOS app).

Pure Python, no Home Assistant imports, so it can be tested on its own.
Keep the rules in sync with AutoTransfer.swift when they change.
"""

from __future__ import annotations

from dataclasses import dataclass, field, replace
from datetime import datetime, timedelta, timezone
import hashlib
import math
from zoneinfo import ZoneInfo

from .models import Manager, MVPoint, Player, PlayerForm, Transfer

BERLIN = ZoneInfo("Europe/Berlin")


class AutoRules:
    max_squad_size = 18
    max_per_club = 3
    # Minimum players per position that must always stay (1 TW, 2 ABW, 3 MIT, 4 ST).
    min_per_position = {1: 1, 2: 3, 4: 1}
    keep_core = 11
    kickbase_sale_factor = 1.0
    bid_margin_pct = 1.0
    default_overpay_pct = 3.0
    min_samples = 3
    # Bid premium = this percentile of what all rivals paid above the market value in the
    # last `premium_window_days` (≈ win probability; `ofc` only counts my own bids).
    win_probability = 0.8
    premium_window_days = 21
    min_premium_samples = 10  # fewer buys in the window → all earlier rival buys
    momentum_days = 3.0
    hold_days = 3.0
    min_rising_days = 4
    min_profit_pct = 5.0
    min_profit = 100_000.0
    # Value buy (user, 24.12.2026): cheap risers bought only to sell later with profit.
    value_buy_max_mv = 2_000_000.0
    value_buy_min_rise_pct = 5.0
    value_buy_bid_pct = 10.0
    reversal_window = 6
    reversal_min_rises = 2
    reversal_min_drop_pct = 5.0
    peak_lookback_days = 30
    rise_tolerance_pct = 0.5
    backtest_days = 120
    # Budget deadline: every Friday 20:30 (German time). Purchases that complete after it
    # count for the following week and may push the budget below zero again right away.
    deadline_weekday = 4  # Friday (Python: Monday = 0)
    deadline_hour = 20
    deadline_minute = 30
    # Kickbase updates all market values once a day at 22:00 (German time).
    market_value_update_hour = 22
    max_debt_share_of_team_value = 0.30
    deadline_warning_hours = 6.0


POSITION_NAMES = {1: "Torhüter", 2: "Abwehrspieler", 3: "Mittelfeldspieler", 4: "Stürmer"}

# Formations allowed by Kickbase (defenders-midfielders-forwards, always 1 goalkeeper).
FORMATIONS = [(3, 4, 3), (3, 5, 2), (4, 2, 4), (4, 3, 3), (4, 4, 2), (4, 5, 1), (5, 3, 2), (5, 4, 1)]


def _need(f: tuple[int, int, int]) -> dict[int, int]:
    return {1: 1, 2: f[0], 3: f[1], 4: f[2]}


def core_eleven(squad: list[Player]) -> set[str]:
    """The core: best valid line-up by Ø points (positions respected, best formation).

    Falls back to the top 11 by Ø points if the squad cannot field any formation."""
    by_pos: dict[int, list[Player]] = {}
    for p in squad:
        by_pos.setdefault(p.position, []).append(p)
    for v in by_pos.values():
        v.sort(key=lambda p: p.average_points, reverse=True)
    best: tuple[float, list[Player]] | None = None
    for f in FORMATIONS:
        need = _need(f)
        if any(len(by_pos.get(pos, [])) < n for pos, n in need.items()):
            continue
        xi = [p for pos, n in need.items() for p in by_pos[pos][:n]]
        total = sum(p.average_points for p in xi)
        if best is None or total > best[0]:
            best = (total, xi)
    if best is None:
        xi = sorted(squad, key=lambda p: p.average_points, reverse=True)[: AutoRules.keep_core]
    else:
        xi = best[1]
    return {p.id for p in xi}


def can_add(position: int, counts: dict[int, int]) -> bool:
    """Can one more player of `position` join starters with these counts per position
    in some allowed formation?"""
    return any(
        all(counts.get(pos, 0) + (1 if pos == position else 0) <= n for pos, n in _need(f).items())
        for f in FORMATIONS
    )


def next_deadline(now: datetime | None = None) -> datetime:
    """Next Friday 20:30 Europe/Berlin (today if it is Friday before 20:30)."""
    now = (now or datetime.now(timezone.utc)).astimezone(BERLIN)
    days = (AutoRules.deadline_weekday - now.weekday()) % 7
    candidate = (now + timedelta(days=days)).replace(
        hour=AutoRules.deadline_hour, minute=AutoRules.deadline_minute, second=0, microsecond=0
    )
    if candidate <= now:
        candidate += timedelta(days=7)
    return candidate


def mv_point_day(date: datetime) -> datetime:
    """Date (UTC midnight, like `MVPoint.date`) of the history point valid at `date`.

    The point of day d already holds the value of the 22:00 update on d (checked
    29.11.2026), so before 22:00 the point of the previous day applies."""
    local = date.astimezone(BERLIN)
    day = datetime(local.year, local.month, local.day, tzinfo=timezone.utc)
    if local.hour < AutoRules.market_value_update_hour:
        day -= timedelta(days=1)
    return day


def market_value_at(history: list[MVPoint], date: datetime) -> float | None:
    """Market value valid at a moment from a (sorted ascending) history."""
    cutoff = mv_point_day(date)
    last = None
    for p in history:
        if p.date <= cutoff:
            last = p
        else:
            break
    if last is not None:
        return last.value
    return history[0].value if history else None


def percentile(values: list[float], p: float) -> float | None:
    if not values:
        return None
    s = sorted(values)
    # Swift's .rounded() rounds half away from zero.
    idx = min(len(s) - 1, max(0, math.floor((len(s) - 1) * p + 0.5)))
    return s[idx]


def round_bid(raw: float) -> float:
    """Odd amount just above a round number beats "round" bids of others."""
    return math.ceil(raw / 10_000) * 10_000 + 1_111


def history_with_current(h: list[MVPoint], current: float, now: datetime) -> list[MVPoint]:
    """History with today's market value appended – only if it is a new value.

    Kickbase updates market values once a day at 22:00; before that the current value
    equals the last history point and appending it would fake a "flat" day.
    """
    if current <= 0:
        return h
    if not h:
        return [MVPoint(now, current)]
    last = h[-1]
    if abs(last.value - current) < 1:
        return h
    if last.date.astimezone(BERLIN).date() == now.astimezone(BERLIN).date():
        return h[:-1] + [MVPoint(last.date, current)]
    return h + [MVPoint(now, current)]


# ---- bidder profiles ---------------------------------------------------------


@dataclass
class BidderProfile:
    id: str
    name: str
    samples: int
    median_overpay: float | None
    typical_high_overpay: float | None
    max_overpay: float | None
    buys_per_week: float

    @property
    def is_reliable(self) -> bool:
        return self.samples >= AutoRules.min_samples

    @property
    def expected_overpay(self) -> float:
        value = self.typical_high_overpay if self.is_reliable else None
        return value if value is not None else AutoRules.default_overpay_pct

    @classmethod
    def build(
        cls,
        manager: Manager,
        transfers: list[Transfer],
        history: dict[str, list[MVPoint]],
        now: datetime,
    ) -> BidderProfile:
        buys = [t for t in transfers if t.buyer_id == manager.id]
        ratios: list[float] = []
        for t in buys:
            h = history.get(t.player_id)
            if not h:
                continue
            mv = market_value_at(h, t.date)
            if mv and mv > 0:
                ratios.append((t.price / mv - 1) * 100)
        if transfers:
            oldest = min(t.date for t in transfers)
            weeks = max(1.0, (now - oldest).total_seconds() / (7 * 86_400))
            per_week = len(buys) / weeks
        else:
            per_week = 0.0
        return cls(
            id=manager.id,
            name=manager.name,
            samples=len(ratios),
            median_overpay=percentile(ratios, 0.5),
            typical_high_overpay=percentile(ratios, 0.75),
            max_overpay=max(ratios) if ratios else None,
            buys_per_week=per_week,
        )


@dataclass(frozen=True)
class MarketPremium:
    pct: float  # premium above the market value needed to win (percent, without margin)
    samples: int
    window_days: int  # 0 = all earlier buys (window had too few)

    @property
    def basis(self) -> str:
        if self.samples == 0:
            return "Standardwert"
        span = f"{self.window_days} Tage" if self.window_days else "alle"
        return f"{int(AutoRules.win_probability * 100)}-%-Wert aus {self.samples} Konkurrenzkäufen ({span})"


class PremiumModel:
    """What rivals paid above the market value valid at the purchase – moving with time.

    `at(date)` only uses buys before `date`, so the backtest sees what was known then."""

    def __init__(self, transfers: list[Transfer], history: dict[str, list[MVPoint]], my_user_id: str):
        buys: list[tuple[datetime, float]] = []
        for t in transfers:
            if not t.buyer_id or t.buyer_id == my_user_id:
                continue
            h = history.get(t.player_id)
            mv = market_value_at(h, t.date) if h else None
            if mv and mv > 0:
                buys.append((t.date, (t.price / mv - 1) * 100))
        self._buys = sorted(buys, key=lambda b: b[0])
        self._cache: dict[datetime, MarketPremium] = {}

    def at(self, date: datetime) -> MarketPremium:
        cached = self._cache.get(date)
        if cached is not None:
            return cached
        start = date - timedelta(days=AutoRules.premium_window_days)
        before = [r for d, r in self._buys if d < date]
        recent = [r for d, r in self._buys if start <= d < date]
        if len(recent) >= AutoRules.min_premium_samples:
            result = MarketPremium(
                percentile(recent, AutoRules.win_probability) or 0.0, len(recent), AutoRules.premium_window_days
            )
        elif len(before) >= AutoRules.min_samples:
            result = MarketPremium(percentile(before, AutoRules.win_probability) or 0.0, len(before), 0)
        else:
            result = MarketPremium(AutoRules.default_overpay_pct, 0, 0)
        self._cache[date] = result
        return result


def market_value_updates(start: datetime, end: datetime) -> int:
    """Number of daily 22:00 market value updates in (start, end]."""
    if end <= start:
        return 0
    day = start.astimezone(BERLIN).date()
    last = end.astimezone(BERLIN).date()
    count = 0
    while day <= last:
        update = datetime(day.year, day.month, day.day, AutoRules.market_value_update_hour, tzinfo=BERLIN)
        if start < update <= end:
            count += 1
        day += timedelta(days=1)
    return count


def expected_market_value(p: Player, daily_gain: float, now: datetime) -> float:
    """Market value valid when the listing ends: + the daily trend for every 22:00 update
    before then (bids are compared with the value at expiry)."""
    if p.expires_at is None:
        return p.market_value
    return max(0.0, p.market_value + market_value_updates(now, p.expires_at) * daily_gain)


# ---- trend -------------------------------------------------------------------

STEADY_RISE = "stabiler Anstieg"
REVERSAL = "Trendumkehr"
NO_PATTERN = "kein Muster"
VALUE_BUY = "Wertkauf"


@dataclass(frozen=True)
class TrendEvaluation:
    pattern: str
    trough: float | None
    drop_before_trough_pct: float | None
    current: float
    daily_gain: float
    momentum_pct: float
    rising_days: int
    peak: float | None
    peak_date: datetime | None
    expected_sale: float

    @classmethod
    def evaluate(cls, points: list[MVPoint]) -> TrendEvaluation | None:
        """points: daily history, ascending; the last point is "today"."""
        v = [p.value for p in points]
        n = len(v)
        back = int(AutoRules.momentum_days)
        if n < max(6, back + 1) or v[-1] <= 0:
            return None
        current = v[-1]

        base = v[n - 1 - back]
        daily_gain = (current - base) / back
        momentum_pct = (current / base - 1) * 100 if base > 0 else 0.0
        rising_days = sum(1 for i in range(n - 5, n) if v[i] > v[i - 1])

        # Trend reversal: recent bottom, clear fall before it, rising every day since.
        pattern = (
            STEADY_RISE
            if rising_days >= AutoRules.min_rising_days and momentum_pct > 0
            else NO_PATTERN
        )
        trough = None
        drop = None
        window = min(AutoRules.reversal_window, n - 1)
        if n >= 12:
            # first index of the minimum (Swift min(by:) keeps the first)
            t = min(range(n - window, n), key=lambda i: v[i])
            if (
                n - 1 - t >= AutoRules.reversal_min_rises
                and all(v[i] > v[i - 1] for i in range(t + 1, n))
                and t > max(0, t - 10)
                and v[t] > 0
            ):
                before = max(v[max(0, t - 10) : t])
                fell = (before / v[t] - 1) * 100
                if fell >= AutoRules.reversal_min_drop_pct:
                    trough = v[t]
                    drop = fell
                    if pattern == NO_PATTERN:
                        pattern = REVERSAL
                        daily_gain = (current - v[t]) / (n - 1 - t)

        # Walk back to the start of the current rising phase (small dips tolerated).
        start = n - 1
        while start > 0 and v[start - 1] <= v[start] * (1 + AutoRules.rise_tolerance_pct / 100):
            start -= 1
        peak = None
        peak_date = None
        look_from = max(0, start - AutoRules.peak_lookback_days)
        if start > 0 and look_from < start:
            # first index of the maximum (like Swift's max(by:))
            idx = look_from
            for i in range(look_from, start):
                if v[i] > v[idx]:
                    idx = i
            peak = v[idx]
            peak_date = points[idx].date

        projected = current + max(0.0, daily_gain) * AutoRules.hold_days
        if peak is None:
            expected_sale = current
        else:
            expected_sale = min(peak, projected) if peak > current else current
        return cls(
            pattern=pattern,
            trough=trough,
            drop_before_trough_pct=drop,
            current=current,
            daily_gain=daily_gain,
            momentum_pct=momentum_pct,
            rising_days=rising_days,
            peak=peak,
            peak_date=peak_date,
            expected_sale=expected_sale,
        )


def fmt_mio(value: float) -> str:
    return f"{value / 1_000_000:.1f}".replace(".", ",") + " Mio. €"


def fmt_signed_eur(value: float) -> str:
    sign = "+" if value >= 0 else "−"
    return f"{sign}{abs(value):,.0f} €".replace(",", ".")


def bid_check(t: TrendEvaluation, bid: float, is_fit: bool) -> tuple[bool, float | str]:
    """(True, profit) or (False, reason) – the buy rules shared by planning and backtest."""
    if not is_fit:
        return False, "nicht fit"
    if t.pattern == NO_PATTERN:
        return False, (
            f"weder stabiler Anstieg ({t.rising_days}/5 Tage) noch Trendumkehr"
            if t.daily_gain > 0
            else "kein Aufwärtstrend"
        )
    if t.peak is None:
        return False, "zu wenig Verlauf für einen Hochpunkt"
    if t.peak <= t.current:
        return False, f"liegt schon über dem letzten Hochpunkt ({fmt_mio(t.peak)})"
    profit = t.expected_sale - bid
    required = max(AutoRules.min_profit, bid * AutoRules.min_profit_pct / 100)
    if profit < required:
        return False, f"Gewinn bis Hochpunkt zu klein ({fmt_signed_eur(profit)})"
    return True, profit


def value_bid(p: Player) -> float:
    return round_bid(max(p.market_value * (1 + AutoRules.value_buy_bid_pct / 100), p.effective_price))


def value_check(h: list[MVPoint], bid: float, is_fit: bool) -> tuple[float, float] | None:
    """Value buy: MV < 2 Mio., ≥ 5 % up since the last update, value after `hold_days` (last gain
    continued) ≥ bid + 5 %. Points do not matter. Returns (expected sale, profit) or None."""
    if not is_fit or len(h) < 2 or h[-2].value <= 0:
        return None
    cur, prev = h[-1].value, h[-2].value
    if cur >= AutoRules.value_buy_max_mv or (cur / prev - 1) * 100 < AutoRules.value_buy_min_rise_pct:
        return None
    expected = cur + (cur - prev) * AutoRules.hold_days
    profit = expected - bid
    return (expected, profit) if profit >= bid * AutoRules.min_profit_pct / 100 else None


# ---- backtest ----------------------------------------------------------------


@dataclass
class BacktestStats:
    signals: int = 0
    wins: int = 0
    total_profit_pct: float = 0.0
    target_reached: int = 0

    @property
    def hit_rate(self) -> float:
        return self.wins / self.signals * 100 if self.signals else 0.0

    @property
    def avg_profit_pct(self) -> float:
        return self.total_profit_pct / self.signals if self.signals else 0.0

    def add(self, bid: float, sold: float, target: float) -> None:
        self.signals += 1
        if sold > bid:
            self.wins += 1
        if sold >= target:
            self.target_reached += 1
        self.total_profit_pct += (sold / bid - 1) * 100


@dataclass
class BacktestResult:
    all: BacktestStats = field(default_factory=BacktestStats)
    steady: BacktestStats = field(default_factory=BacktestStats)
    reversal: BacktestStats = field(default_factory=BacktestStats)

    @classmethod
    def run(cls, histories: list[list[MVPoint]], premiums: PremiumModel) -> BacktestResult:
        """The premium moves with time: on day d only rival buys before d count."""
        r = cls()
        hold = int(AutoRules.hold_days)
        for h in histories:
            if len(h) <= 30:
                continue
            first_day = max(10, len(h) - AutoRules.backtest_days)
            for d in range(first_day, len(h) - hold):
                t = TrendEvaluation.evaluate(h[: d + 1])
                if t is None:
                    continue
                premium = premiums.at(h[d].date).pct + AutoRules.bid_margin_pct
                bid = round_bid(t.current * (1 + premium / 100))
                ok, _ = bid_check(t, bid, True)
                if not ok:
                    continue
                sold = h[d + hold].value
                r.all.add(bid, sold, t.expected_sale)
                (r.reversal if t.pattern == REVERSAL else r.steady).add(bid, sold, t.expected_sale)
        return r


# ---- plan --------------------------------------------------------------------


@dataclass
class BuyProposal:
    player: Player
    bid: float
    momentum_pct: float
    competitor_pct: float
    premium_basis: str
    expected_gain: float
    trend: TrendEvaluation
    after_deadline: bool

    @property
    def bid_over_mv_pct(self) -> float:
        mv = self.player.market_value
        return (self.bid / mv - 1) * 100 if mv > 0 else 0.0


@dataclass
class SaleProposal:
    player: Player
    expected_proceeds: float
    gain_pct: float
    gain_basis: str


@dataclass
class SkippedCandidate:
    player: Player
    reason: str


@dataclass
class AutoPlan:
    buys: list[BuyProposal] = field(default_factory=list)
    skipped: list[SkippedCandidate] = field(default_factory=list)
    sales: list[SaleProposal] = field(default_factory=list)
    global_limit: float = 0.0
    debt_limit: float = 0.0
    all_open_bids: float = 0.0
    open_bids: float = 0.0
    deadline: datetime = field(default_factory=next_deadline)
    budget_after_sales: float = 0.0
    committed_budget: float = 0.0
    competitor_pct: float = AutoRules.default_overpay_pct
    premium_basis: str = "–"
    # Daily market value trend of market players (for the value at expiry).
    daily_gain: dict[str, float] = field(default_factory=dict)
    backtest: BacktestResult = field(default_factory=BacktestResult)
    created: datetime = field(default_factory=lambda: datetime.now(timezone.utc))

    def recommended_bid(self, p: Player) -> float:
        """Premium on the market value valid at expiry (listings ending after 22:00 see the
        next update), never below the asking price."""
        mv = expected_market_value(p, self.daily_gain.get(p.id, 0.0), self.created)
        return round_bid(
            max(mv * (1 + (self.competitor_pct + AutoRules.bid_margin_pct) / 100), p.effective_price)
        )

    @property
    def total_bids(self) -> float:
        return sum(b.bid for b in self.buys)

    @property
    def buys_id(self) -> str:
        return _hash("B", [f"{b.player.id}:{int(b.bid)}" for b in self.buys])

    @property
    def sales_id(self) -> str:
        return _hash("S", [s.player.id for s in self.sales])


def _hash(prefix: str, parts: list[str]) -> str:
    if not parts:
        return ""
    digest = hashlib.sha1("|".join(sorted(parts)).encode()).hexdigest()[:8]
    return f"{prefix}{digest}"


def make_plan(
    *,
    budget: float,
    squad: list[Player],
    market: list[Player],
    my_user_id: str,
    transfers: list[Transfer],
    profiles: list[BidderProfile],
    history: dict[str, list[MVPoint]],
    backtest: BacktestResult | None = None,
    now: datetime | None = None,
) -> AutoPlan:
    """Same logic as AutoPlanner.plan in the macOS app. Read-only."""
    now = now or datetime.now(timezone.utc)
    plan = AutoPlan(created=now)
    plan.deadline = next_deadline(now)
    far = datetime.max.replace(tzinfo=timezone.utc)

    # Open bids that may still win before the deadline count as already spent.
    plan.open_bids = sum(
        p.my_offer_price for p in market if p.my_offer_price and (p.expires_at or far) <= plan.deadline
    )
    committed = budget - plan.open_bids
    plan.committed_budget = committed

    team_value = sum(p.market_value for p in squad)
    plan.debt_limit = team_value * AutoRules.max_debt_share_of_team_value
    plan.all_open_bids = sum(p.my_offer_price for p in market if p.my_offer_price)
    plan.global_limit = max(0.0, budget - plan.all_open_bids + plan.debt_limit)

    # Premium needed to beat the rivals: what they paid recently (all of them, moving).
    premiums = PremiumModel(transfers, history, my_user_id)
    market_premium = premiums.at(now)
    plan.competitor_pct = market_premium.pct
    plan.premium_basis = market_premium.basis

    pending = [p for p in market if p.my_offer_price is not None]
    squad_count = len(squad) + len(pending)
    per_club: dict[str, int] = {}
    for p in squad + pending:
        per_club[p.team_id] = per_club.get(p.team_id, 0) + 1
    global_remaining = plan.global_limit

    plan.backtest = backtest or BacktestResult.run(list(history.values()), premiums)

    evaluated = []
    for p in market:
        if p.seller_user_id == my_user_id or p.market_value <= 0:
            continue
        h = history_with_current(history.get(p.id, []), p.market_value, now)
        t = TrendEvaluation.evaluate(h)
        if t is None:
            plan.skipped.append(SkippedCandidate(p, "kein Marktwertverlauf"))
            continue
        plan.daily_gain[p.id] = t.daily_gain
        bid = plan.recommended_bid(p)
        check = bid_check(t, bid, p.is_fit)
        # shortcut: value buys are not in the backtest yet, add them if the rule stays.
        if not check[0] and (v := value_check(h, value_bid(p), p.is_fit)):
            bid = value_bid(p)
            t = replace(t, pattern=VALUE_BUY, expected_sale=v[0])
            check = (True, v[1])
        evaluated.append((p, t, bid, check))
    evaluated.sort(key=lambda e: e[3][1] if e[3][0] else -math.inf, reverse=True)

    open_bid_ids = {p.id for p in pending}
    for p, trend, bid, (ok, result) in evaluated:
        if not ok:
            plan.skipped.append(SkippedCandidate(p, str(result)))
            continue
        ends = p.expires_at or far
        after_deadline = ends > plan.deadline

        # Only bid on the day the listing ends: by then the trend is more reliable.
        ends_today = (
            p.expires_at is not None
            and p.expires_at.astimezone(BERLIN).date() == now.astimezone(BERLIN).date()
        )

        if p.id in open_bid_ids:
            plan.skipped.append(SkippedCandidate(p, "Du hast schon geboten"))
        elif not ends_today:
            plan.skipped.append(SkippedCandidate(p, "Angebot endet nicht heute"))
        elif squad_count >= AutoRules.max_squad_size:
            plan.skipped.append(SkippedCandidate(p, f"Kader voll ({AutoRules.max_squad_size})"))
        elif per_club.get(p.team_id, 0) >= AutoRules.max_per_club:
            plan.skipped.append(
                SkippedCandidate(p, f"Schon {AutoRules.max_per_club} Spieler dieses Vereins")
            )
        elif bid > global_remaining:
            pct = int(AutoRules.max_debt_share_of_team_value * 100)
            plan.skipped.append(SkippedCandidate(p, f"Über der Minus-Grenze (−{pct} % Teamwert)"))
        else:
            plan.buys.append(
                BuyProposal(
                    player=p,
                    bid=bid,
                    momentum_pct=trend.momentum_pct,
                    competitor_pct=plan.competitor_pct,
                    premium_basis=plan.premium_basis,
                    expected_gain=float(result),
                    trend=trend,
                    after_deadline=after_deadline,
                )
            )
            squad_count += 1
            per_club[p.team_id] = per_club.get(p.team_id, 0) + 1
            global_remaining -= bid
    plan.buys.sort(key=lambda b: b.expected_gain, reverse=True)

    # Friday balance: sell the players outside the best line-up (Ø points) first.
    core = core_eleven(squad)

    plan.sales = sale_proposals(
        budget=committed,
        squad=squad,
        core=core,
        my_user_id=my_user_id,
        transfers=transfers,
        history=history,
        now=now,
    )
    plan.budget_after_sales = committed + sum(s.expected_proceeds for s in plan.sales)
    return plan


def sale_proposals(
    *,
    budget: float,
    squad: list[Player],
    core: set[str],
    my_user_id: str,
    transfers: list[Transfer],
    history: dict[str, list[MVPoint]],
    now: datetime,
) -> list[SaleProposal]:
    """Weakest players with the best value gain, until the budget is ≥ 0."""
    if budget >= 0:
        return []

    last_buy: dict[str, Transfer] = {}
    for t in transfers:
        if t.buyer_id != my_user_id:
            continue
        if t.player_id not in last_buy or t.date > last_buy[t.player_id].date:
            last_buy[t.player_id] = t
    week_ago = now - timedelta(days=7)

    def gain(p: Player) -> tuple[float, str]:
        g = p.gain_since_purchase
        if g is not None and p.market_value - g > 0:
            return g / (p.market_value - g) * 100, "seit Kauf"
        t = last_buy.get(p.id)
        if t and t.price > 0:
            return (p.market_value / t.price - 1) * 100, "ggü. Kaufpreis"
        h = history.get(p.id)
        if h:
            then = market_value_at(h, week_ago)
            if then and then > 0:
                return (p.market_value / then - 1) * 100, "7 Tage"
        return 0.0, "unbekannt"

    by_points = [p.id for p in sorted(squad, key=lambda p: p.average_points)]
    by_gain = [p.id for p in sorted(squad, key=lambda p: gain(p)[0], reverse=True)]

    def rank(p: Player) -> int:
        return by_points.index(p.id) + by_gain.index(p.id)

    ordered = sorted((p for p in squad if p.id not in core), key=rank) + sorted(
        (p for p in squad if p.id in core), key=rank
    )

    result: list[SaleProposal] = []
    balance = budget
    per_position: dict[int, int] = {}
    for p in squad:
        per_position[p.position] = per_position.get(p.position, 0) + 1
    for p in ordered:
        if balance >= 0:
            break
        minimum = AutoRules.min_per_position.get(p.position, 0)
        if per_position.get(p.position, 0) <= minimum:
            continue
        per_position[p.position] -= 1
        proceeds = p.market_value * AutoRules.kickbase_sale_factor
        g = gain(p)
        result.append(SaleProposal(p, proceeds, g[0], g[1]))
        balance += proceeds
    return result


# ---- injury warning -------------------------------------------------------------
# Same as InjuryAlert in AutoTransfer.swift. Kickbase updates market values at 22:00;
# an injured player usually loses value from the next update on, so selling before
# 22:00 still brings today's market value (100 % on a sale to Kickbase).

INJURED_STATUS = 1  # `st` 1 = verletzt


@dataclass
class InjuryAlert:
    player: Player
    proceeds: float
    sellable: bool
    reason: str  # why a sale is not possible, otherwise ""
    in_core: bool  # among the best 11 by Ø points


def injury_alerts(squad: list[Player], known_injured: set[str]) -> list[InjuryAlert]:
    """Own players newly reported injured since the last check (`known_injured`)."""
    by_avg = sorted(squad, key=lambda p: p.average_points, reverse=True)
    core = core_eleven(squad)
    per_position: dict[int, int] = {}
    for p in squad:
        per_position[p.position] = per_position.get(p.position, 0) + 1
    result: list[InjuryAlert] = []
    for p in by_avg:
        if p.status != INJURED_STATUS or p.id in known_injured:
            continue
        minimum = AutoRules.min_per_position.get(p.position, 0)
        sellable = per_position.get(p.position, 0) > minimum
        # Two injured players of one position must not both be sold below the minimum.
        if sellable:
            per_position[p.position] -= 1
        reason = "" if sellable else f"Mindestbesetzung ({minimum} {p.position_name})"
        result.append(
            InjuryAlert(p, p.market_value * AutoRules.kickbase_sale_factor, sellable, reason, p.id in core)
        )
    return result


def injured_ids(squad: list[Player]) -> set[str]:
    return {p.id for p in squad if p.status == INJURED_STATUS}


# ---- points forecast ---------------------------------------------------------------
# Same as PointsForecast in AutoTransfer.swift. Transparent rule of thumb, no machine
# learning: half season average, half form of the last 4 matchdays, scaled by how often
# the player played (half recent appearances, half season starting-XI rate `smc`/`smdc`),
# the opponent's table position and home advantage.


class ForecastRules:
    form_window = 4  # completed matchdays
    opponent_spread = 0.20  # last-placed opponent +20 %, leader −20 %
    home_factor = 1.05
    away_factor = 0.95
    stricken_factor = 0.5  # `st` 2 angeschlagen
    league_size = 18
    # Upgrade buys: forecast must beat the weakest starter of the same position by this much.
    upgrade_min_gain = 20.0


@dataclass(frozen=True)
class Fixture:
    opponent_id: str
    home: bool


def forecast_points(
    player: Player, form: PlayerForm | None, fixture: Fixture | None, table_place: dict[str, int]
) -> float:
    """Expected points of `player` on the next matchday (0 if he cannot play)."""
    if fixture is None:
        return 0.0
    if player.status == 2:
        status_factor = ForecastRules.stricken_factor
    elif player.status != 0:
        return 0.0
    else:
        status_factor = 1.0
    avg = form.average_points if form and form.average_points else player.average_points
    recent = list(form.recent) if form else []
    # ph[0] = current matchday; "not played" there usually means "not yet played".
    if recent and recent[0] is None:
        recent = recent[1:]
    window = recent[: ForecastRules.form_window]
    played = [x for x in window if x is not None]
    if window:
        share = len(played) / len(window)
        # No recent games: the low share already says so – keep the season average as base
        # (otherwise e.g. a starter back from injury would always be forecast 0).
        base = 0.5 * avg + 0.5 * (sum(played) / len(played)) if played else avg
    else:
        share, base = 1.0, avg
    rate = form.start_rate if form else None
    if rate is not None:
        share = rate if not window else 0.5 * share + 0.5 * rate
    place = table_place.get(fixture.opponent_id)
    mid = (ForecastRules.league_size + 1) / 2
    opponent = (
        1 + ForecastRules.opponent_spread * (place - mid) / (ForecastRules.league_size - mid)
        if place
        else 1.0
    )
    venue = ForecastRules.home_factor if fixture.home else ForecastRules.away_factor
    return max(0.0, base * share * opponent * venue * status_factor)


@dataclass
class UpgradeProposal:
    player: Player
    bid: float
    forecast: float
    # Starter being replaced – or, for a free starting slot, the bench player who would
    # fill it otherwise (None: nobody, the slot stays empty).
    replaces: Player | None
    replaces_forecast: float
    fills_gap: bool  # fills a free slot of an incomplete starting eleven
    after_deadline: bool

    @property
    def gain(self) -> float:
        return self.forecast - self.replaces_forecast

    @property
    def replaces_name(self) -> str:
        if self.replaces is None:
            return "leerem Startelf-Platz"
        return f"Bankspieler {self.replaces.full_name}" if self.fills_gap else self.replaces.full_name


def upgrade_proposals(
    *,
    plan: AutoPlan,
    squad: list[Player],
    market: list[Player],
    my_user_id: str,
    forecasts: dict[str, float],
    now: datetime,
) -> list[UpgradeProposal]:
    """Market players that clearly beat my weakest starter of the same position, or fill a free
    slot of an incomplete starting eleven better than my best bench player (sporting buys).

    Same budget rules as the trading buys (debt limit, squad size,
    club limit, only on the listing's last day). Read-only.
    """
    far = datetime.max.replace(tzinfo=timezone.utc)
    starters = [p for p in squad if p.lineup_slot is not None]
    bench = [p for p in squad if p.lineup_slot is None]
    counts: dict[int, int] = {}
    for p in starters:
        counts[p.position] = counts.get(p.position, 0) + 1
    free_slots = max(0, AutoRules.keep_core - len(starters))
    taken = {b.player.id for b in plan.buys}
    global_remaining = plan.global_limit - plan.total_bids
    squad_count = len(squad) + len(plan.buys)
    per_club: dict[str, int] = {}
    for p in [*squad, *(b.player for b in plan.buys)]:
        per_club[p.team_id] = per_club.get(p.team_id, 0) + 1
    today = now.astimezone(BERLIN).date()

    def fc(p: Player) -> float:
        return forecasts.get(p.id, 0.0)

    # Best bench player that could take a free slot anyway (any position that fits a formation).
    filler = None
    if free_slots > 0:
        for b in bench:  # first of equal maxima, like Swift's max(by:)
            if can_add(b.position, counts) and (filler is None or fc(b) > fc(filler)):
                filler = b

    candidates: list[tuple[float, Player, Player | None, bool]] = []
    for p in market:
        if p.id in taken or p.my_offer_price or p.seller_user_id == my_user_id or not p.is_fit:
            continue
        if p.expires_at is None or p.expires_at.astimezone(BERLIN).date() != today:
            continue
        best: tuple[float, Player | None, bool] | None = None
        same = [s for s in starters if s.position == p.position]
        if same:
            weakest = min(same, key=fc)
            best = (fc(p) - fc(weakest), weakest, False)
        if free_slots > 0 and can_add(p.position, counts):
            gain = fc(p) - (fc(filler) if filler else 0.0)
            if best is None or gain > best[0]:
                best = (gain, filler, True)
        if best is not None and best[0] >= ForecastRules.upgrade_min_gain:
            candidates.append((best[0], p, best[1], best[2]))

    result: list[UpgradeProposal] = []
    replaced: set[str] = set()
    for _gain, p, rep, gap in sorted(candidates, key=lambda c: c[0], reverse=True):
        if gap:
            if free_slots <= 0 or not can_add(p.position, counts):
                continue
        elif rep is not None and rep.id in replaced:
            continue
        bid = plan.recommended_bid(p)
        after_deadline = (p.expires_at or far) > plan.deadline
        if squad_count >= AutoRules.max_squad_size or per_club.get(p.team_id, 0) >= AutoRules.max_per_club:
            continue
        if bid > global_remaining:
            continue
        result.append(
            UpgradeProposal(p, bid, fc(p), rep, fc(rep) if rep else 0.0, gap, after_deadline)
        )
        if gap:
            free_slots -= 1
            counts[p.position] = counts.get(p.position, 0) + 1
        elif rep is not None:
            replaced.add(rep.id)
        squad_count += 1
        per_club[p.team_id] = per_club.get(p.team_id, 0) + 1
        global_remaining -= bid
    return result


# ---- sell signals: injured / doubtful players and falling market value ------------------
# Same as TrendSale in AutoTransfer.swift.
# 1. Injured (`st` 1) or doubtful (`st` 2) players: always, immediately, also in the best 11.
#    Not sellable if the minimum per position would be broken (still listed, with reason).
# 2. Players outside the best 11 whose market value has fallen two days in a row and is
#    clearly below its recent peak.

SELL_INJURED = "verletzt"
SELL_DOUBTFUL = "angeschlagen"
SELL_FALLING = "abwaertstrend"


class TrendSaleRules:
    falling_days = 2
    peak_lookback_days = 14
    min_drop_pct = 3.0
    status_signals = (1, 2)  # `st` 1 verletzt, 2 angeschlagen


@dataclass
class TrendSale:
    player: Player
    kind: str  # SELL_INJURED / SELL_DOUBTFUL / SELL_FALLING
    proceeds: float
    drop_pct: float  # below the peak of the last 14 days (falling only)
    peak: float | None
    peak_date: datetime | None
    sellable: bool = True
    reason: str = ""  # why a sale is not possible, otherwise ""

    @property
    def value(self) -> float:
        """Current market value (= proceeds on a sale to Kickbase)."""
        return self.player.market_value

    @property
    def profit(self) -> float | None:
        """Gain or loss since purchase (`mvgl`), None if Kickbase does not say."""
        return self.player.gain_since_purchase


def trend_sales(squad: list[Player], history: dict[str, list[MVPoint]], now: datetime) -> list[TrendSale]:
    by_avg = sorted(squad, key=lambda p: p.average_points, reverse=True)
    core = core_eleven(squad)
    per_position: dict[int, int] = {}
    for p in squad:
        per_position[p.position] = per_position.get(p.position, 0) + 1
    result: list[TrendSale] = []
    # 1. Status signals (injured first, then doubtful; weakest Ø first within a status).
    for st in TrendSaleRules.status_signals:
        for p in reversed(by_avg):
            if p.status != st or p.on_market:
                continue
            minimum = AutoRules.min_per_position.get(p.position, 0)
            sellable = per_position.get(p.position, 0) > minimum
            result.append(
                TrendSale(
                    p,
                    SELL_INJURED if st == 1 else SELL_DOUBTFUL,
                    p.market_value * AutoRules.kickbase_sale_factor,
                    0.0,
                    None,
                    None,
                    sellable,
                    "" if sellable else f"Mindestbesetzung ({minimum} {p.position_name})",
                )
            )
            if sellable:
                per_position[p.position] -= 1
    # 2. Falling market value.
    flagged = {t.player.id for t in result}
    falling: list[TrendSale] = []
    for p in squad:
        if p.id in core or p.on_market or p.id in flagged:
            continue
        if per_position.get(p.position, 0) <= AutoRules.min_per_position.get(p.position, 0):
            continue
        h = history_with_current(history.get(p.id, []), p.market_value, now)
        n = TrendSaleRules.falling_days
        if len(h) < n + 2:
            continue
        tail = [x.value for x in h[-(n + 1):]]
        if not all(b < a for a, b in zip(tail, tail[1:])):
            continue
        window = h[-TrendSaleRules.peak_lookback_days:]
        peak = max(window, key=lambda x: x.value)
        drop = (1 - h[-1].value / peak.value) * 100 if peak.value > 0 else 0.0
        if drop < TrendSaleRules.min_drop_pct:
            continue
        falling.append(
            TrendSale(p, SELL_FALLING, p.market_value * AutoRules.kickbase_sale_factor, drop, peak.value, peak.date)
        )
        per_position[p.position] -= 1
    return result + sorted(falling, key=lambda t: t.drop_pct, reverse=True)


# ---- achievement bonuses ----------------------------------------------------------
# Same as Bonuses in AutoTransfer.swift. Kickbase help "Welche Erfolge gibt es"
# (Nov. 2026): bonus cash for a transfer profit (bought and sold again via the market,
# drafted players do not count) and for a single player's points on a matchday.
# Only the highest tier counts here (conservative: whether tiers add up is not documented).

TRANSFER_BONUSES = ((3_000_000.0, 250_000.0), (5_000_000.0, 500_000.0), (10_000_000.0, 1_000_000.0), (25_000_000.0, 2_000_000.0))
# A tier counts as "in reach" when this much profit is still missing.
BONUS_REACH = 1_500_000.0
POINT_BONUSES = ((200.0, 100_000.0), (300.0, 500_000.0), (400.0, 1_000_000.0), (500.0, 2_000_000.0))


def _tier(value: float, tiers: tuple[tuple[float, float], ...]) -> float:
    return max((bonus for threshold, bonus in tiers if value >= threshold), default=0.0)


def transfer_bonus(profit: float) -> float:
    return _tier(profit, TRANSFER_BONUSES)


def point_bonus(points: float) -> float:
    return _tier(points, POINT_BONUSES)


def next_transfer_bonus(profit: float) -> tuple[float, float] | None:
    """(missing profit, bonus) of the next tier not reached yet, None above the top tier."""
    return next(((t - profit, b) for t, b in TRANSFER_BONUSES if profit < t), None)


def expected_point_bonus(form: PlayerForm | None) -> float:
    """Average point bonus per matchday over the last completed matchdays (not played = 0)."""
    recent = list(form.recent) if form else []
    if recent and recent[0] is None:  # ph[0] = current matchday, usually not played yet
        recent = recent[1:]
    window = recent[: ForecastRules.form_window]
    if not window:
        return 0.0
    return sum(point_bonus(x or 0.0) for x in window) / len(window)


@dataclass
class PlayerBonus:
    player: Player
    mine: bool
    profit: float | None  # market value − own purchase price (None: not bought on the market)
    on_sale: float  # bonus if sold now (100 % MV to Kickbase)
    next_gap: float | None  # profit still missing for the next tier
    next_bonus: float | None
    expected_points_bonus: float  # Ø € per matchday from single-player points

    @property
    def interesting(self) -> bool:
        in_reach = self.next_gap is not None and self.next_gap <= BONUS_REACH
        return self.on_sale > 0 or in_reach or self.expected_points_bonus > 0


def player_bonuses(
    squad: list[Player],
    market: list[Player],
    my_user_id: str,
    transfers: list[Transfer],
    forms: dict[str, PlayerForm],
) -> list[PlayerBonus]:
    """Bonus outlook for the own squad (transfer profit + points) and market players
    (points only). Squad players without an own buy (drafted) get no transfer bonus."""
    last_buy: dict[str, Transfer] = {}
    for t in transfers:
        if t.buyer_id == my_user_id and (t.player_id not in last_buy or t.date > last_buy[t.player_id].date):
            last_buy[t.player_id] = t
    result: list[PlayerBonus] = []
    for p in squad:
        t = last_buy.get(p.id)
        profit = p.market_value * AutoRules.kickbase_sale_factor - t.price if t and t.price > 0 else None
        nxt = next_transfer_bonus(profit) if profit is not None else None
        result.append(
            PlayerBonus(
                p, True, profit,
                transfer_bonus(profit) if profit is not None else 0.0,
                nxt[0] if nxt else None, nxt[1] if nxt else None,
                expected_point_bonus(forms.get(p.id)),
            )
        )
    owned = {p.id for p in squad}
    for p in market:
        if p.id in owned:
            continue
        e = expected_point_bonus(forms.get(p.id))
        if e > 0:
            result.append(PlayerBonus(p, False, None, 0.0, None, None, e))
    return sorted(
        (b for b in result if b.interesting),
        key=lambda b: (not b.mine, -(b.on_sale + b.expected_points_bonus), b.next_gap if b.next_gap is not None else math.inf),
    )
