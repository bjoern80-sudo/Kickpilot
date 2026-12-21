"""Estimated transfer budgets of the other managers (HA only).

Kickbase never shows other managers' budgets. After a reset everybody starts with the same
budget (the anchor), so: budget = start + sales − purchases since the anchor + bonuses.
Bonuses are derived per manager from his own data (same as RivalBudgets.swift):
- daily login bonus (assumed claimed every day by everybody),
- 1.000 € per matchday point (points since the anchor),
- matchday achievements from the matchday records (win, 1.000/1.500/2.000 points, best single
  player 200/300/400/500 points – highest tier only),
- transfer profit achievements (sale minus own buy after the anchor, 3/5/10/25 Mio.).
Not derivable: MVP, Tormaschine, team value tiers, admin bonuses. Our own real budget shows
how far the model is off (`deviation`).
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime

from .lineup import Matchday
from .models import Manager, ManagerTransferEntry
from .planner import AutoRules, point_bonus, transfer_bonus

DAILY_BONUS = 100_000.0  # € per day for opening the app (user, 14.12.2026)
POINT_MONEY = 1_000.0  # € per matchday point (own account 21.12.2026: +2,41 Mio. at 1.210 points)
MATCHDAY_WIN = 1_000_000.0
TEAM_POINT_BONUSES = ((1000.0, 250_000.0), (1500.0, 500_000.0), (2000.0, 1_000_000.0))


@dataclass(frozen=True)
class MatchdayRecord:
    """A finished matchday after the anchor, recorded from the ranking (`mdp`, `lp`)."""

    day: int
    points: dict[str, float]  # manager id → matchday points
    best_player: dict[str, float]  # manager id → best single player points in his lineup

    def to_dict(self) -> dict:
        return {"day": self.day, "points": self.points, "best_player": self.best_player}

    @classmethod
    def from_dict(cls, d: dict) -> MatchdayRecord:
        return cls(int(d["day"]), dict(d.get("points") or {}), dict(d.get("best_player") or {}))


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
    return team + win + point_bonus(record.best_player.get(manager_id, 0.0))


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

    def to_dict(self) -> dict:
        return {"at": self.at.isoformat(), "start": self.start, "points": self.points}

    @classmethod
    def from_dict(cls, d: dict) -> BudgetAnchor:
        return cls(datetime.fromisoformat(d["at"]), float(d["start"]), dict(d.get("points") or {}))


@dataclass(frozen=True)
class RivalBudget:
    manager_id: str
    name: str
    placement: int
    budget: float  # estimate
    bonus: float  # part of it from bonuses (sum of the parts below; real value for us)
    daily: float
    point_money: float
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
    daily = DAILY_BONUS * days
    out = []
    for m in managers:
        own = [e for e in entries.get(m.id, []) if e.date >= anchor.at]
        bought = sum(e.price for e in own if e.is_buy)
        sold = sum(e.price for e in own if not e.is_buy)
        points = max(m.season_points - anchor.points.get(m.id, m.season_points), 0.0)
        point_money = POINT_MONEY * points
        md = sum(matchday_bonus(r, m.id) for r in records or [])
        tb = transfer_bonuses(own)
        modelled = daily + point_money + md + tb
        is_me = m.id == my_id
        bonus = my_budget - anchor.start - sold + bought if is_me else modelled
        budget = anchor.start + sold - bought + bonus
        out.append(
            RivalBudget(
                manager_id=m.id,
                name=m.name,
                placement=m.placement,
                budget=budget,
                bonus=bonus,
                daily=daily,
                point_money=point_money,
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
