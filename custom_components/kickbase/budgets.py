"""Estimated transfer budgets of the other managers (HA only).

Kickbase never shows other managers' budgets. After a reset everybody starts with the same
budget (the anchor), so: budget = start + sales − purchases since the anchor + bonuses.
Bonuses are derived per manager from his own data (same as RivalBudgets.swift):
- daily login bonus (assumed claimed every day by everybody),
- matchday achievements from the matchday records: win, 500/1.000/1.500/2.000 points, best single
  player 200/300/400/500 points (highest tier only, kickbasekumpel live check), MVP (best player
  of all league lineups), Tormaschine (most goals of the lineup, from season goals `g` before and
  after the matchday),
- transfer profit achievements (sale minus own buy after the anchor, 3/5/10/25 Mio.),
- Transfer King bronze (50 transfers in the season).
Not derivable or already paid before a soft reset (achievements are kept): team value and season
point tiers, „Glückliches Händchen“, first deal, profile achievements, admin bonuses. Our own real
budget shows how far the model is off (`deviation`).
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date, datetime, timezone

from .lineup import Matchday
from .models import Manager, ManagerTransferEntry
from .planner import AutoRules, point_bonus, transfer_bonus

DAILY_BONUS = 100_000.0  # € per day for opening the app (user, 14.12.2026)
DAILY_RAMP = 10  # after a reset: day 1 10.000 €, day 2 20.000 € … from day 10 100.000 € (user, 23.12.2026)


def daily_bonus_total(days: int) -> float:
    """Login bonus summed over `days` days since the reset, with the ramp-up."""
    ramp = min(days, DAILY_RAMP)
    return DAILY_BONUS / DAILY_RAMP * ramp * (ramp + 1) / 2 + DAILY_BONUS * max(days - DAILY_RAMP, 0)
MATCHDAY_WIN = 1_000_000.0
MVP_BONUS = 1_000_000.0
GOAL_MACHINE = 250_000.0
# Kickbase help (Gold 500.000 €); bronze 500 points from the API catalog (kickbasekumpel).
TEAM_POINT_BONUSES = ((500.0, 100_000.0), (1000.0, 250_000.0), (1500.0, 500_000.0), (2000.0, 1_000_000.0))
TRANSFER_KING = (50, 250_000.0)  # transfers (buys + sales) in a season


@dataclass(frozen=True)
class MatchdayRecord:
    """A finished matchday after the anchor, recorded from the ranking (`mdp`, `lp`)."""

    day: int
    points: dict[str, float]  # manager id → matchday points
    best_player: dict[str, float]  # manager id → best single player points in his lineup
    goals: dict[str, float] = field(default_factory=dict)  # manager id → goals of his lineup

    def to_dict(self) -> dict:
        return {"day": self.day, "points": self.points, "best_player": self.best_player, "goals": self.goals}

    @classmethod
    def from_dict(cls, d: dict) -> MatchdayRecord:
        return cls(
            int(d["day"]),
            dict(d.get("points") or {}),
            dict(d.get("best_player") or {}),
            dict(d.get("goals") or {}),
        )


def season_start(at: datetime) -> datetime:
    """1 July of the Bundesliga season `at` belongs to (UTC)."""
    year = at.year if at.month >= 7 else at.year - 1
    return datetime(year, 7, 1, tzinfo=timezone.utc)


def record_window(matchdays: list[Matchday], anchor_at: datetime, now: datetime) -> int | None:
    """Matchday whose ranking (`mdp`, `lp`) can be recorded now: all its matches are finished,
    it started after the anchor, and the next matchday has not kicked off yet."""
    done = [d for d in matchdays if d.matches and all(m.status == 2 for m in d.matches)]
    if not done:
        return None
    last = max(done, key=lambda d: d.day)
    if min(m.kickoff for m in last.matches) < anchor_at:
        return None
    later = [m for d in matchdays if d.day > last.day for m in d.matches]
    if any(m.kickoff <= now or m.status != 0 for m in later):
        return None
    return last.day


def matchday_bonus(record: MatchdayRecord, manager_id: str) -> float:
    pts = record.points.get(manager_id, 0.0)
    best = max(record.points.values(), default=0.0)
    team = max((b for t, b in TEAM_POINT_BONUSES if pts >= t), default=0.0)
    win = MATCHDAY_WIN if pts > 0 and pts >= best else 0.0
    player = record.best_player.get(manager_id, 0.0)
    mvp = MVP_BONUS if player > 0 and player >= max(record.best_player.values(), default=0.0) else 0.0
    goals = record.goals.get(manager_id, 0.0)
    machine = GOAL_MACHINE if goals > 0 and goals >= max(record.goals.values(), default=0.0) else 0.0
    return team + win + point_bonus(player) + mvp + machine


def transfer_king(at_anchor: int, since_anchor: int) -> float:
    """Transfer King bronze when the season count crosses 50 after the anchor."""
    n, bonus = TRANSFER_KING
    return bonus if at_anchor < n <= at_anchor + since_anchor else 0.0


def transfer_bonuses(entries: list[ManagerTransferEntry]) -> float:
    """Profit achievements: each sale against the latest earlier buy of the same player."""
    total = 0.0
    last_buy: dict[str, float] = {}
    for e in sorted(entries, key=lambda e: e.date):
        if e.is_buy:
            last_buy[e.player_id] = e.price
        elif e.player_id in last_buy:
            total += transfer_bonus(e.price - last_buy.pop(e.player_id))
    return total


@dataclass(frozen=True)
class BudgetAnchor:
    at: datetime  # moment of the reset (UTC)
    start: float  # start budget of every manager
    points: dict[str, float]  # manager id → season points at the anchor
    transfers: dict[str, int] = field(default_factory=dict)  # manager id → season transfers at the anchor
    # Manager id → team value right after the reset. Kickbase fills every new team up to the same
    # capital (21.12.2026: 99.123.773 € team + 876.227 € extra = 100 Mio. + 50 Mio. budget), so the
    # start budget differs: start + own team value − his team value.
    team_values: dict[str, float] = field(default_factory=dict)

    def start_of(self, manager_id: str, my_id: str) -> float:
        tv = self.team_values
        return self.start + tv[my_id] - tv[manager_id] if my_id in tv and manager_id in tv else self.start

    def to_dict(self) -> dict:
        return {
            "at": self.at.isoformat(),
            "start": self.start,
            "points": self.points,
            "transfers": self.transfers,
            "team_values": self.team_values,
        }

    @classmethod
    def from_dict(cls, d: dict) -> BudgetAnchor:
        return cls(
            datetime.fromisoformat(d["at"]),
            float(d["start"]),
            dict(d.get("points") or {}),
            {k: int(v) for k, v in (d.get("transfers") or {}).items()},
            {k: float(v) for k, v in (d.get("team_values") or {}).items()},
        )


@dataclass(frozen=True)
class RivalBudget:
    manager_id: str
    name: str
    placement: int
    budget: float  # estimate
    bonus: float  # part of it from bonuses (sum of the parts below; real value for us)
    daily: float
    matchday_bonus: float
    transfer_bonus: float
    bought: float
    sold: float
    transfers: int
    max_bid: float  # budget + room down to the minus limit (−30 % team value)
    team_value: float
    is_me: bool
    deviation: float | None = None  # us only: real − modelled bonuses


def bonus_days(anchor_day: date, today: date) -> int:
    """Daily bonuses collected after the anchor (the reset day's bonus is in the start budget)."""
    return max((today - anchor_day).days, 0)


def estimate_budgets(
    anchor: BudgetAnchor,
    entries: dict[str, list[ManagerTransferEntry]],
    managers: list[Manager],
    my_id: str,
    my_budget: float,
    days: int,
    records: list[MatchdayRecord] | None = None,
) -> list[RivalBudget]:
    """`entries`: transfers per manager id; only those after the anchor count."""
    daily = daily_bonus_total(days)
    out = []
    for m in managers:
        own = [e for e in entries.get(m.id, []) if e.date >= anchor.at]
        bought = sum(e.price for e in own if e.is_buy)
        sold = sum(e.price for e in own if not e.is_buy)
        md = sum(matchday_bonus(r, m.id) for r in records or [])
        tb = transfer_bonuses(own)
        if m.id in anchor.transfers:
            tb += transfer_king(anchor.transfers[m.id], len(own))
        modelled = daily + md + tb
        is_me = m.id == my_id
        start = anchor.start_of(m.id, my_id)
        bonus = my_budget - start - sold + bought if is_me else modelled
        budget = start + sold - bought + bonus
        out.append(
            RivalBudget(
                manager_id=m.id,
                name=m.name,
                placement=m.placement,
                budget=budget,
                bonus=bonus,
                daily=daily,
                matchday_bonus=md,
                transfer_bonus=tb,
                bought=bought,
                sold=sold,
                transfers=len(own),
                max_bid=budget + m.team_value * AutoRules.max_debt_share_of_team_value,
                team_value=m.team_value,
                is_me=is_me,
                deviation=bonus - modelled if is_me else None,
            )
        )
    return sorted(out, key=lambda r: -r.budget)
