"""Estimated transfer budgets of the other managers (HA only).

Kickbase never shows other managers' budgets. After a reset everybody starts with the same
budget (the anchor), so: budget = start + sales − purchases since the anchor + bonuses.
Bonuses: daily login bonus (assumed claimed every day by everybody) plus the rest (matchday
bonuses, achievements), estimated from our own account and scaled by points since the anchor.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime

from .models import Manager, ManagerTransferEntry
from .planner import AutoRules

DAILY_BONUS = 100_000.0  # € per day for opening the app (user, 14.12.2026)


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
    bonus: float  # part of it from bonuses (daily + estimated rest)
    bought: float
    sold: float
    transfers: int
    max_bid: float  # budget + room down to the minus limit (−30 % team value)
    team_value: float
    is_me: bool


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
) -> list[RivalBudget]:
    """`entries`: transfers per manager id; only those after the anchor count."""

    def net(uid: str) -> tuple[float, float, int]:
        own = [e for e in entries.get(uid, []) if e.date >= anchor.at]
        bought = sum(e.price for e in own if e.is_buy)
        sold = sum(e.price for e in own if not e.is_buy)
        return bought, sold, len(own)

    def points_since(m: Manager) -> float:
        return max(m.season_points - anchor.points.get(m.id, m.season_points), 0.0)

    daily = DAILY_BONUS * days
    me = next((m for m in managers if m.id == my_id), None)
    my_bought, my_sold, _ = net(my_id)
    # What our own account got beyond transfers and daily bonuses (matchday bonuses, achievements, …).
    rest = my_budget - (anchor.start + my_sold - my_bought + daily)
    my_points = points_since(me) if me else 0.0

    out = []
    for m in managers:
        bought, sold, count = net(m.id)
        if m.id == my_id:
            bonus = my_budget - anchor.start - sold + bought
        else:
            share = points_since(m) / my_points if my_points > 0 else 1.0
            bonus = daily + rest * share
        budget = anchor.start + sold - bought + bonus
        out.append(
            RivalBudget(
                manager_id=m.id,
                name=m.name,
                placement=m.placement,
                budget=budget,
                bonus=bonus,
                bought=bought,
                sold=sold,
                transfers=count,
                max_bid=budget + m.team_value * AutoRules.max_debt_share_of_team_value,
                team_value=m.team_value,
                is_me=m.id == my_id,
            )
        )
    return sorted(out, key=lambda r: -r.budget)
