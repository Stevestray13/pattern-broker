"""Shared helpers for the Pattern Broker tests: run with `python -m pytest tests` from the repository root.

Nothing here touches the network or your real data: every test builds its own small history in a temporary
folder."""
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "companion"))
sys.path.insert(0, str(ROOT / "cloud"))

import pattern_broker_companion as pb  # noqa: E402

HORDE, BLACKWATER = 114, 117
HOUSES = [("Horde", HORDE), ("Blackwater", BLACKWATER)]
HOUR = 3600


def listing(auction: int, item: int, qty: int, price: int, left: str = "VERY_LONG") -> dict:
    """One auction as Blizzard's data has it (unit price, as for commodities)."""
    return {"id": auction, "item": {"id": item}, "quantity": qty, "unit_price": price, "time_left": left}


class Listings:
    """Makes auctions with fresh numbers, or the same numbers each hour for ones that just sit there."""

    def __init__(self):
        self.next_id = 1

    def fresh(self, item: int, qty: int, price: int, count: int) -> list[dict]:
        out = [listing(self.next_id + i, item, qty, price) for i in range(count)]
        self.next_id += count
        return out

    @staticmethod
    def fixed(first_id: int, item: int, qty: int, price: int, count: int) -> list[dict]:
        return [listing(first_id + i, item, qty, price) for i in range(count)]


@pytest.fixture
def db(tmp_path):
    con = pb.open_db(tmp_path / "history.sqlite")
    yield con
    con.close()


@pytest.fixture
def flip_history(db):
    """16 hourly snapshots: linen (2589) sits at Horde for 50s each in 30 stacks of 20 that never sell, while
    at Blackwater 12 single ones at 90s-96s are listed and bought every hour. Thick leather (4304) costs the
    same at both houses. Returns (db, time of the last snapshot)."""
    make = Listings()
    now = 1_800_000_000 // HOUR * HOUR
    for k in range(16):
        ts = now - (15 - k) * HOUR
        horde = Listings.fixed(1_000_000, 2589, 20, 5000, 30) + Listings.fixed(2_000_000, 4304, 5, 1000, 4)
        blackwater = make.fresh(2589, 1, 9000 if k % 2 else 9600, 12) + Listings.fixed(3_000_000, 4304, 5, 1000, 4)
        pb.store_snapshot(db, HORDE, ts, horde)
        pb.store_snapshot(db, BLACKWATER, ts, blackwater)
    return db, now


SAVED_VARIABLES = """PatternBrokerDB = {
["trades"] = {
{
["item"] = 15751,
["qty"] = 2,
["cost"] = 500000,
["sold"] = 1,
["got"] = 399000,
},
{
["item"] = 15751,
["qty"] = 1,
["cost"] = 280000,
},
},
["lastScans"] = {
["Horde"] = {
["t"] = 1795870060,
["kind"] = "Horde",
["items"] = {
[2589] = {
550, -- [1]
550, -- [2]
40, -- [3]
},
},
},
},
["itemInfo"] = {
[754] = {
2, -- [1]
7, -- [2]
"WEAPON", -- [3]
3, -- [4]
26, -- [5]
21, -- [6]
"Shortsword of Vengeance", -- [7]
"Weapon", -- [8]
"One-Handed Swords", -- [9]
1503, -- [10]
},
},
["myAuctions"] = {
[343003548] = {
["item"] = 13445,
["qty"] = 5,
["left"] = 4,
["kind"] = "Blackwater",
["posted"] = 1795961235,
["expires"] = 1796046662,
["price"] = 1105,
},
},
}
"""


@pytest.fixture
def wow_folder(tmp_path):
    """A WoW folder with the addon and one account's saved data, and a config pointing at it."""
    import configparser
    addon = tmp_path / "wow" / "Interface" / "AddOns" / "PatternBroker"
    addon.mkdir(parents=True)
    saved = tmp_path / "wow" / "WTF" / "Account" / "ACCOUNT" / "SavedVariables"
    saved.mkdir(parents=True)
    (saved / "PatternBroker.lua").write_text(SAVED_VARIABLES, encoding="utf-8")
    cfg = configparser.ConfigParser()
    cfg.read_dict({"cloud": {"repo": "owner/repo", "token": "t"}, "paths": {"addon_folder": str(addon)}})
    return cfg
