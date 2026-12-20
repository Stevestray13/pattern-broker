#!/usr/bin/env python3
"""Pattern Broker companion: downloads WoW Forever auction data from Blizzard every hour.

It keeps a price history (SQLite) and writes PatternBroker_Data.lua for the addon.
The same engine runs in the cloud version (cloud/cloud_update.py).

Commands (PC version)
  python pattern_broker_companion.py houses    list the auction houses and how full they are
  python pattern_broker_companion.py fetch     download once, update history, write the addon file
  python pattern_broker_companion.py run       keep running: check for a new snapshot every 10 minutes
  python pattern_broker_companion.py seed      send this PC's price history to the cloud, once (needs [cloud])
  python pattern_broker_companion.py play      while you play: cloud prices + your own trades into the addon
                                               (no Blizzard key needed; see [cloud] in config.ini)
  python pattern_broker_companion.py export    rewrite the addon file from saved history only
  python pattern_broker_companion.py weekend   how prices change at the weekend, per auction house
  python pattern_broker_companion.py floors    price floors: big piles of stock, what's above, how soon they go
  python pattern_broker_companion.py items     look up all items (merchant prices, levels) and recipes now
  python pattern_broker_companion.py record    the track record: how earlier suggestions turned out
  python pattern_broker_companion.py learn     replay the saved history for a first track record

Uses only the Python standard library (Python 3.9 or newer).
Blizzard has not documented the WoW Forever endpoints yet; the paths below are the ones
the developer community found working since 6 Nov 2026 and may change.
"""
from __future__ import annotations

import base64
import configparser
import gzip
import http.client
import json
import lzma
import math
import os
import re
import sqlite3
import statistics
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
CONFIG_PATH = HERE / "config.ini"
TOKEN_URL = "https://oauth.battle.net/token"
RULESET = 2                     # the ruleset in the path is ignored by the API; the house id decides
MARKET_SHARE = 0.15             # market price = mean of the cheapest 15% of units
DAY = 86400
WEEKDAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
AH_CUT = 0.05                   # Horde and Alliance auction houses
AH_CUT_NEUTRAL = 0.15           # Blackwater (goblin towns)


# =========================================================================== Blizzard API
class Blizzard:
    def __init__(self, client_id: str, client_secret: str, region: str = "eu"):
        self.client_id, self.client_secret = client_id, client_secret
        self.region = region.lower()
        self.host = f"https://{self.region}.api.blizzard.com"
        self.dynamic = f"dynamic-forever-{self.region}"
        self.static = f"static-forever-{self.region}"
        self.locale = "en_GB" if self.region == "eu" else "en_US"
        self._token, self._token_expires = None, 0.0

    def token(self) -> str:
        if self._token and time.time() < self._token_expires - 60:
            return self._token
        auth = base64.b64encode(f"{self.client_id}:{self.client_secret}".encode()).decode()
        req = urllib.request.Request(
            TOKEN_URL, data=b"grant_type=client_credentials",
            headers={"Authorization": f"Basic {auth}", "Content-Type": "application/x-www-form-urlencoded"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            body = json.load(resp)
        self._token = body["access_token"]
        self._token_expires = time.time() + int(body.get("expires_in", 3600))
        return self._token

    def get(self, path: str, namespace: str | None = None) -> tuple[dict, str | None]:
        """Returns (json, Last-Modified header). Missing things come back as ({}, None)."""
        query = urllib.parse.urlencode({"namespace": namespace or self.dynamic, "locale": self.locale})
        req = urllib.request.Request(f"{self.host}{path}?{query}",
                                     headers={"Authorization": f"Bearer {self.token()}"})
        for attempt in range(3):
            try:
                with urllib.request.urlopen(req, timeout=120) as resp:
                    return json.load(resp), resp.headers.get("Last-Modified")
            except urllib.error.HTTPError as err:
                if err.code in (403, 404):
                    return {}, None
                if err.code in (429, 500, 502, 503, 504) and attempt < 2:
                    time.sleep(10 * (attempt + 1))
                    continue
                raise
        return {}, None

    def houses(self) -> list[dict]:
        data, _ = self.get(f"/data/wow/ruleset/{RULESET}/auctions/")   # trailing slash required
        return data.get("auctions", [])

    def house_listings(self, house_id: int) -> tuple[list[dict], int]:
        """All listings of one house (single items + commodities) and the snapshot time."""
        items, lm1 = self.get(f"/data/wow/ruleset/{RULESET}/auctions/{house_id}")
        comms, lm2 = self.get(f"/data/wow/ruleset/{RULESET}/auctions/{house_id}/commodities")
        singles, stacks = list(items.get("auctions") or []), list(comms.get("auctions") or [])
        if bool(singles) != bool(stacks):              # half a download would look like a huge sell-off
            print(f"House {house_id}: incomplete answer from Blizzard, skipped.")
            return [], int(time.time())
        listings = singles + stacks
        stamps = [parsedate_to_datetime(x).timestamp() for x in (lm1, lm2) if x]
        # with no Last-Modified header, count it as this hour's snapshot so it is stored once
        snapshot = int(max(stamps)) if stamps else int(time.time()) // 3600 * 3600
        return listings, snapshot

    def item_info(self, item_id: int) -> tuple[str, int, int, int]:
        """(name, what a merchant pays for one, what a merchant charges for one, level it's for);
        "" and 0 when unknown. The level is the level needed to use it, or else its item level (for
        materials that roughly says which level band of players wants it), at most 60."""
        data, _ = self.get(f"/data/wow/item/{item_id}", self.static)
        name = data.get("name")
        if isinstance(name, dict):                    # some answers give every locale
            name = name.get(self.locale) or next(iter(name.values()), None)
        buy_qty = max(1, int(data.get("purchase_quantity") or 1))
        level = int(data.get("required_level") or 0) or min(60, int(data.get("level") or 0))
        return (name or "", int(data.get("sell_price") or 0), int(data.get("purchase_price") or 0) // buy_qty,
                level)

    def item_name(self, item_id: int) -> str:
        return self.item_info(item_id)[0]

    def search_items(self, start: int) -> list[dict]:
        """Up to 1,000 items with an ID of `start` or more, lowest IDs first: the whole item record each
        (name, type, subtype, slot, rarity, levels, merchant prices). Names come in every language."""
        query = urllib.parse.urlencode({"namespace": self.static, "id": f"[{start},]", "_pageSize": 1000, "orderby": "id"})
        req = urllib.request.Request(f"{self.host}/data/wow/search/item?{query}",
                                     headers={"Authorization": f"Bearer {self.token()}"})
        for attempt in range(3):
            try:
                with urllib.request.urlopen(req, timeout=120) as resp:
                    return [r["data"] for r in json.load(resp).get("results") or [] if r.get("data")]
            except urllib.error.HTTPError as err:
                if err.code in (429, 500, 502, 503, 504) and attempt < 2:
                    time.sleep(10 * (attempt + 1))
                    continue
                raise
        return []

    def recipes(self) -> list[dict]:
        """Every recipe that makes an item: {id, name, profession, item, qty, reagents: [(item, qty)]}."""
        jobs = []
        index, _ = self.get("/data/wow/profession/index", self.static)
        for prof in index.get("professions") or []:
            if "DNT" in (prof.get("name") or ""):
                continue
            detail, _ = self.get(f"/data/wow/profession/{prof['id']}", self.static)
            for tier in detail.get("skill_tiers") or []:
                t, _ = self.get(f"/data/wow/profession/{prof['id']}/skill-tier/{tier['id']}", self.static)
                for cat in t.get("categories") or []:
                    jobs += [(r["id"], prof["name"]) for r in cat.get("recipes") or []]

        def one(job):
            r, _ = self.get(f"/data/wow/recipe/{job[0]}", self.static)
            made = (r.get("crafted_item") or r.get("alliance_crafted_item") or r.get("horde_crafted_item") or {}).get("id")
            if not made or not r.get("reagents"):
                return None                           # enchantments and the like make no item
            qty = (r.get("crafted_quantity") or {})
            return {"id": job[0], "name": r.get("name") or "", "profession": job[1], "item": int(made),
                    "qty": float(qty.get("value") or qty.get("minimum") or 1),
                    "reagents": [(int(x["reagent"]["id"]), int(x["quantity"])) for x in r["reagents"]]}
        with ThreadPoolExecutor(8) as pool:
            return [r for r in pool.map(one, dict.fromkeys(jobs)) if r]


# =========================================================================== one snapshot
def unit_price(a: dict) -> int | None:
    if a.get("unit_price"):
        return int(a["unit_price"])
    if a.get("buyout"):
        return int(round(a["buyout"] / max(1, a.get("quantity", 1))))
    return None                     # bid-only auction


def variant(a: dict) -> str:
    """Random-suffix gear ("of the Monkey") shares one item id; bonus_lists tells the versions apart."""
    return ",".join(str(b) for b in sorted((a.get("item") or {}).get("bonus_lists") or []))


def listings_by_item(listings: list[dict]) -> dict[int, list[tuple[int, int]]]:
    out: dict[int, list[tuple[int, int]]] = {}
    for a in listings:
        price, item = unit_price(a), (a.get("item") or {}).get("id")
        if price and item:
            out.setdefault(int(item), []).append((price, int(a.get("quantity", 1))))
    return out


def summarise(listings: list[dict]) -> dict[int, dict]:
    """Per item: lowest unit price, market price, units, listing count."""
    out = {}
    for item, rows in listings_by_item(listings).items():
        rows.sort()
        total = sum(q for _, q in rows)
        want = max(1, round(total * MARKET_SHARE))
        taken = spent = 0
        for price, qty in rows:
            take = min(qty, want - taken)
            if take <= 0:
                break
            spent += price * take
            taken += take
        out[item] = {"low": rows[0][0], "market": round(spent / taken), "units": total, "listings": len(rows)}
    return out


# Shortest time an auction can still have had to run, in seconds
MIN_LEFT = {"SHORT": 0, "MEDIUM": 30 * 60, "LONG": 2 * 3600, "VERY_LONG": 12 * 3600}


def estimate_sold(prev: dict[int, tuple], listings: list[dict], seconds: float,
                  values: dict[int, int] | None = None) -> dict[int, int]:
    """Units that probably sold since the last snapshot, `seconds` ago.

    prev = {auction_id: (item, quantity, time_left, unit price, variant)}. An auction that vanished
    is NOT counted when
      * it could simply have run out of time,
      * a cheaper listing of the same thing is still there (buyers take the cheapest first), or
      * a matching listing was put up at nearly the same price (cancelled and reposted).
    What is left is still an estimate: some plain cancellations can't be told from sales.
    values, if given, gets {item: copper} = what the units that sold were listed at."""
    def count(item, n, price):
        sold[item] = sold.get(item, 0) + n
        if values is not None and price:
            values[item] = values.get(item, 0) + price * n
    current = {int(a["id"]): a for a in listings if "id" in a}
    cheapest_left: dict[tuple, int] = {}
    for auction_id, (item, _, _, price, var) in prev.items():
        if price and auction_id in current:
            key = (item, var)
            cheapest_left[key] = min(price, cheapest_left.get(key, price))
    fresh: dict[tuple, list[int]] = {}
    for auction_id, a in current.items():
        if auction_id not in prev and a.get("item"):
            price = unit_price(a)
            if price:
                key = (int(a["item"]["id"]), variant(a), int(a.get("quantity", 1)))
                fresh.setdefault(key, []).append(price)

    sold: dict[int, int] = {}
    for auction_id, (item, qty, left, price, var) in prev.items():
        now = current.get(auction_id)
        if now is not None:
            gone = qty - int(now.get("quantity", 1))
            if gone > 0:                                       # part of a commodity stack was bought
                count(item, gone, price)
            continue
        if not price or MIN_LEFT.get(left, 0) < seconds:
            continue
        floor = cheapest_left.get((item, var))
        if floor is not None and price > floor:
            continue
        reposts = fresh.get((item, var, qty), [])
        match = next((p for p in reposts if price * 0.95 <= p <= price), None)
        if match is not None:
            reposts.remove(match)
            continue
        count(item, qty, price)
    return sold


# =========================================================================== history database
SCHEMA = """
CREATE TABLE IF NOT EXISTS snapshots (house INTEGER, ts INTEGER, PRIMARY KEY (house, ts));
CREATE TABLE IF NOT EXISTS prices (
  house INTEGER, ts INTEGER, item INTEGER, low INTEGER, market INTEGER,
  units INTEGER, listings INTEGER, sold INTEGER, PRIMARY KEY (house, ts, item));
CREATE TABLE IF NOT EXISTS daily (
  house INTEGER, day INTEGER, item INTEGER, low INTEGER, market INTEGER,
  units INTEGER, sold INTEGER, PRIMARY KEY (house, day, item));
CREATE TABLE IF NOT EXISTS prev_auctions (
  house INTEGER, auction INTEGER, item INTEGER, qty INTEGER, time_left TEXT,
  PRIMARY KEY (house, auction));
CREATE TABLE IF NOT EXISTS item_names (item INTEGER PRIMARY KEY, name TEXT, checked INTEGER);
CREATE TABLE IF NOT EXISTS alerts_sent (key TEXT PRIMARY KEY, ts INTEGER);
CREATE TABLE IF NOT EXISTS recipes (recipe INTEGER PRIMARY KEY, name TEXT, profession TEXT, item INTEGER, qty REAL);
CREATE TABLE IF NOT EXISTS reagents (recipe INTEGER, item INTEGER, qty INTEGER, PRIMARY KEY (recipe, item));
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS item_info (
  item INTEGER PRIMARY KEY, cls INTEGER, sub INTEGER, slot TEXT, quality INTEGER, ilvl INTEGER, req INTEGER);
CREATE TABLE IF NOT EXISTS item_labels (kind TEXT, key TEXT, name TEXT, PRIMARY KEY (kind, key));
CREATE TABLE IF NOT EXISTS my_auctions (
  id INTEGER PRIMARY KEY, kind TEXT, item INTEGER, qty INTEGER, posted INTEGER, expires INTEGER, game_state TEXT,
  state TEXT, seen_ts INTEGER, seen_left INTEGER, price INTEGER, sold INTEGER DEFAULT 0, done_ts INTEGER);
CREATE TABLE IF NOT EXISTS predictions (
  id INTEGER PRIMARY KEY, source TEXT, ts INTEGER, due INTEGER, house INTEGER, kind TEXT, item INTEGER,
  label TEXT, sell_house INTEGER, sell_cut REAL, buy INTEGER, resale INTEGER, units INTEGER, conf INTEGER,
  status TEXT, reached INTEGER, fraction REAL, hit INTEGER, checked INTEGER);
CREATE INDEX IF NOT EXISTS predictions_open ON predictions (status, ts);
CREATE TABLE IF NOT EXISTS trades (
  who TEXT, id INTEGER, item INTEGER, kind TEXT, label TEXT, ts INTEGER, qty INTEGER, cost INTEGER,
  sold INTEGER, got INTEGER, lost INTEGER, expected INTEGER, conf INTEGER, closed INTEGER,
  PRIMARY KEY (who, id));
CREATE INDEX IF NOT EXISTS prices_item ON prices (house, item, ts);
"""
# Columns added after 0.2. snapshots.covered = hours of sales watched up to that snapshot; it is 0 for
# snapshots saved by older versions and after gaps, whose sales figures are then ignored.
NEW_COLUMNS = (("snapshots", "covered", "REAL DEFAULT 0"), ("daily", "n", "INTEGER DEFAULT 24"),
               ("prev_auctions", "price", "INTEGER"), ("prev_auctions", "variant", "TEXT DEFAULT ''"),
               # 0.7: units newly listed since the last snapshot (NULL = not watched), merchant prices
               ("prices", "new", "INTEGER"), ("daily", "new", "INTEGER"),
               ("item_names", "vendor", "INTEGER"), ("item_names", "buy", "INTEGER"), ("item_names", "lvl", "INTEGER"),
               # 0.9: what the units that sold were listed at, in copper (NULL = not known)
               ("prices", "sold_value", "INTEGER"), ("daily", "sold_value", "INTEGER"),
               # your auctions: units listed cheaper than yours, units sold a day there, suggested relist price
               ("my_auctions", "ahead", "INTEGER"), ("my_auctions", "per_day", "REAL"),
               ("my_auctions", "advice", "INTEGER"), ("my_auctions", "advised", "INTEGER"))
MAX_WATCH_HOURS = 1.6               # two snapshots further apart than this are a gap


def open_db(path: Path) -> sqlite3.Connection:
    db = sqlite3.connect(path, timeout=120)          # wait for another command that is writing
    db.executescript(SCHEMA)
    for table, column, kind in NEW_COLUMNS:
        if column not in {row[1] for row in db.execute(f"PRAGMA table_info({table})")}:
            db.execute(f"ALTER TABLE {table} ADD COLUMN {column} {kind}")
    db.commit()
    return db


def store_snapshot(db, house: int, ts: int, listings: list[dict]) -> bool:
    if db.execute("SELECT 1 FROM snapshots WHERE house=? AND ts=?", (house, ts)).fetchone():
        return False                                  # already have this hour
    last = db.execute("SELECT MAX(ts) FROM snapshots WHERE house=?", (house,)).fetchone()[0]
    if last and ts < last:
        return False                                  # an older copy from the API's cache
    prev = {row[0]: row[1:] for row in db.execute(
        "SELECT auction, item, qty, time_left, price, variant FROM prev_auctions WHERE house=?", (house,))}
    seconds = ts - last if last else 0
    watched = bool(prev) and 0 < seconds <= MAX_WATCH_HOURS * 3600 and any(p[3] for p in prev.values())
    values: dict[int, int] = {}
    sold = estimate_sold(prev, listings, seconds, values) if watched else {}
    new: dict[int, int] = {}                          # units put up since the last snapshot
    if watched:
        for a in listings:
            if "id" in a and a.get("item") and int(a["id"]) not in prev:
                item = int(a["item"]["id"])
                new[item] = new.get(item, 0) + int(a.get("quantity", 1))
    summary = summarise(listings)
    with db:
        db.execute("INSERT INTO snapshots (house, ts, covered) VALUES (?, ?, ?)",
                   (house, ts, seconds / 3600 if watched else 0))
        db.executemany("INSERT INTO prices (house, ts, item, low, market, units, listings, sold, new, sold_value) "
                       "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                       [(house, ts, item, s["low"], s["market"], s["units"], s["listings"], sold.get(item, 0),
                         new.get(item, 0) if watched else None, values.get(item, 0) if watched else None)
                        for item, s in summary.items()])
        db.execute("DELETE FROM prev_auctions WHERE house=?", (house,))
        db.executemany("INSERT OR REPLACE INTO prev_auctions (house, auction, item, qty, time_left, price, variant) "
                       "VALUES (?, ?, ?, ?, ?, ?, ?)",
                       [(house, int(a["id"]), int(a["item"]["id"]), int(a.get("quantity", 1)), a.get("time_left", ""),
                         unit_price(a), variant(a)) for a in listings if "id" in a and a.get("item")])
    return True


def prune(db, hourly_days: int, keep_days: int, now: int | None = None):
    """Fold hourly rows older than hourly_days into one row per day; drop days older than keep_days."""
    now = now or int(time.time())
    cut = (now - hourly_days * DAY) // DAY * DAY       # whole days only
    with db:
        db.execute("""
            INSERT OR REPLACE INTO daily (house, day, item, low, market, units, sold, n, new, sold_value)
            SELECT house, (ts / 86400) * 86400, item, MIN(low), CAST(AVG(market) AS INTEGER),
                   CAST(AVG(units) AS INTEGER), SUM(sold), COUNT(*), SUM(new), SUM(sold_value)
            FROM prices WHERE ts < ? GROUP BY house, (ts / 86400), item""", (cut,))
        db.execute("DELETE FROM prices WHERE ts < ?", (cut,))
        db.execute("DELETE FROM snapshots WHERE ts < ?", (cut,))
        db.execute("DELETE FROM daily WHERE day < ?", (now - keep_days * DAY,))
        db.execute("DELETE FROM alerts_sent WHERE ts < ?", (now - 3 * DAY,))


# =========================================================================== patterns
MIN_DAYS = 3                        # days of prices before an item can be a deal
MIN_SALES_HOURS = 6                 # hours of watched sales before sales figures are used
FULL_DAY = 8                        # snapshots needed before a day counts for the weekly pattern
FLOW_RECENT_HOURS = 6               # watched hours in the last day, and before it, to compare new listings
FLOW_BEFORE_HOURS = 12


def priced_sales(hourly: list[tuple], watched: list[tuple]) -> list[tuple]:
    """[(ts, units sold, their value)] for the watched hours. Hours from before sale prices were recorded
    (the PC companion's older history) get an estimate: what sells first is the cheapest, so the units are
    valued at the market price (the cheapest 15% of units) of the snapshot before. Value None = unknown."""
    prev_market = {b[0]: a[2] for a, b in zip(hourly, hourly[1:])}
    out = []
    for h in watched:
        if len(h) > 6 and h[6] is not None:
            value = h[6]
        elif not h[4]:
            value = 0
        else:
            pm = prev_market.get(h[0])
            value = h[4] * pm if pm else None
        out.append((h[0], h[4], value))
    return out


def sale_prices(priced: list[tuple], last_ts: int) -> dict:
    """Average sale price over the last 24 hours and 7 days, and the latest sale seen (price, snapshot time).
    priced = [(ts, units sold, their value)] from priced_sales()."""
    rows = [(ts, n, v) for ts, n, v in priced if n and v]
    def avg(since):
        got = [(n, v) for ts, n, v in rows if ts > since]
        units = sum(n for n, _ in got)
        return round(sum(v for _, v in got) / units) if units else None
    latest = max(rows, default=None)
    return {"sale24": avg(last_ts - DAY), "sale7d": avg(last_ts - 7 * DAY),
            "last_sale": round(latest[2] / latest[1]) if latest else None, "last_sale_ts": latest[0] if latest else None}


def item_stats(hourly: list[tuple], daily: list[tuple], now: int, covered: dict[int, float] | None = None) -> dict:
    """hourly = [(ts, low, market, units, sold)] oldest first; daily = [(day, low, market, units, sold, n)];
    covered = {ts: hours of sales watched} for the house's snapshots (see snapshots.covered)."""
    last = hourly[-1]
    days: dict[int, list] = {d[0]: [d[2], d[5]] for d in daily}          # day -> [market, snapshots]
    by_day: dict[int, list] = {}
    for h in hourly:
        by_day.setdefault(h[0] // DAY * DAY, []).append(h[2])
    for day, markets in by_day.items():
        days[day] = [statistics.mean(markets), len(markets)]
    first_seen = min([d[0] for d in daily] + [hourly[0][0]])
    span_days = max(1.0, (now - first_seen) / DAY)

    recent_days = [v[0] for d, v in days.items() if d >= now - 14 * DAY]
    m3 = [h[2] for h in hourly if h[0] >= now - 3 * DAY]
    m1 = [h[2] for h in hourly if h[0] > last[0] - DAY]
    avg14 = round(statistics.median(recent_days)) if recent_days else None
    avg3 = round(statistics.median(m3)) if m3 else None
    day1 = round(statistics.median(m1))
    fair = min(x for x in (avg14, avg3, day1) if x is not None)          # cautious resale price

    # Sales: only intervals that were really watched. Hours nobody watched count as no sales,
    # so with gaps this is on the low side.
    watch = {ts: hrs for ts, hrs in (covered or {}).items() if hrs and ts >= now - 7 * DAY}
    sales_hours = sum(watch.values())
    sold_per_day = 0.0
    if sales_hours >= MIN_SALES_HOURS:
        start = min(ts - hrs * 3600 for ts, hrs in watch.items())
        sold_per_day = sum(h[4] for h in hourly if h[0] in watch) / max(1.0, (now - start) / DAY)

    earlier = [h[1] for h in hourly[:-1] if h[0] >= now - 14 * DAY]
    cheap_share = sum(low <= fair * 0.7 for low in earlier) / len(earlier) if earlier else 0.0
    m14 = [h[2] for h in hourly if h[0] >= now - 14 * DAY]
    quarts = statistics.quantiles(m14, n=4) if len(m14) >= 4 else [m14[0] if m14 else 0] * 3
    spread = (quarts[2] - quarts[0]) / quarts[1] if quarts[1] else 1.0

    sell_day = buy_day = None
    if span_days >= 14:
        by_wd: dict[int, list] = {}
        for d, v in days.items():
            if d >= now - 56 * DAY and v[1] >= FULL_DAY:
                by_wd.setdefault(datetime.fromtimestamp(d, timezone.utc).weekday(), []).append(v[0])
        if len(by_wd) == 7 and all(len(v) >= 2 for v in by_wd.values()):
            avg = {wd: statistics.mean(v) for wd, v in by_wd.items()}
            hi, lo = max(avg, key=avg.get), min(avg, key=avg.get)
            if avg[hi] > avg[lo] * 1.05:            # only report a real difference
                sell_day, buy_day = WEEKDAYS[hi], WEEKDAYS[lo]
    trend14 = [round(v[0]) for d, v in sorted(days.items()) if d >= now - 14 * DAY]

    # New listings and sales in the last day against the days before, from watched hours only
    def per_day(rows, idx):
        got = [(watch[h[0]], h[idx]) for h in rows if len(h) > idx and h[idx] is not None]
        hrs = sum(w for w, _ in got)
        return (sum(v for _, v in got) / hrs * 24 if hrs >= 1 else None), hrs
    watched_rows = [h for h in hourly if h[0] in watch]
    recent = [h for h in watched_rows if h[0] > last[0] - DAY]
    before = [h for h in watched_rows if h[0] <= last[0] - DAY]
    new_all, new_hours = per_day(watched_rows, 5)
    new_recent, nr_hours = per_day(recent, 5)
    new_before, nb_hours = per_day(before, 5)
    sold_recent, sr_hours = per_day(recent, 4)
    sold_before, sb_hours = per_day(before, 4)
    flow = None
    if nr_hours >= FLOW_RECENT_HOURS and nb_hours >= FLOW_BEFORE_HOURS and sr_hours >= FLOW_RECENT_HOURS:
        flow = {"new_recent": new_recent, "new_before": new_before, "sold_recent": sold_recent,
                "sold_before": sold_before}
    units14 = [h[3] for h in hourly if h[0] >= now - 14 * DAY]
    # What sold, and at what price: (average listed price of the units that sold that hour, units), and the
    # watched hours where the price was recorded (from 0.9 on), for the volume check on trips
    priced = priced_sales(hourly, watched_rows)
    sales_prices = [(round(v / n), n) for _, n, v in priced if n and v]
    value_hours = sum(watch[ts] for ts, _, v in priced if v is not None)

    # Price by hour of the day (server time), against each day's own middle price
    points = [(_day_info(h[0]), h[2]) for h in hourly if h[0] >= now - 14 * DAY]
    per_day_prices: dict[int, list] = {}
    for (day, _, _), market in points:
        per_day_prices.setdefault(day, []).append(market)
    day_mid = {d: statistics.median(v) for d, v in per_day_prices.items() if len(v) >= 6}
    by_hour: dict[int, list] = {}
    for (day, _, hour), market in points:
        if day_mid.get(day):
            by_hour.setdefault(hour, []).append(market / day_mid[day])
    hour_profile = ({h: statistics.median(v) for h, v in by_hour.items() if len(v) >= 3}
                    if len(day_mid) >= 4 else {})
    return {
        "low": last[1], "market": last[2], "units": last[3], "avg14": avg14, "avg3": avg3,
        "sold_per_day": round(sold_per_day, 1), "sell_day": sell_day, "buy_day": buy_day,
        "hours": len(hourly), "spark": trend14, "days": len(recent_days), "day1": day1, "fair": fair,
        "cheap_share": cheap_share, "spread": spread, "sales_hours": sales_hours, "mixed": False,
        "q3": round(quarts[2]) if quarts[2] else None, "units_usual": statistics.median(units14) if units14 else None,
        "new_per_day": round(new_all, 1) if new_all is not None and new_hours >= MIN_SALES_HOURS else None,
        "flow": flow, "hour_profile": hour_profile, "hour_now": _day_info(last[0])[2],
        "sales_prices": sales_prices, "value_hours": value_hours,
        # what sales went for (the listed price of what sold, watched hours only): the average over the last
        # 24 hours and the last 7 days, and the most recent hour with a sale, at its average price
        **sale_prices(priced, last[0]),
        # the last hour: units that sold between the previous snapshot and this one, and what they were listed
        # at in total (None when that hour wasn't watched)
        "sold_hour": last[4] if last[0] in watch else None,
        "sold_hour_value": (last[6] if len(last) > 6 else None) if last[0] in watch else None,
    }


def confidence(s: dict) -> int:
    """0-100: history (30), how often it sells (25), how steady the price is (30), hours of sales watched (15)."""
    history = min(s["days"], 14) / 14
    selling = min(1.0, math.log1p(s["sold_per_day"]) / math.log1p(30))
    steady = max(0.0, 1 - s["spread"] / 0.5)
    watched = min(1.0, s["sales_hours"] / 72)
    return round(30 * history + 25 * selling + 30 * steady + 15 * watched)


def find_deals(stats: dict[int, dict], by_item: dict[int, list[tuple[int, int]]], limit=50, cut=AH_CUT) -> list:
    """Short dips on items that really sell and whose price isn't simply falling.
    Each deal = [item, lowest, usual, units to buy, expected profit, confidence]."""
    deals = []
    for item, s in stats.items():
        if s["mixed"] or s["days"] < MIN_DAYS or s["hours"] < 24:
            continue
        if s["sales_hours"] < MIN_SALES_HOURS or s["sold_per_day"] < 1:
            continue
        fair = s["fair"]
        if s["low"] > fair * 0.7:
            continue
        if s["day1"] < s["avg14"] * 0.8:                         # the price is falling, not dipping
            continue
        if s["cheap_share"] > 0.25:                              # often this cheap: that is its price
            continue
        rows = sorted(by_item.get(item, []))
        cheap = [(p, q) for p, q in rows if p <= fair * 0.85]
        units = sum(q for _, q in cheap)
        if not units or units > max(1, int(s["sold_per_day"] * 2)):
            continue                                             # more cheap stock than sells in 2 days
        above = [p for p, _ in rows if p > fair * 0.85]
        resale = min(fair, above[0]) if above else fair          # you have to match the next listing
        profit = sum((resale * (1 - cut) - p) * q for p, q in cheap)
        if profit > 0:
            deals.append([item, s["low"], resale, units, round(profit), confidence(s)])
    deals.sort(key=lambda d: d[4] * d[5], reverse=True)
    return deals[:limit]


# =========================================================================== price floors
# A floor ("wall") is a price where far more units sit than anywhere near it, e.g. 2,944 at 9s 99c with
# a few dozen cheaper and little above. While it stands the price can't go above it; once it is bought
# out the price jumps to the next price where real stock sits. Sales per day say how soon that can be.
FLOOR_BAND = 0.01                   # listings within 1% of each other count as one price
FLOOR_MIN_UNITS = 50
FLOOR_MIN_SHARE = 0.25              # of all units listed
FLOOR_NEAR = 0.20                   # "just above": up to 20% over the floor ...
FLOOR_MAX_NEAR = 0.5                # ... may hold at most half as much as the floor itself
FLOOR_NEXT_SHARE = 0.05             # the next price is where 5% of the floor's units sit above it
FLIP_UNDER = 0.95                   # only units at least 5% under the floor are worth flipping
FLIP_MAX_DAYS = 2                   # and only as many as sell in 2 days
ENDING_SOON = ("SHORT", "MEDIUM")   # under 2 hours left


def floor_info(rows: list[tuple], s: dict, cut: float = AH_CUT) -> dict | None:
    """rows = [(unit price, quantity, time_left)] of an item's current listings; s = its item_stats()."""
    if s.get("mixed") or not rows:
        return None
    levels = sorted((p, q, left) for p, q, left in rows if p)
    total = sum(q for _, q, _ in levels)
    bands: list[list] = []                                      # [lowest price, highest, units, ending soon]
    for p, q, left in levels:
        if not bands or p > bands[-1][0] * (1 + FLOOR_BAND):
            bands.append([p, p, 0, 0])
        b = bands[-1]
        b[1], b[2] = p, b[2] + q
        if left in ENDING_SOON:
            b[3] += q
    i = max(range(len(bands)), key=lambda k: bands[k][2])      # the biggest pile (the cheapest if tied)
    price, top, units, ending = bands[i]
    in_front = sum(b[2] for b in bands[:i])
    above = [(p, q) for p, q, _ in levels if p > top]
    near_above = sum(q for p, q in above if p <= price * (1 + FLOOR_NEAR))
    if (units < FLOOR_MIN_UNITS or units < total * FLOOR_MIN_SHARE or in_front > units
            or near_above > units * FLOOR_MAX_NEAR):
        return None

    sold = s["sold_per_day"] if s["sales_hours"] >= MIN_SALES_HOURS else 0.0
    # the next price: the first one above where real stock sits (5% of the floor, at least 10 units)
    need = max(10, round(units * FLOOR_NEXT_SHARE))
    thin, nxt = 0, None
    for p, q in above:
        if thin + q >= need:
            nxt = p
            break
        thin += q
    clear_days = (in_front + units) / sold if sold >= 1 else None

    relist = price - 1                                          # one copper under the floor
    cheap = [(p, q) for p, q, _ in levels if p <= price * FLIP_UNDER]
    flip_units = sum(q for _, q in cheap)
    flip = round(sum((relist * (1 - cut) - p) * q for p, q in cheap))
    settled = s["days"] >= MIN_DAYS and s["hours"] >= 24 and price <= s["fair"] * 1.05   # it sells at the floor
    if not settled or not sold or not flip_units or flip_units > sold * FLIP_MAX_DAYS or flip <= 0:
        flip, flip_units = None, None
    return {"price": price, "units": units, "in_front": in_front, "thin": thin, "next": nxt,
            "gap": nxt / price - 1 if nxt else None, "clear_days": clear_days, "ending": ending,
            "flip": flip, "flip_units": flip_units, "share": units / total}


def floor_fragile(f: dict) -> bool:
    """The floor could be gone within a day and the price would then jump at least 15%."""
    return f["clear_days"] is not None and f["clear_days"] <= 1 and (f["gap"] is None or f["gap"] >= 0.15)


# =========================================================================== weekend vs weekdays
# Each weekend (Saturday and Sunday, EU server time) is compared with the weekdays right around it
# (Monday to Friday before and after), so a price that is generally rising or falling doesn't look like
# a weekend effect. Only the same hours of the day are compared, so it doesn't matter which hours the
# companion was running. The result per item is the median over the weekends seen.
WEEKEND_MIN_HOURS = 3               # matching hours of the day needed to compare one weekend
WEEKEND_SALES_HOURS = 6             # watched hours needed on each side to compare sales
WEEKEND_MIN_UNITS = 20              # thinner markets jump about too much to compare
WEEKEND_MAX_SPREAD = 0.35           # nor can items whose price swings this much anyway


def _last_sunday_1am_utc(year: int, month: int) -> int:
    d = datetime(year, month, 31, 1, tzinfo=timezone.utc)          # March and October have 31 days
    return int((d - timedelta(days=(d.weekday() + 1) % 7)).timestamp())


def server_time(ts: int) -> time.struct_time:
    """EU server time: Central European Time, summer time from the last Sunday of March to the last of October."""
    year = time.gmtime(ts).tm_year
    summer = _last_sunday_1am_utc(year, 3) <= ts < _last_sunday_1am_utc(year, 10)
    return time.gmtime(ts + (2 if summer else 1) * 3600)


def _day_info(ts: int) -> tuple[int, int, int]:
    """(day number, weekday Mon=0, hour) in server time."""
    st = server_time(ts)
    return datetime(st.tm_year, st.tm_mon, st.tm_mday).toordinal(), st.tm_wday, st.tm_hour


def _ratio(a: list[float], b: list[float]) -> float | None:
    if not a or not b:
        return None
    mb = statistics.median(b)
    return statistics.median(a) / mb if mb else None


# =========================================================================== when to list
SOLD_OUT_DAYS = 3                   # an item none listed now counts as sold out if seen this recently
TIMING_DAYS = 14                    # look at this many days of hourly snapshots
TIMING_MIN_DAYS = 5                 # days with most of their hours seen, before any timing is given
TIMING_WINDOW = 3                   # hours: the thin and cheap stretches are this long
TIMING_THIN = 0.6                   # thin: at most this share of the usual units listed
TIMING_DEARER = 1.08                # and the lowest price then at least 8% above the cheapest stretch


def list_timing(rows: list[tuple], snaps: list[int], now: int) -> list | None:
    """When to list at this house, from the hourly snapshots (UTC hours, so each app shows its own clock):
    [thin start hour, usual lowest price then, cheap start hour, usual lowest price then, days it ran out
    (none listed, or under a tenth of the usual), days seen, start hour of the most new listings or None].
    rows = [(ts, low, market, units, sold, new, value)]; snaps = every snapshot time of the house.
    None when the item doesn't reliably go thin, or the thin hours aren't dearer."""
    since = now - TIMING_DAYS * DAY
    seen = {r[0]: r for r in rows if r[0] >= since}
    hours: dict[int, list] = {h: [] for h in range(24)}
    per_day: dict[int, int] = {}
    for ts in snaps:
        if ts < since:
            continue
        r = seen.get(ts)
        hours[time.gmtime(ts).tm_hour].append((ts, r[3] if r else 0, r[1] if r else None, (r[5] if r else 0) or 0))
        per_day[ts // DAY] = per_day.get(ts // DAY, 0) + 1
    days = sum(1 for n in per_day.values() if n >= 18)
    if days < TIMING_MIN_DAYS:
        return None
    all_units = [u for v in hours.values() for _, u, _, _ in v]
    usual = statistics.median(all_units) if all_units else 0
    if usual < 5:
        return None
    med_units = {h: statistics.median([u for _, u, _, _ in v]) for h, v in hours.items() if v}
    med_low = {h: statistics.median(lows) for h, v in hours.items() if (lows := [lo for _, _, lo, _ in v if lo])}
    med_new = {h: statistics.mean([n for _, _, _, n in v]) for h, v in hours.items() if v}
    if len(med_units) < 20 or len(med_low) < 20:
        return None

    def window(values: dict, start: int) -> list:
        return [values[(start + i) % 24] for i in range(TIMING_WINDOW) if (start + i) % 24 in values]

    def mean_of(values: dict, start: int) -> float:
        got = window(values, start)
        return statistics.mean(got) if len(got) == TIMING_WINDOW else float("inf")

    thin = min(range(24), key=lambda h: mean_of(med_units, h))
    cheap = min(range(24), key=lambda h: mean_of(med_low, h))
    thin_low = [lo for i in range(TIMING_WINDOW) for _, _, lo, _ in hours[(thin + i) % 24] if lo]
    cheap_low = [lo for i in range(TIMING_WINDOW) for _, _, lo, _ in hours[(cheap + i) % 24] if lo]
    if not thin_low or not cheap_low:
        return None
    thin_p, cheap_p = statistics.median(thin_low), statistics.median(cheap_low)
    if mean_of(med_units, thin) > usual * TIMING_THIN or thin_p < cheap_p * TIMING_DEARER:
        return None
    out = {ts // DAY for v in hours.values() for ts, u, _, _ in v if u < max(1, usual * 0.1)}
    if thin_p > cheap_p * 2:                         # one stray overpriced listing, not a real price
        if len(out) < 2:
            return None
        thin_p = None
    flood = None
    if any(med_new.values()):                        # the stretch with the most new listings: others relisting
        flood = max(range(24), key=lambda h: sum(window(med_new, h)))
    return [thin, round(thin_p) if thin_p else None, cheap, round(cheap_p), len(out), days, flood]


def weekend_effect(hourly: list[tuple], daily: list[tuple], covered: dict[int, float] | None = None) -> dict | None:
    """hourly = [(ts, low, market, units, sold)], daily = [(day, low, market, units, sold, n)].
    Returns how weekend prices, units listed and sales compare with the weekdays around them, or None."""
    covered = covered or {}
    weekends: dict[int, list] = {}          # Saturday's day number -> points
    weekdays: dict[int, list] = {}          # day number -> points
    for h in hourly:
        ts, _, market, units, sold = h[:5]
        day, wd, hour = _day_info(ts)
        point = (hour, market, units, sold, covered.get(ts, 0.0), h[5] if len(h) > 5 else None)
        if wd >= 5:
            weekends.setdefault(day - (wd - 5), []).append(point)
        else:
            weekdays.setdefault(day, []).append(point)
    old_weekends: dict[int, list] = {}      # older weeks, kept only as one row per day
    old_weekdays: dict[int, float] = {}     # any full weekday: from the daily rows or the hourly ones
    old_units: dict[int, float] = {}
    for day, points in weekdays.items():
        if len(points) >= FULL_DAY:
            old_weekdays[day] = statistics.mean(p[1] for p in points)
    for day_ts, _, market, units, _, n in daily:
        if n < FULL_DAY:
            continue
        day, wd, _ = _day_info(day_ts + 12 * 3600)
        if wd >= 5:
            old_weekends.setdefault(day - (wd - 5), []).append(market)
            old_units.setdefault(day - (wd - 5), []).append(units)
        else:
            old_weekdays.setdefault(day, market)

    results = []
    for sat, points in weekends.items():
        before = [p for d in range(sat - 5, sat) for p in weekdays.get(d, [])]
        after = [p for d in range(sat + 2, sat + 7) for p in weekdays.get(d, [])]
        around = before + after
        by_hour_we: dict[int, list] = {}
        by_hour_wd: dict[int, list] = {}
        for p in points:
            by_hour_we.setdefault(p[0], []).append(p)
        for p in around:
            by_hour_wd.setdefault(p[0], []).append(p)
        hours = sorted(set(by_hour_we) & set(by_hour_wd))
        if len(hours) < WEEKEND_MIN_HOURS:
            continue
        both = (len(set(by_hour_we) & {p[0] for p in before}) >= WEEKEND_MIN_HOURS and
                len(set(by_hour_we) & {p[0] for p in after}) >= WEEKEND_MIN_HOURS)
        price = [_ratio([p[1] for p in by_hour_we[h]], [p[1] for p in by_hour_wd[h]]) for h in hours]
        supply = [_ratio([p[2] for p in by_hour_we[h]], [p[2] for p in by_hour_wd[h]]) for h in hours]
        price = [r for r in price if r]
        supply = [r for r in supply if r]
        if not price:
            continue
        sales = None
        we_watch = [p for h in hours for p in by_hour_we[h] if p[4]]
        wd_watch = [p for h in hours for p in by_hour_wd[h] if p[4]]
        we_hours, wd_hours = sum(p[4] for p in we_watch), sum(p[4] for p in wd_watch)
        if we_hours >= WEEKEND_SALES_HOURS and wd_hours >= WEEKEND_SALES_HOURS:
            wd_rate = sum(p[3] for p in wd_watch) / wd_hours
            if wd_rate > 0:
                sales = (sum(p[3] for p in we_watch) / we_hours) / wd_rate
        new = None                                           # units newly listed per watched hour
        we_new = [p for p in we_watch if p[5] is not None]
        wd_new = [p for p in wd_watch if p[5] is not None]
        we_nh, wd_nh = sum(p[4] for p in we_new), sum(p[4] for p in wd_new)
        if we_nh >= WEEKEND_SALES_HOURS and wd_nh >= WEEKEND_SALES_HOURS:
            wd_rate = sum(p[5] for p in wd_new) / wd_nh
            if wd_rate > 0:
                new = (sum(p[5] for p in we_new) / we_nh) / wd_rate
        results.append({
            "sat": sat, "price": statistics.median(price), "supply": statistics.median(supply) if supply else None,
            "sales": sales, "new": new, "hours": len(hours), "full": both,
            "we_units": statistics.median(p[2] for h in hours for p in by_hour_we[h]),
            "wd_units": statistics.median(p[2] for h in hours for p in by_hour_wd[h]),
            "we_price": statistics.median(p[1] for h in hours for p in by_hour_we[h]),
            "wd_price": statistics.median(p[1] for h in hours for p in by_hour_wd[h]),
        })
    for sat, markets in old_weekends.items():
        around = [old_weekdays[d] for d in list(range(sat - 5, sat)) + list(range(sat + 2, sat + 7)) if d in old_weekdays]
        full = any(d in old_weekdays for d in range(sat - 5, sat)) and any(d in old_weekdays for d in range(sat + 2, sat + 7))
        r = _ratio(markets, around) if len(around) >= 2 else None
        if r:
            results.append({"sat": sat, "price": r, "supply": None, "sales": None, "new": None, "hours": 24, "full": full,
                            "we_price": statistics.median(markets), "wd_price": statistics.median(around),
                            "we_units": statistics.median(old_units[sat]), "wd_units": None})
    if not results:
        return None
    # Weekdays on one side only can't tell a weekend effect from a price that is rising or falling
    # anyway, so such a weekend is used only while there is nothing better, as an early look.
    full = [r for r in results if r["full"]]
    one_sided = not full
    results = full or results

    def mid(key):
        values = [r[key] for r in results if r[key] is not None]
        return statistics.median(values) - 1 if values else None
    change = mid("price")
    same_way = all((r["price"] > 1) == (change > 0) for r in results) if change else False
    latest = max(results, key=lambda r: r["sat"])
    return {
        "change": change, "supply": mid("supply"), "sales": mid("sales"), "new": mid("new"),
        "weekends": len(results), "consistent": len(results) >= 2 and same_way, "one_sided": one_sided,
        "weekday_price": round(latest["wd_price"]), "weekend_price": round(latest["we_price"]),
        "units": min(u for u in (latest["we_units"], latest["wd_units"]) if u is not None),
    }


def weekend_usable(s: dict) -> bool:
    """Only items with enough units listed and a fairly steady price say anything about weekends."""
    w = s.get("weekend")
    return bool(w) and not s["mixed"] and w["units"] >= WEEKEND_MIN_UNITS and s["spread"] <= WEEKEND_MAX_SPREAD


def weekend_listed(s: dict) -> bool:
    """Items are only named once a weekend had weekdays on both sides: before that, a price that is simply
    moving looks just like a weekend effect (the overall figure for the house is still given, marked early)."""
    return weekend_usable(s) and not s["weekend"]["one_sided"]


def weekend_index(stats: dict[int, dict]) -> dict | None:
    """The whole auction house: the median over the items weekend_usable() accepts."""
    rows = [s["weekend"] for s in stats.values() if weekend_usable(s)]
    if not rows:
        return None

    def mid(key):
        values = [r[key] for r in rows if r[key] is not None]
        return statistics.median(values) if values else None
    return {"change": mid("change"), "supply": mid("supply"), "sales": mid("sales"), "new": mid("new"), "items": len(rows),
            "weekends": max(r["weekends"] for r in rows), "one_sided": all(r["one_sided"] for r in rows),
            "up": sum(r["consistent"] and r["change"] >= 0.05 for r in rows),
            "down": sum(r["consistent"] and r["change"] <= -0.05 for r in rows)}


# =========================================================================== the deal finder
# Every signal below proposes "buy these listings, sell them for this", with the reasons in plain words.
# Per item the strongest proposal (expected profit x confidence) leads and the others are added as "Also".
# Facts about the item that aren't a reason to buy on their own (new listings, weekend, hour of day,
# floor, players levelling) are added as context, and some lower the confidence.
MAX_DAYS_TO_SELL = 2                # never buy more than about 2 days of sales
MIN_DEAL_PROFIT = 50                # copper
DEALS_PER_HOUSE = 60
CRAFTS_PER_HOUSE = 300
PROFESSION_IDS = {"Tailoring": 197, "Cooking": 185, "Leatherworking": 165, "Skinning": 393, "Enchanting": 333,
                  "Mining": 186, "Blacksmithing": 164, "Engineering": 202, "Fishing": 356, "Alchemy": 171,
                  "Herbalism": 182, "First Aid": 129}
# Crafting materials sold by trade-goods merchants: their merchant price counts if it beats the auction house
VENDOR_REAGENTS = {
    "Coarse Thread", "Fine Thread", "Silken Thread", "Heavy Silken Thread", "Rune Thread", "Empty Vial",
    "Leaded Vial", "Crystal Vial", "Imbued Vial", "Weak Flux", "Strong Flux", "Salt", "Mild Spices", "Hot Spices",
    "Soothing Spices", "Refreshing Spring Water", "Ice Cold Milk", "Bleach", "Red Dye", "Blue Dye", "Green Dye",
    "Black Dye", "Gray Dye", "Yellow Dye", "Purple Dye", "Orange Dye", "Pink Dye", "Simple Wood", "Star Wood",
    "Coal", "Fishing Line", "Nightcrawlers", "Shiny Bauble", "Copper Rod", "Wooden Stock", "Heavy Stock",
    "Heavy Leather Ball", "Simple Flour", "Holy Spice", "Rune of Teleportation", "Gyrochronatom"}
LEVEL_BAND = 10


def take(rows: list[tuple[int, int]], max_price: float, limit: int) -> list[tuple[int, int]]:
    """The cheapest listings up to max_price, at most `limit` units."""
    out, n = [], 0
    for p, q in sorted(rows):
        if p > max_price or n >= limit:
            break
        out.append((p, min(q, limit - n)))
        n += out[-1][1]
    return out


def lots_profit(lots, resale: float, cut: float) -> int:
    return round(sum((resale * (1 - cut) - p) * q for p, q in lots))


def money_pct(v: float) -> str:
    return f"{v * 100:+.0f}%"


def band_label(band: int) -> str:
    return f"{band * LEVEL_BAND + 1}-{(band + 1) * LEVEL_BAND}"


def level_demand(hourly: dict[int, list], covered: dict[int, float], levels: dict[int, int], now: int) -> dict | None:
    """Players levelling up: each level band's share of all sales in the last 3 days against the 11 days
    before. Blizzard publishes no player counts, so the auction house's own sales are the measure."""
    watch = {ts: hrs for ts, hrs in covered.items() if hrs}
    cut = now - 3 * DAY
    hrs_recent = sum(h for ts, h in watch.items() if ts > cut)
    hrs_before = sum(h for ts, h in watch.items() if now - 14 * DAY < ts <= cut)
    if hrs_recent < 12 or hrs_before < 24:
        return None
    sold: dict[int, list] = {}
    for item, rows in hourly.items():
        lvl = levels.get(item) or 0
        if lvl < 1:
            continue
        band = (min(lvl, 60) - 1) // LEVEL_BAND
        for h in rows:
            if h[0] in watch and h[4]:
                sold.setdefault(band, [0, 0])[0 if h[0] > cut else 1] += h[4]
    total_r = sum(v[0] for v in sold.values())
    total_b = sum(v[1] for v in sold.values())
    if not total_r or not total_b:
        return None
    bands = {}
    for band, (r, b) in sorted(sold.items()):
        share_r, share_b = r / total_r, b / total_b
        if share_b > 0.01:
            bands[band] = {"recent": share_r, "before": share_b, "growth": share_r / share_b - 1}
    return {"bands": bands, "activity": (total_r / hrs_recent) / (total_b / hrs_before) - 1,
            "hours": (hrs_recent, hrs_before)}


def steady_market(s: dict) -> bool:
    """Deep and steady enough that a single listing doesn't swing the figures."""
    return (s.get("units_usual") or 0) >= WEEKEND_MIN_UNITS and s["spread"] <= WEEKEND_MAX_SPREAD


def per_day(v: float) -> str:
    return f"{v:.0f}" if v >= 10 else f"{v:.1f}"


def context(s: dict, levels: dict | None, lvl: int, skip: str = "") -> tuple[list[str], float]:
    """Facts about one item worth knowing before buying, and a confidence factor (1 = no change)."""
    notes, factor = [], 1.0
    if s["sales_hours"] >= MIN_SALES_HOURS:
        notes.append(f"Sells about {per_day(s['sold_per_day'])} a day (estimate from {s['sales_hours']:.0f} watched hours).")
    if s.get("units_usual") and skip != "stock":
        notes.append(f"{s['units']} listed now; usually about {s['units_usual']:.0f}.")
    f = s.get("flow")
    if f and f["new_before"]:
        change = f["new_recent"] / f["new_before"] - 1
        notes.append(f"New listings: about {f['new_recent']:.0f} a day in the last day against {f['new_before']:.0f} "
                     f"a day before ({money_pct(change)}); sales {f['sold_recent']:.0f} against {f['sold_before']:.0f} a day.")
        if change >= 0.5:
            notes.append("Warning: more stock is arriving than usual, so the price may fall.")
            factor *= 0.85
    if s["avg3"] and s["avg14"]:
        t = s["avg3"] / s["avg14"] - 1
        if abs(t) >= 0.05:
            notes.append(f"Price over the last 3 days is {money_pct(t)} against the last 14.")
    fl = s.get("floor")
    if fl and skip != "floor":
        nxt = f"next real stock at {gold(fl['next'])} ({money_pct(fl['gap'])})" if fl["next"] else "almost nothing above"
        notes.append(f"Floor: {fl['units']} listed at {gold(fl['price'])}, {nxt}"
                     + (f"; sales clear it in about {clears(fl['clear_days'])}." if fl["clear_days"] else "."))
    w = s.get("weekend")
    if weekend_listed(s) and skip != "weekend":
        how = "every weekend" if w["consistent"] else f"{w['weekends']} weekend(s) seen"
        extra = f", new listings {money_pct(w['new'])}" if w.get("new") is not None else ""
        notes.append(f"At the weekend the price is usually {money_pct(w['change'])} ({how}){extra}.")
    hp = s.get("hour_profile") or {}
    if len(hp) >= 6 and skip != "hour" and steady_market(s):
        lo, hi = min(hp, key=hp.get), max(hp, key=hp.get)
        if hp[hi] / hp[lo] >= 1.08:
            notes.append(f"Cheapest around {lo:02d}:00 and dearest around {hi:02d}:00 server time "
                         f"({money_pct(hp[hi] / hp[lo] - 1)}).")
    if levels and lvl and skip != "level":
        g = levels["bands"].get((min(lvl, 60) - 1) // LEVEL_BAND)
        if g and abs(g["growth"]) >= 0.15:
            notes.append(f"Items for levels {band_label((min(lvl, 60) - 1) // LEVEL_BAND)} made {g['recent']:.0%} of "
                         f"sales in the last 3 days against {g['before']:.0%} before: demand is "
                         f"{'rising as players level up' if g['growth'] > 0 else 'moving to other levels'}.")
    return notes, factor


FLIP_ONLY = True                    # only flips between auction houses: the least speculative kind of deal
FLIP_MIN_HOURS = 10                 # hours of prices at the other house before a flip is suggested
QUICK_FLIP_HOURS = 12               # a trip whose units sell within this long at the other house
PRICE_SALES_HOURS = 10              # watched hours with sale prices needed before they are used


# Volume: cheap items that sell slowly aren't worth the trip, and items that sell in bulk are the safest.
LOW_VOLUME_PER_DAY = 10             # under this many a day sold at your price is slow...
CHEAP_RESALE = 2 * 10000            # ...and slow items selling for under 2g are left out
GEAR_BARGAIN_RESALE = 5 * 10000     # except armour and weapons worth 5g or more...
GEAR_BARGAIN_SHARE = 0.6            # ...that can be bought for 60% of that or less
GEAR_CLASSES = (2, 4)               # Blizzard's item classes: weapons, armour
MIN_FLIP_PROFIT = 20 * 100          # 20s: smaller deals aren't worth the trip
HIGH_VOLUME, VERY_HIGH_VOLUME = 100, 1000      # sold a day at your price
VOLUME_BOOST = {VERY_HIGH_VOLUME: 1.5, HIGH_VOLUME: 1.25}     # ranking: profit x confidence x this


def deal_per_day(row: list) -> float:
    """Units a day sold at the deal's price: for flips at the other house, otherwise there is no figure."""
    return (row[9] or 0) if len(row) > 9 else 0


def volume_label(per_day_at: float) -> str:
    return ("Very high volume" if per_day_at >= VERY_HIGH_VOLUME else
            "High volume" if per_day_at >= HIGH_VOLUME else "")


def volume_boost(per_day_at: float) -> float:
    return next((b for v, b in sorted(VOLUME_BOOST.items(), reverse=True) if per_day_at >= v), 1.0)


def keep_deal(row: list, item_class: int | None) -> bool:
    """Leave out deals too small to bother with, and cheap items that sell slowly, unless it's armour or a
    weapon worth something bought well under its price."""
    low, resale, profit = row[1], row[2], row[4]
    if len(row) <= 9:                # not a flip: no figure for sales at the price, so only the profit rule
        return profit >= MIN_FLIP_PROFIT
    if item_class in GEAR_CLASSES and resale >= GEAR_BARGAIN_RESALE and low <= resale * GEAR_BARGAIN_SHARE:
        return True
    if profit < MIN_FLIP_PROFIT:
        return False
    return not (deal_per_day(row) < LOW_VOLUME_PER_DAY and resale < CHEAP_RESALE)


def trip_volume(o: dict, price: float, book: list[tuple[int, int]]) -> dict:
    """How well an item sells at the other house at `price`: units a day sold at that price or above (from
    the listed price of what sold, recorded from 0.9 on; until enough hours have it, all sales), units listed
    there at or under that price (they sell before yours), and whether sales held up in the last day."""
    total = o["sold_per_day"]
    known = o.get("value_hours", 0) >= PRICE_SALES_HOURS
    value_at = None
    if known:
        hits = [(p, u) for p, u in o.get("sales_prices") or [] if p >= price * 0.98]
        per_day_at = sum(u for _, u in hits) / max(1.0, o["value_hours"]) * 24
        value_at = round(sum(p * u for p, u in hits) / max(1.0, o["value_hours"]) * 24)
    else:
        per_day_at = total
    ahead = sum(q for p, q in book if p <= price * 1.01)
    f = o.get("flow")
    steady = not f or not f["sold_before"] or f["sold_recent"] >= f["sold_before"] * 0.7
    trend = (f" ({per_day(f['sold_recent'])} a day in the last day, {per_day(f['sold_before'])} before)"
             if f and f["sold_before"] else "")
    if known:
        text = (f"Volume there: about {per_day(total)} sold a day{trend}; {per_day(per_day_at)} a day at "
                f"{gold(round(price))} or more. {o['units']} listed there now, {ahead} of them at or under that price.")
    else:
        text = (f"Volume there: about {per_day(total)} sold a day{trend}. {o['units']} listed there now, {ahead} of "
                f"them at or under {gold(round(price))}. (Sale prices are recorded from now on, so soon this will "
                f"also say how many sold at your price.)")
    return {"per_day": per_day_at, "value": value_at, "ahead": ahead, "steady": steady, "known": known, "text": text}


def candidates(item: int, s: dict, rows: list[tuple[int, int]], cut: float, kind: str, others: dict,
               vendor: tuple[int, int] | None, levels: dict | None, lvl: int, weekday: int, dip: list | None) -> list[dict]:
    """Every reason to buy this item now: [{label, low, resale, units, profit, conf, reasons, skip}]."""
    out = []
    settled = not s["mixed"] and s["days"] >= MIN_DAYS and s["hours"] >= 24
    sold = s["sold_per_day"] if s["sales_hours"] >= MIN_SALES_HOURS else 0.0
    limit = max(1, int(sold * MAX_DAYS_TO_SELL))
    conf = confidence(s)

    def add(label, lots, resale, factor, reasons, skip="", c=None, no_cut=False):
        profit = lots_profit(lots, resale, 0 if no_cut else cut)
        if lots and profit >= MIN_DEAL_PROFIT:
            out.append({"label": label, "low": lots[0][0], "resale": round(resale), "units": sum(q for _, q in lots),
                        "profit": profit, "conf": max(1, min(99, round((c if c is not None else conf) * factor))),
                        "reasons": reasons, "skip": skip})

    if dip:                                                          # the 0.4 rule: a short dip
        _, low, resale, units, profit, _ = dip
        lots = take(rows, s["fair"] * 0.85, units)
        add("Dip", lots, resale, 1.0,
            [f"Dip: {1 - low / s['fair']:.0%} under its usual {gold(s['fair'])} ({s['days']} days of prices), "
             f"and the price isn't simply falling. It was this cheap only {s['cheap_share']:.0%} of the time.",
             f"Sell for {gold(resale)}: the usual price, but no higher than the next listing."])

    if vendor and vendor[0] > 0:                                     # a merchant pays more than the asking price
        lots = [(p, q) for p, q in sorted(rows) if p < vendor[0] * 0.98]
        add("Vendor", lots, vendor[0], 1.0,
            [f"A merchant pays {gold(vendor[0])} each, more than the {gold(rows[0][0]) if rows else '?'} asked. "
             f"Buy and sell to any merchant: no auction, no waiting, no risk."], c=95, no_cut=True)

    for other, (ostats, ocut, *obook) in others.items():             # cheaper here than at the other house
        o = ostats.get(item)
        empty = False
        if not o and len(obook) > 1 and item in obook[1]:          # none listed there now: yours set the price
            o, empty = obook[1][item], True
        enough = o["hours"] >= FLIP_MIN_HOURS if (o and FLIP_ONLY) else (o and o["days"] >= MIN_DAYS)
        if not o or o["mixed"] or s["mixed"] or not enough or o["sales_hours"] < MIN_SALES_HOURS \
                or o["sold_per_day"] < 1:
            continue
        # sold out there: its usual price, no higher than the last 3 days' average (others will soon relist)
        resale = min(o["fair"], o.get("avg3") or o["fair"]) if empty else min(o["fair"], o["low"])
        vol = trip_volume(o, resale, [] if empty else (obook[0] if obook else {}).get(item, []))
        if vol["per_day"] < 1 or (FLIP_ONLY and not vol["known"]):
            continue                                     # it doesn't sell there at that price (or not shown yet)
        # at most 1 day of its sales there at your price, and half of what is listed there: others sell too.
        # Listings already there at or under that price sell first, so yours must clear within
        # MAX_DAYS_TO_SELL counting them: when they alone fill that, there's no room for yours.
        room = int(min(vol["per_day"], o["units"] / 2, vol["per_day"] * MAX_DAYS_TO_SELL - vol["ahead"]))
        if empty:                                        # half a day of sales: others relist before long
            room = int(vol["per_day"] / 2)
        if room < 1:
            continue
        lots = take(rows, resale * (1 - ocut) * 0.85, room)
        profit = lots_profit(lots, resale, ocut)
        if lots and profit >= MIN_DEAL_PROFIT:
            units = sum(q for _, q in lots)
            hours = (vol["ahead"] + units) / vol["per_day"] * 24
            quick = hours <= QUICK_FLIP_HOURS and vol["steady"]
            factor = 0.9 * (1.1 if quick else 0.75 if hours > 24 * MAX_DAYS_TO_SELL else 1.0)
            if not vol["steady"]:
                factor *= 0.8
            if empty:
                factor *= 0.85                           # yours set the price, until others relist
            reasons = [(f"None listed at {other} right now (last seen {ago_text(o['last_seen'])}, lowest then "
                        f"{gold(o['last_low'])}): yours would set the price. Usual there {gold(o['fair'])}; list "
                        f"at about {gold(resale)}." if empty else
                        f"At {other} it sells for about {gold(resale)} (lowest there now {gold(o['low'])}, "
                        f"usual {gold(o['fair'])}).") + f" After {other}'s {ocut:.0%} cut you keep "
                       f"{gold(round(resale * (1 - ocut)))} each.",
                       vol["text"],
                       (f"Quick flip: your {units} would sell in about {hours:.0f} hours there." if quick else
                        f"Your {units} would take about {clears(hours / 24)} to sell there at today's rate."),
                       f"Buy here, take them to {other} and list them there."]
            if not vol["steady"]:
                reasons.append(f"Warning: sales at {other} have slowed in the last day.")
            out.append({"label": f"Sell at {other}", "low": lots[0][0], "resale": round(resale), "units": units,
                        "profit": profit, "conf": round(confidence(o) * factor), "reasons": reasons, "skip": "",
                        "quick": quick, "flip": [other, round(vol["per_day"], 1), vol["value"]],
                        "warned": not vol["steady"]})

    fl = s.get("floor")
    if fl and fl["flip"]:                                            # buy what's under the floor, relist at it
        lots = take(rows, fl["price"] * FLIP_UNDER, fl["flip_units"])
        add("Floor flip", lots, fl["price"] - 1, 0.85,
            [f"Floor: {fl['units']} listed at {gold(fl['price'])}, the usual price. {fl['flip_units']} are listed at "
             f"least 5% under it: buy them and relist at {gold(fl['price'] - 1)}, just under the floor, where yours "
             f"sell first (about {fl['flip_units'] / sold * 24:.0f} hours of sales)." if sold else ""], skip="floor")
    if (fl and settled and sold and fl["next"] and fl["clear_days"] is not None and fl["clear_days"] <= MAX_DAYS_TO_SELL
            and fl["gap"] >= 0.25 and fl["next"] <= s["fair"] * 1.3):
        lots = take(rows, fl["price"] * (1 + FLOOR_BAND), fl["in_front"] + fl["units"])
        add("Buy the floor", lots, fl["next"] - 1, 0.6,
            [f"Floor: {fl['units']} at {gold(fl['price'])} with only {fl['thin']} more before {gold(fl['next'])} "
             f"({money_pct(fl['gap'])}). Buying the floor and everything cheaper costs "
             f"{gold(sum(p * q for p, q in lots))}; relisted at {gold(fl['next'] - 1)} it sells in about "
             f"{clears(fl['clear_days'])} at today's rate.",
             "Risk: other sellers may list at the new price, or under it."], skip="floor")

    f = s.get("flow")
    target = s.get("q3")
    if target:
        target = min(target, round(s["fair"] * 1.5))
    # the slower signals need a market deep and steady enough that one listing doesn't swing it
    steady = settled and steady_market(s)
    normal_price = s["fair"] * 0.85 <= s["low"] <= s["fair"] * 1.02
    if steady and sold >= 1 and target and target > s["fair"] * 1.08 and normal_price:
        reasons = []
        if f and f["new_before"] and f["new_recent"] <= f["new_before"] * 0.6 and f["sold_recent"] >= f["sold_before"] * 0.8:
            reasons.append(f"Fewer new listings: about {f['new_recent']:.0f} a day in the last day against "
                           f"{f['new_before']:.0f} before, while sales held up ({f['sold_recent']:.0f} against "
                           f"{f['sold_before']:.0f} a day). With the same demand and less stock the price usually rises.")
        if s.get("units_usual") and s["units"] <= s["units_usual"] * 0.5 and (not f or f["sold_recent"] >= f["sold_before"] * 0.8):
            reasons.append(f"Stock is low: {s['units']} listed against usually {s['units_usual']:.0f}.")
        if reasons:
            reasons.append(f"Its price is still normal ({gold(s['low'])}). Sell for {gold(target)}: the top of its "
                           f"usual range in the last 14 days. This waits for the rise, so it is less certain.")
            add("Supply falling", take(rows, target * (1 - cut) * 0.9, limit), target, 0.65, reasons, skip="stock")

    hp = s.get("hour_profile") or {}
    now_r = hp.get(s.get("hour_now"))
    if steady and sold >= 1 and len(hp) >= 6 and now_r and now_r <= 0.93:
        dear = max(hp, key=hp.get)
        if hp[dear] >= 1.04:
            resale = min(s["q3"] or s["fair"], round(s["day1"] * hp[dear]), round(s["fair"] * 1.2))
            add("Time of day", take(rows, resale * (1 - cut) * 0.9, max(1, int(sold))), resale, 0.7,
                [f"It is usually {1 - now_r:.0%} cheaper at this hour ({s['hour_now']:02d}:00 server time) and "
                 f"{money_pct(hp[dear] - 1)} around {dear:02d}:00. Buy now, list it for {gold(resale)} later today."],
                skip="hour")

    w = s.get("weekend")
    if settled and sold >= 1 and weekend_listed(s) and w["change"] >= 0.08 and weekday <= 3:
        resale = w["weekend_price"]
        add("Weekend rise", take(rows, resale * (1 - cut) * 0.9, limit), resale, 0.75 if w["consistent"] else 0.55,
            [f"At the weekend it is usually {money_pct(w['change'])} dearer "
             f"({'every weekend' if w['consistent'] else str(w['weekends']) + ' weekend(s) seen'}); about "
             f"{gold(resale)} last weekend. Buy on a weekday, sell on Saturday or Sunday."], skip="weekend")

    if steady and levels and lvl and f and target and target > s["fair"] * 1.08 and normal_price:
        g = levels["bands"].get((min(lvl, 60) - 1) // LEVEL_BAND)
        if g and g["growth"] >= 0.15 and f["sold_before"] and f["sold_recent"] >= f["sold_before"] * 1.1:
            add("Levelling demand", take(rows, target * (1 - cut) * 0.9, limit), target, 0.55,
                [f"More players are reaching levels {band_label((min(lvl, 60) - 1) // LEVEL_BAND)}: those items made "
                 f"{g['recent']:.0%} of all sales in the last 3 days against {g['before']:.0%} before, and this one "
                 f"sells {f['sold_recent'] / f['sold_before'] - 1:+.0%} faster. Buy at today's normal price, sell for "
                 f"{gold(target)} as demand grows."], skip="level")
    if FLIP_ONLY:
        out = [c for c in out if c.get("flip")]
    return out


def choose(item: int, cands: list[dict], s: dict, levels, lvl) -> list | None:
    """The strongest proposal, with the others and the context added to its reasons."""
    if not cands:
        return None
    cands.sort(key=lambda c: c["profit"] * c["conf"], reverse=True)
    best = cands[0]
    notes, factor = context(s, levels, lvl, best["skip"])
    reasons = [r for r in best["reasons"] if r]
    if best.get("learn"):
        reasons.append(best["learn"])
    reasons += [f"Also: {c['label'].lower()} (about {gold(c['profit'])})." for c in cands[1:]]
    reasons += notes
    why = best["label"] + (" (quick)" if best.get("quick") else "") + (f" +{len(cands) - 1}" if len(cands) > 1 else "")
    conf = max(1, round(best["conf"] * factor))
    best["raw_shown"] = max(1, round(best.get("raw", best["conf"]) * factor))     # before the track record
    # flips add: [house to sell at, units a day sold there at the resale price or more, their value a day]
    return [item, best["low"], best["resale"], best["units"], best["profit"], conf, why, reasons] + (best.get("flip") or [])


def find_crafts(stats: dict, recipes: list[dict], vendor: dict, item_names: dict, cut: float,
                levels, item_levels) -> list:
    """Recipes whose materials, bought now, cost clearly less than the item sells for.
    Each = [item, recipe name, profession id, cost per item, resale, units, profit, conf, why, reasons]."""
    best: dict[int, list] = {}
    for r in recipes:
        s = stats.get(r["item"])
        if not s or s["mixed"] or s["days"] < MIN_DAYS or s["sales_hours"] < MIN_SALES_HOURS or s["sold_per_day"] < 1:
            continue
        cost, parts, crafts = 0.0, [], max(1, int(s["sold_per_day"] * MAX_DAYS_TO_SELL / r["qty"]))
        for item, qty in r["reagents"]:
            rs, v = stats.get(item), vendor.get(item)
            price, where = (rs["market"], "auction house") if rs else (None, "")
            if v and v[1] and item_names.get(item) in VENDOR_REAGENTS and (price is None or v[1] < price):
                price, where = v[1], "merchant"
            if price is None:
                break
            if where == "auction house":
                crafts = min(crafts, rs["units"] // qty)
            cost += price * qty
            parts.append(f"{qty} x {item_names.get(item) or f'item {item}'} ({gold(price)}, {where})")
        else:
            if crafts < 1:
                continue
            per = cost / r["qty"]
            resale = min(s["fair"], s["low"])
            gain = resale * (1 - cut) - per
            if gain <= 0 or gain < per * 0.10:
                continue
            units = max(1, round(crafts * r["qty"]))
            profit = round(gain * units)
            if profit < MIN_DEAL_PROFIT:
                continue
            notes, factor = context(s, levels, item_levels.get(r["item"]) or 0)
            reasons = [f"Craft it ({r['profession']}: {r['name']}). Materials: " + ", ".join(parts)
                       + f" = {gold(round(per))} per item.",
                       f"It sells for about {gold(resale)} (usual {gold(s['fair'])}); after the {cut:.0%} cut you keep "
                       f"{gold(round(resale * (1 - cut)))}, so about {gold(round(gain))} profit each. Make up to "
                       f"{units}: about {MAX_DAYS_TO_SELL} days of sales."] + notes
            row = [r["item"], r["name"], PROFESSION_IDS.get(r["profession"]), round(per), round(resale), units,
                   profit, max(1, round(confidence(s) * factor)), "Craft", reasons]
            if r["item"] not in best or row[6] > best[r["item"]][6]:
                best[r["item"]] = row
    rows = sorted(best.values(), key=lambda c: c[6] * c[7], reverse=True)
    return rows[:CRAFTS_PER_HOUSE]


def build(db, houses: list[tuple[str, int]], now: int | None = None, replay: bool = False) -> tuple[dict, dict]:
    """Stats for every item in each house's newest snapshot, plus deals. Returns (houses, deals).
    replay=True rebuilds the deals as they would have been at `now` from the history alone (see replay())."""
    now = now or int(time.time())
    record = None if replay else track_record(db, now)
    out_houses, out_deals = {}, {}
    item_levels = {i: l for i, l in db.execute("SELECT item, lvl FROM item_names WHERE lvl > 0")}
    item_class = dict(db.execute("SELECT item, cls FROM item_info"))
    for kind, house_id in houses:
        snap = db.execute("SELECT MAX(ts) FROM snapshots WHERE house=? AND ts<=?", (house_id, now)).fetchone()[0]
        if not snap:
            continue
        covered = dict(db.execute("SELECT ts, covered FROM snapshots WHERE house=? AND ts<=?", (house_id, now)))
        snap_times = sorted(covered)
        hourly: dict[int, list] = {}
        for item, ts, low, market, units, sold, new, value in db.execute(
                "SELECT item, ts, low, market, units, sold, new, sold_value FROM prices WHERE house=? AND ts<=? "
                "ORDER BY ts", (house_id, now)):
            hourly.setdefault(item, []).append((ts, low, market, units, sold, new, value))
        daily: dict[int, list] = {}
        for item, day, low, market, units, sold, n in db.execute(
                "SELECT item, day, low, market, units, sold, n FROM daily WHERE house=? AND day<=? ORDER BY day",
                (house_id, now)):
            daily.setdefault(item, []).append((day, low, market, units, sold, n))
        stats = {item: item_stats(rows, daily.get(item, []), now, covered)
                 for item, rows in hourly.items() if rows[-1][0] == snap}
        # sold out: none listed at the latest snapshot, but seen in the last few days and selling. Kept apart
        # (no price now), for flips into an empty house and for when to list
        gone: dict[int, dict] = {}
        if not replay:
            for item, rows in hourly.items():
                if rows[-1][0] != snap and rows[-1][0] >= snap - SOLD_OUT_DAYS * DAY and len(rows) >= 24:
                    g = item_stats(rows, daily.get(item, []), now, covered)
                    if (g["sold_per_day"] or 0) >= 2 and not g["mixed"]:
                        g.update(units=0, empty=True, last_seen=rows[-1][0], last_low=rows[-1][1],
                                 timing=list_timing(rows, snap_times, now))
                        gone[item] = g
        by_item: dict[int, list[tuple[int, int]]] = {}
        book: dict[int, list[tuple]] = {}
        for item, qty, price, var, left in db.execute(
                "SELECT item, qty, price, variant, time_left FROM prev_auctions WHERE house=?", (house_id,)):
            if var and item in stats:
                stats[item]["mixed"] = True          # random-suffix gear: one id, several different items
            if price and not replay:
                by_item.setdefault(item, []).append((price, qty))
                book.setdefault(item, []).append((price, qty, left))
        if replay:              # past listings aren't kept: only the lowest price and the units (no floors)
            by_item = {i: [(s["low"], s["units"])] for i, s in stats.items() if s["low"]}
        cut = AH_CUT_NEUTRAL if kind == "Blackwater" else AH_CUT
        for item, rows in hourly.items():
            if item in stats:
                stats[item]["weekend"] = weekend_effect(rows, daily.get(item, []), covered)
                stats[item]["floor"] = floor_info(book.get(item, []), stats[item], cut)
                st = stats[item]                     # only for items that sell, and aren't mixed gear
                st["timing"] = (list_timing(rows, snap_times, now)
                                if not replay and not st["mixed"] and (st["sold_per_day"] or 0) >= 2 else None)
        out_houses[kind] = {"id": house_id, "snapshot": snap, "items": stats, "gone": gone,
                            "weekend": weekend_index(stats),
                            "levels": level_demand(hourly, covered, item_levels, now), "cut": cut,
                            "by_item": by_item}

    # Second pass: every house's deals, now that the others can be compared
    vendor = vendor_prices(db)
    item_names = names(db)
    recipes = load_recipes(db)
    weekday = _day_info(now)[1]
    for kind, h in out_houses.items():
        stats, cut, by_item, levels = h["items"], h["cut"], h["by_item"], h["levels"]
        others = {k: (o["items"], o["cut"], o["by_item"], o.get("gone") or {}) for k, o in out_houses.items()
                  if k != kind}
        dips = {d[0]: d for d in find_deals(stats, by_item, limit=10 ** 6, cut=cut)}
        rows, meta = [], {}
        for item, s in stats.items():
            lvl = item_levels.get(item) or 0
            c = candidates(item, s, by_item.get(item, []), cut, kind, others, vendor.get(item), levels, lvl,
                           weekday, dips.get(item))
            for x in c:                                  # what earlier suggestions like it turned into
                x["raw"] = x["conf"]
                x["conf"], x["learn"] = apply_record(record, x["label"], kind, item, x["conf"])
                if x.get("warned") and x["conf"] > x["raw"]:
                    x["conf"] = x["raw"]                 # a good track record doesn't outweigh this item's warning
                    if x["learn"]:
                        x["learn"] += f" Kept at {x['raw']} for this one, because sales there have slowed."
            row = choose(item, c, s, levels, lvl)
            if row:
                rows.append(row)
                meta[item] = (c[0]["label"], c[0]["raw_shown"])
        rows = [r for r in rows if keep_deal(r, item_class.get(r[0]))]
        # consumables selling under 150 a day at the house you'd sell at: left out (for a flip, the other house)
        def sell_stats(r):
            at = r[8] if len(r) > 8 and r[8] in out_houses else kind
            return out_houses[at]["items"].get(r[0]) or (out_houses[at].get("gone") or {}).get(r[0])
        rows = [r for r in rows if not slow_consumable(item_class.get(r[0]), sell_stats(r))]
        for r in rows:
            label = volume_label(deal_per_day(r))
            if label:
                r[7].insert(0, f"{label}: about {per_day(deal_per_day(r))} sell a day "
                               f"{'there ' if len(r) > 8 else ''}at this price or more, so yours go quickly.")
        # profit x confidence, lifted for items that sell in bulk
        rows.sort(key=lambda d: (d[4] * d[5] * volume_boost(deal_per_day(d)), d[4]), reverse=True)
        out_deals[kind] = rows[:DEALS_PER_HOUSE]
        h["crafts"] = [] if FLIP_ONLY else find_crafts(stats, recipes, vendor, item_names, cut, levels, item_levels)
        raw_crafts = {}
        for row in h["crafts"]:
            raw_crafts[row[0]] = row[7]
            row[7], note = apply_record(record, "Craft", kind, row[0], row[7])
            if note:
                row[9].insert(2, note)
        # everything suggested is written down, so it can be checked later (see check_outcomes)
        h["log"] = [(meta[r[0]][0], r[0], r[1], r[2], r[3], meta[r[0]][1]) for r in rows[:LOG_PER_HOUSE]]
        h["log"] += [("Craft", r[0], r[3], r[4], r[5], raw_crafts[r[0]]) for r in h["crafts"]]
        h["record"] = record_summary(record, kind)
    consumable_board(out_houses, item_class)
    find_outliers(out_houses, item_class)
    for h in out_houses.values():
        h.pop("by_item", None)
    return out_houses, out_deals


# =========================================================================== outliers
# Unusual moments worth a look, per house:
#   empty  none listed now, though it usually sells EMPTY_MIN_PER_DAY or more a day there: whoever lists first
#          sets the price (with where to buy it, if the other house has it)
#   high   the lowest price is SPIKE_RATIO or more times its 7-day average sale price: sell yours now, don't buy
#   low    the lowest price is LOW_RATIO or less of its 7-day average sale price: a buy chance
# Prices compared are what units really sold for (sale prices), over at least OUTLIER_MIN_HOURS watched hours,
# for items selling OUTLIER_MIN_PER_DAY or more a day (consumables: CONSUMABLE_MIN_PER_DAY).
EMPTY_MIN_PER_DAY = 100
SPIKE_RATIO, LOW_RATIO = 1.5, 0.6
SPIKE_SELL_CAP = 2.0                # a high outlier's suggested price: just under the lowest, at most 2x the usual
OUTLIER_VOLUME_CAP = 100            # a day's sales counted for ranking (estimates of huge volumes are rough)
OUTLIER_MIN_PER_DAY = 10
OUTLIER_MIN_HOURS = 10
OUTLIER_ROWS = 60


def find_outliers(houses: dict, item_class: dict):
    """houses[kind]["outliers"] = [[kind of outlier, item, price now (or last seen), 7-day average sale price
    (or usual), ratio (per mille), sold a day there, units listed at that price, the other house, its lowest,
    last seen, suggested price to list at (empty, high)]], strongest first: by the gold at stake in a day
    (empty: usual price x sales; high: what listing at the suggested price makes over the usual; low: the gap)."""
    for kind, h in houses.items():
        rows = []
        others = {k: o for k, o in houses.items() if k != kind}
        def elsewhere(item):
            best = None
            for k, o in others.items():
                x = o["items"].get(item)
                if x and x.get("low") and (not best or x["low"] < best[1]):
                    best = (k, x["low"])
            return best or (None, None)
        for item, g in (h.get("gone") or {}).items():
            per_day = g.get("sold_per_day") or 0
            if per_day < EMPTY_MIN_PER_DAY or slow_consumable(item_class.get(item), g):
                continue
            usual = round(min(g["fair"], g.get("avg3") or g["fair"]))
            other, other_low = elsewhere(item)
            rows.append(["empty", item, g.get("last_low"), usual, None, round(per_day, 1), 0, other, other_low,
                         g.get("last_seen"), usual, min(per_day, OUTLIER_VOLUME_CAP) * usual])
        for item, s in h["items"].items():
            avg, low, per_day = s.get("sale7d"), s.get("low"), s.get("sold_per_day") or 0
            if not avg or not low or s["mixed"] or s.get("value_hours", 0) < OUTLIER_MIN_HOURS:
                continue
            if per_day < OUTLIER_MIN_PER_DAY or slow_consumable(item_class.get(item), s):
                continue
            ratio = low / avg
            volume = min(per_day, OUTLIER_VOLUME_CAP)
            if ratio >= SPIKE_RATIO:
                sell_at = min(low - 1, round(avg * SPIKE_SELL_CAP))
                kind_of, units, score = "high", s["units"], (sell_at - avg) * volume
            elif ratio <= LOW_RATIO:
                units = sum(q for p, q in h.get("by_item", {}).get(item, []) if p <= avg * LOW_RATIO)
                kind_of, sell_at, score = "low", None, (avg - low) * max(1, min(units, volume))
            else:
                continue
            other, other_low = elsewhere(item)
            rows.append([kind_of, item, low, avg, round(ratio * 1000), round(per_day, 1), units, other, other_low,
                         None, sell_at, score])
        rows.sort(key=lambda r: r[-1], reverse=True)
        h["outliers"] = [r[:-1] for r in rows[:OUTLIER_ROWS]]


# =========================================================================== learning from results
# Every suggestion is written down (predictions table). Once its time is up, or as soon as the price got
# there, the history shows what really happened: did the lowest price at the house where it would be sold
# reach the resale price, with sales going on? Each kind of reason (per auction house, and per item) builds
# a track record, and new suggestions' confidence is scaled to match it: reasons that work rise, ones that
# don't sink. Early results are blended with the app's own estimate, and recent results count more.
LOG_PER_HOUSE = 500
LEARN_BLEND = 8                     # results needed before the track record outweighs the app's own estimate
ITEM_BLEND = 3
LEARN_MIN, LEARN_MAX = 0.3, 2.5     # limits on how far the record moves a confidence
LEARN_HALF_LIFE = 14 * DAY          # a result 2 weeks old counts half
REPLAY_WEIGHT = 0.5                 # results from replaying the history count half: past listings aren't known
REPLAY_STEP = 6 * 3600
HIT_SHARE = 0.98                    # within 2% of the resale price counts as reaching it
HORIZON_DAYS = {"Time of day": 1, "Supply falling": 3, "Levelling demand": 4}


def horizon(label: str, ts: int) -> int:
    """Seconds a suggestion has to come true."""
    if label == "Weekend rise":                      # until Sunday night, server time
        _, wd, hour = _day_info(ts)
        return max(DAY, (7 - wd) * DAY - hour * 3600)
    return HORIZON_DAYS.get(label, MAX_DAYS_TO_SELL) * DAY


def log_predictions(db, houses: dict, source: str = "live"):
    """Write down this hour's suggestions; one open suggestion per item, reason and house at a time."""
    ids = {k: (h["id"], h["cut"]) for k, h in houses.items()}
    open_now = {(h, i, l) for h, i, l in db.execute(
        "SELECT house, item, label FROM predictions WHERE status='open' AND source=?", (source,))}
    new = []
    for kind, h in houses.items():
        ts = h["snapshot"]
        for label, item, buy, resale, units, conf in h.get("log") or []:
            if label == "Vendor" or (h["id"], item, label) in open_now or not buy or resale <= buy:
                continue                             # a merchant sale is certain: nothing to learn
            other = label[8:] if label.startswith("Sell at ") else kind
            sell_house, sell_cut = ids.get(other, ids[kind])
            new.append((source, ts, ts + horizon(label, ts), h["id"], kind, item, label, sell_house, sell_cut,
                        buy, resale, units, conf, "open"))
    with db:
        db.executemany("INSERT INTO predictions (source, ts, due, house, kind, item, label, sell_house, sell_cut, "
                       "buy, resale, units, conf, status) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", new)
    return len(new)


def check_outcomes(db, now: int | None = None, source: str | None = None) -> int:
    """Score the suggestions whose time is up, or that already came true. Returns how many were scored."""
    now = now or int(time.time())
    pending = db.execute("SELECT id, ts, due, house, sell_house, sell_cut, item, buy, resale, label, units "
                         "FROM predictions WHERE status='open' AND ts <= ? AND source = COALESCE(?, source)",
                         (now - 1800, source)).fetchall()
    snaps: dict[int, list] = {}
    done = []
    for pid, ts, due, house, sell_house, cut, item, buy, resale, label, units in pending:
        # Scored only when its time is up, hit or miss: scoring early hits first would make the record
        # look better than it is until the misses come in.
        if now < due:
            continue
        rows = db.execute("SELECT low, sold FROM prices WHERE house=? AND item=? AND ts>? AND ts<=?",
                          (sell_house, item, ts, due)).fetchall()
        sold = sum(s or 0 for _, s in rows)
        # After a dip or under a floor, the cheap listings it said to buy may still be there (nobody bought
        # them): those hours say nothing about the price after buying them, so they are left out.
        skip_cheap = label in ("Dip", "Floor flip", "Buy the floor") and sell_house == house
        seen = [(low, s or 0) for low, s in rows if low and not (skip_cheap and low <= buy * 1.02)]
        # Came true = the lowest price stayed at the resale price or above for at least two snapshots, and in
        # those hours at least half as many sold as it said to buy: listed there, yours would have sold.
        at_price = [s for low, s in seen if low >= resale * HIT_SHARE]
        hit = len(at_price) >= 2 and sum(at_price) >= max(1, (units or 1) * 0.5)
        if not seen or (not hit and _too_few_watched(db, snaps, sell_house, ts, due)):
            done.append(("nodata", None, None, None, now, pid))   # the PC was off too much to tell
            continue
        typical = round(statistics.median(low for low, _ in seen))   # what it mostly sold for instead
        keep = 1 - cut
        expected = resale * keep - buy
        if hit:
            fraction = 1.0
        else:
            fraction = (min(typical, resale) * keep - buy) / expected if expected > 0 else 0.0
            fraction = min(fraction, 0.5 if sold else 0.0)    # not enough sold at the price: some left over
        done.append(("done", typical, max(-1.0, min(1.0, fraction)), int(hit), now, pid))
    with db:
        db.executemany("UPDATE predictions SET status=?, reached=?, fraction=?, hit=?, checked=? WHERE id=?", done)
    return len(done)


def _too_few_watched(db, snaps: dict, house: int, ts: int, due: int) -> bool:
    if house not in snaps:
        snaps[house] = [t for (t,) in db.execute("SELECT ts FROM snapshots WHERE house=?", (house,))]
    return sum(ts < t <= due for t in snaps[house]) < max(4, (due - ts) / 3600 * 0.25)


def track_record(db, now: int) -> dict:
    """{"label": {label: tally}, "bucket": {(label, house kind): tally}, "item": {(house kind, item): tally},
    "mine": {(label, house kind): [trades finished, made money, profit]}}
    tally = [weight, weighted score, weighted own estimate, results, hits, sum of fractions]."""
    out = {"label": {}, "bucket": {}, "item": {}, "mine": {}}

    def add(label, kind, item, conf, fraction, hit, w):
        score = max(0.0, min(1.0, fraction))
        for key, part in ((label, "label"), ((label, kind), "bucket"), ((kind, item), "item")):
            t = out[part].setdefault(key, [0.0, 0.0, 0.0, 0, 0, 0.0])
            t[0] += w; t[1] += w * score; t[2] += w * (conf or 50) / 100; t[3] += 1; t[4] += hit; t[5] += fraction
    for label, kind, item, conf, fraction, hit, ts, source in db.execute(
            "SELECT label, kind, item, conf, fraction, hit, ts, source FROM predictions WHERE status='done'"):
        w = 0.5 ** (max(0, now - ts) / LEARN_HALF_LIFE) * (REPLAY_WEIGHT if source == "replay" else 1.0)
        add(label, kind, item, conf, fraction, hit, w)
    # Your own trades: real money, so each counts several times as much as an automatic check
    for label, kind, item, conf, ts, qty, cost, sold, got, lost, expected, closed in db.execute(
            "SELECT label, kind, item, conf, ts, qty, cost, sold, got, lost, expected, closed FROM trades "
            "WHERE label IS NOT NULL AND expected > 0"):
        if not closed and now - ts < TRADE_HOLD_DAYS * DAY:
            continue                                      # still selling
        profit = trade_profit(qty, cost, sold, got, lost)
        fraction = profit / expected
        w = 0.5 ** (max(0, now - ts) / LEARN_HALF_LIFE) * TRADE_WEIGHT
        add(label, kind, item, conf, fraction, int(fraction >= 0.9), w)
        m = out["mine"].setdefault((label, kind), [0, 0, 0])
        m[0] += 1; m[1] += profit > 0; m[2] += profit
    return out


TRADE_WEIGHT = 3                    # one of your own trades counts as much as 3 automatic checks
TRADE_HOLD_DAYS = 14                # a trade with units left after this is scored on what did sell


def trade_profit(qty, cost, sold, got, lost) -> int:
    """Money made on the units sold so far (unsold units count at what they cost)."""
    return round(got - cost * sold / max(1, qty) - lost)


def lua_table(text: str, start: int = 0):
    """Read one Lua value (as saved in SavedVariables) from text[start:]. Returns (value, end)."""
    import re
    token = re.compile(r'\s*(?:--[^\n]*\s*)*(?:("(?:[^"\\]|\\.)*")|(-?(?:0x[0-9a-fA-F]+|\d+\.?\d*(?:[eE][-+]?\d+)?))'
                       r'|(true|false|nil)|([{}\[\]=,;]))', re.S)
    unesc = {"n": "\n", "t": "\t", "\\": "\\", '"': '"', "'": "'", "r": "\r", "\n": "\n"}

    def string(s):
        out, i = [], 1
        while i < len(s) - 1:
            c = s[i]
            if c == "\\":
                n = s[i + 1]
                if n.isdigit():
                    j = i + 1
                    while j < min(i + 4, len(s) - 1) and s[j].isdigit():
                        j += 1
                    out.append(chr(int(s[i + 1:j]))); i = j; continue
                out.append(unesc.get(n, n)); i += 2; continue
            out.append(c); i += 1
        return "".join(out)

    def nxt(pos):
        m = token.match(text, pos)
        if not m:
            raise ValueError(f"can't read the saved data near {text[pos:pos + 40]!r}")
        return m, m.end()

    def value(pos):
        m, pos = nxt(pos)
        if m.group(1):
            return string(m.group(1)), pos
        if m.group(2):
            v = m.group(2)
            return (int(v, 16) if v.lower().startswith(("0x", "-0x")) else float(v) if any(c in v for c in ".eE")
                    else int(v)), pos
        if m.group(3):
            return {"true": True, "false": False, "nil": None}[m.group(3)], pos
        if m.group(4) != "{":
            raise ValueError("expected a value")
        tbl, n = {}, 1
        while True:
            m, after = nxt(pos)
            if m.group(4) == "}":
                return tbl, after
            if m.group(4) in (",", ";"):
                pos = after; continue
            if m.group(4) == "[":
                key, pos = value(after)
                _, pos = nxt(pos)                        # ]
                _, pos = nxt(pos)                        # =
                tbl[key], pos = value(pos)
            else:
                tbl[n], pos = value(pos); n += 1
    return value(start)


def saved_variables(cfg) -> list[Path]:
    """The addon's SavedVariables files (one per WoW account), next to the addon folder."""
    raw = cfg.get("paths", "saved_variables", fallback="").strip()
    if raw:
        return [Path(raw)]
    addon = Path(cfg.get("paths", "addon_folder", fallback=""))
    root = addon.parent.parent.parent                    # ..._forever_\Interface\AddOns\PatternBroker
    return sorted(root.glob("WTF/Account/*/SavedVariables/PatternBroker.lua"))


def read_trades(db, cfg) -> int:
    """Copy your trades from the addon's saved data (written when you /reload or log out)."""
    rows = []
    for path in saved_variables(cfg):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        at = text.find('["trades"] = {')
        if at < 0:
            continue
        try:
            trades, _ = lua_table(text, text.index("{", at))
        except (ValueError, IndexError) as err:
            print(f"(couldn't read your trades from {path.name}: {err})")
            continue
        for t in trades.values():
            if not isinstance(t, dict) or not t.get("item") or not t.get("qty"):
                continue
            rows.append((t.get("who") or path.parent.parent.name, int(t.get("id") or 0), int(t["item"]), t.get("at"),
                         t.get("why"), int(t.get("t") or 0), int(t["qty"]), int(t.get("cost") or 0),
                         int(t.get("sold") or 0), int(t.get("got") or 0), int(t.get("lost") or 0),
                         t.get("expected"), t.get("conf"), t.get("closed")))
    if rows:
        with db:
            db.execute("DELETE FROM trades")                 # the addon's copy is the truth (forgotten ones go)
            db.executemany("INSERT OR REPLACE INTO trades VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", rows)
    return len(rows)


def _blend(t, prior: float, k: float) -> float:
    return (t[1] + k * prior) / (t[0] + k)


# =========================================================================== consumable flips
CONSUMABLE_CLASSES = (0, 6)         # Blizzard item classes: consumables (potions, food, scrolls...), ammunition
CONSUMABLE_MIN_PER_DAY = 150        # consumables selling fewer a day at the house you'd sell at aren't worth trading


def slow_consumable(item_cls, sell_stats: dict | None) -> bool:
    """A consumable (or ammunition) selling under CONSUMABLE_MIN_PER_DAY a day, all prices, at the house you'd
    sell at: left out of every trade list."""
    return item_cls in CONSUMABLE_CLASSES and (not sell_stats or (sell_stats.get("sold_per_day") or 0) < CONSUMABLE_MIN_PER_DAY)
BOARD_MARGIN = 0.95                 # buy only what leaves at least 5% after the cut
BOARD_MIN_PROFIT = 100              # copper a day: 1s, so the list isn't cluttered with nothing
BOARD_ROWS = 100                    # per house you buy at


def consumable_board(houses: dict, item_class: dict):
    """Every consumable and ammunition flip between the houses, ranked by what it makes in a day: the price gap
    after the cut, times the units a day that sell at the other house at that price (no more than a day of them,
    half of what's listed there, and room behind what's already listed there; half a day when it's sold out).
    houses[kind]["consumables"] = [[item, sell at, buy from, buy to, sell for, net each, margin per mille,
    sold a day there at the price, units, profit, listed there at or under the price, sold out there, conf]]."""
    for kind, h in houses.items():
        rows = []
        for other, oh in houses.items():
            if other == kind:
                continue
            ocut = oh["cut"]
            for item, s in h["items"].items():
                if item_class.get(item) not in CONSUMABLE_CLASSES or s["mixed"] or not s["low"]:
                    continue
                o, empty = oh["items"].get(item), False
                if not o:
                    o, empty = (oh.get("gone") or {}).get(item), True
                if not o or o["mixed"] or (o["sold_per_day"] or 0) < 1 or o["sales_hours"] < MIN_SALES_HOURS:
                    continue
                if slow_consumable(item_class.get(item), o):
                    continue
                resale = min(o["fair"], o.get("avg3") or o["fair"]) if empty else min(o["fair"], o["low"])
                net = resale * (1 - ocut)
                if net * BOARD_MARGIN <= s["low"]:
                    continue
                vol = trip_volume(o, resale, [] if empty else oh["by_item"].get(item, []))
                if vol["per_day"] < 1:
                    continue
                room = (int(vol["per_day"] / 2) if empty else
                        int(min(vol["per_day"], o["units"] / 2, vol["per_day"] * MAX_DAYS_TO_SELL - vol["ahead"])))
                lots = take(h["by_item"].get(item, []), net * BOARD_MARGIN, room) if room >= 1 else []
                profit = lots_profit(lots, resale, ocut) if lots else 0
                if profit < BOARD_MIN_PROFIT:
                    continue
                units = sum(q for _, q in lots)
                cost = sum(p * q for p, q in lots)
                conf = round(confidence(o) * (0.85 if empty else 1) * (1 if vol["steady"] else 0.8))
                rows.append([item, other, lots[0][0], lots[-1][0], round(resale), round(net - cost / units),
                             round((net * units / cost - 1) * 1000), round(vol["per_day"], 1), units, profit,
                             vol["ahead"], 1 if empty else 0, conf])
        rows.sort(key=lambda r: r[9], reverse=True)
        h["consumables"] = rows[:BOARD_ROWS]


def learned_factor(record: dict | None, label: str, kind: str, item: int):
    """(how often this reason came true, what the app expected on average, item factor, results, hits,
    average share of the expected profit, item results, item hits)."""
    if not record or label not in record["label"]:
        return None
    lt = record["label"][label]
    own = lt[2] / lt[0]                                   # what the app expected
    seen = _blend(lt, own, LEARN_BLEND)                   # what happened, blended with that
    t = record["bucket"].get((label, kind)) or lt
    own_b = t[2] / t[0]
    seen_b = _blend(t, seen, LEARN_BLEND)
    it = record["item"].get((kind, item))
    item_f = max(0.6, min(1.25, _blend(it, seen_b, ITEM_BLEND) / seen_b)) if it and seen_b > 0 else 1.0
    return seen_b, own_b, item_f, t[3], t[4], t[5] / t[3], it[3] if it else 0, it[4] if it else 0


def apply_record(record, label: str, kind: str, item: int, conf: int) -> tuple[int, str | None]:
    """Confidence becomes the share of similar suggestions that came true, a little higher or lower when the
    app rated this one above or below its usual for that reason."""
    got = learned_factor(record, label, kind, item)
    if not got:
        return conf, None
    seen, own, item_f, n, hits, avg, n_item, hits_item = got
    relative = math.sqrt(conf / 100 / own) if own > 0 else 1.0
    new = conf * max(LEARN_MIN, min(LEARN_MAX, seen * relative * item_f * 100 / conf))
    new = max(1, min(99, round(new)))
    if n < 3:
        return new, None
    move = "raised" if new > conf else "lowered" if new < conf else "kept"
    note = (f"Track record: {label} suggestions at {kind} reached their price {hits} of {n} times "
            f"(on average {avg:.0%} of the expected profit), so confidence is {move}"
            + (f" from {conf} to {new}." if new != conf else f" at {conf}."))
    if n_item:
        note += f" This item: {hits_item} of {n_item} earlier suggestions came true."
    mine = record.get("mine", {}).get((label, kind))
    if mine:
        note += (f" Your own {label} trades from {kind}: {mine[1]} of {mine[0]} made money "
                 f"({'+' if mine[2] >= 0 else '-'}{gold(abs(mine[2]))}).")
    return new, note


def record_summary(record: dict | None, kind: str) -> list:
    """[[label, results, hits, average share of the expected profit, confidence factor]] for one house."""
    out = []
    for (label, k), t in sorted((record or {}).get("bucket", {}).items()):
        if k == kind:
            got = learned_factor(record, label, kind, -1)       # factor at the app's usual confidence
            f = max(LEARN_MIN, min(LEARN_MAX, got[0] / got[1])) if got and got[1] > 0 else 1.0
            mine = record.get("mine", {}).get((label, k), [0, 0, 0])
            out.append([label, t[3], t[4], round(t[5] / t[3], 3), round(f, 2), mine[0], mine[1], mine[2]])
    return out


def learn(db, houses_cfg: list[tuple[str, int]], now: int | None = None) -> tuple[dict, dict]:
    """Score earlier suggestions, build this hour's (using the track record), and write them down."""
    check_outcomes(db, now)
    houses, deals = build(db, houses_cfg, now)
    log_predictions(db, houses)
    return houses, deals


def replay(db, houses_cfg: list[tuple[str, int]], step: int = REPLAY_STEP) -> int:
    """A first track record from the history already saved: rebuild the suggestions as they would have been
    every 6 hours in the past and score them against what happened next. Past listings aren't kept, so
    these use only the lowest price and the units listed (no floors) and count half."""
    with db:
        db.execute("DELETE FROM predictions WHERE source='replay'")
    first_live = db.execute("SELECT MIN(ts) FROM predictions WHERE source='live'").fetchone()[0]
    house_id = houses_cfg[0][1]
    times = [t for (t,) in db.execute("SELECT ts FROM snapshots WHERE house=? ORDER BY ts", (house_id,))]
    if not times:
        return 0
    end = min(first_live or times[-1], times[-1])
    start = times[0] + MIN_DAYS * DAY
    picked, last = [], None
    for t in times:
        if start <= t < end and (last is None or t - last >= step):
            picked.append(t)
            last = t
    for n, t in enumerate(picked, 1):
        check_outcomes(db, t, source="replay")
        houses, _ = build(db, houses_cfg, now=t, replay=True)
        made = log_predictions(db, houses, source="replay")
        print(f"  {datetime.fromtimestamp(t, timezone.utc):%a %d %b %H:%M} UTC: {made} suggestions ({n}/{len(picked)})")
    check_outcomes(db, times[-1], source="replay")
    with db:
        db.execute("INSERT OR REPLACE INTO meta VALUES ('replayed', ?)", (str(time.time()),))
    return len(picked)


def names(db) -> dict[int, str]:
    return {i: n for i, n in db.execute("SELECT item, name FROM item_names WHERE name != ''")}


QUALITIES = ("POOR", "COMMON", "UNCOMMON", "RARE", "EPIC", "LEGENDARY", "ARTIFACT", "HEIRLOOM")
ITEM_INFO_MAX_AGE = 14 * DAY


def fill_item_info(api, db, force: bool = False):
    """Type, subtype, slot, rarity and levels of every item (about 18,000, in 1,000s), once every two
    weeks: for browsing the phone app like the auction house. Also fills in names and merchant prices
    of items not looked up yet, which saves thousands of single lookups."""
    row = db.execute("SELECT value FROM meta WHERE key='iteminfo'").fetchone()
    if row and not force and time.time() - float(row[0]) < ITEM_INFO_MAX_AGE:
        return
    print("Downloading item details (a minute, once every two weeks)...")

    def text(v):
        if isinstance(v, dict):
            return v.get(api.locale) or v.get("en_US") or next(iter(v.values()), "")
        return v or ""
    info, labels, names_rows, start = [], {}, [], 1
    for _ in range(100):                                # 18 pages today; the limit only stops a runaway
        page = api.search_items(start)
        for d in page:
            cls, sub = d.get("item_class") or {}, d.get("item_subclass") or {}
            slot, quality = d.get("inventory_type") or {}, (d.get("quality") or {}).get("type")
            c, sc = int(cls.get("id", -1)), int(sub.get("id", -1))
            info.append((int(d["id"]), c, sc, slot.get("type") or "", QUALITIES.index(quality) if quality in QUALITIES else 1,
                         int(d.get("level") or 0), int(d.get("required_level") or 0)))
            labels[("class", str(c))] = text(cls.get("name"))
            labels[("sub", f"{c}.{sc}")] = text(sub.get("name"))
            if slot.get("type"):
                labels[("slot", slot["type"])] = text(slot.get("name"))
            qty = max(1, int(d.get("purchase_quantity") or 1))
            level = int(d.get("required_level") or 0) or min(60, int(d.get("level") or 0))
            names_rows.append((int(d["id"]), text(d.get("name")), int(time.time()), int(d.get("sell_price") or 0),
                               int(d.get("purchase_price") or 0) // qty, level))
        if len(page) < 1000:
            break
        start = int(page[-1]["id"]) + 1
    if not info:
        print("No item details came back; will try again next time.")
        return
    with db:
        db.executemany("INSERT OR REPLACE INTO item_info VALUES (?, ?, ?, ?, ?, ?, ?)", info)
        db.executemany("INSERT OR REPLACE INTO item_labels VALUES (?, ?, ?)", [(k, key, n) for (k, key), n in labels.items() if n])
        db.executemany("INSERT OR IGNORE INTO item_names (item, name, checked, vendor, buy, lvl) VALUES (?, ?, ?, ?, ?, ?)",
                       [r for r in names_rows if r[1]])
        db.execute("INSERT OR REPLACE INTO meta VALUES ('iteminfo', ?)", (str(time.time()),))
    print(f"Item details: {len(info):,} items.")


def item_details(db, items) -> tuple[dict, dict]:
    """({item: [type, subtype, slot, rarity 0-7, item level, required level]} for `items`,
    {"class": {id: name}, "sub": {"type.subtype": name}, "slot": {slot: name}})."""
    wanted = {int(i) for i in items}
    info = {i: [c, s, slot, q, il, rq] for i, c, s, slot, q, il, rq in db.execute("SELECT * FROM item_info") if i in wanted}
    labels = {"class": {}, "sub": {}, "slot": {}}
    for kind, key, name in db.execute("SELECT kind, key, name FROM item_labels"):
        labels.setdefault(kind, {})[key] = name
    return info, labels


def vendor_prices(db) -> dict[int, tuple[int, int]]:
    """{item: (what a merchant pays, what a merchant charges)} for items looked up so far."""
    return {i: (v or 0, b or 0) for i, v, b in db.execute("SELECT item, vendor, buy FROM item_names WHERE vendor IS NOT NULL")}


def fill_names(api, db, wanted: list[int], limit: int):
    """Look up names and merchant prices, a limited number per run, most useful items first.
    Items looked up before 0.7 have a name but no merchant price, so they are looked up again."""
    done = {i for (i,) in db.execute("SELECT item FROM item_names WHERE vendor IS NOT NULL")}
    todo = [i for i in dict.fromkeys(wanted) if i not in done][:limit]
    if not todo:
        return
    now = int(time.time())

    def one(item):
        try:
            return item, api.item_info(item)
        except Exception as err:                      # keep going; this is nice to have
            return item, err
    failed = 0
    with ThreadPoolExecutor(8) as pool:
        for n, (item, info) in enumerate(pool.map(one, todo), 1):
            if isinstance(info, Exception):
                failed += 1
                continue
            db.execute("INSERT OR REPLACE INTO item_names (item, name, checked, vendor, buy, lvl) "
                       "VALUES (?, ?, ?, ?, ?, ?)", (item, info[0], now, info[1], info[2], info[3]))
            if n % 200 == 0:
                db.commit()                             # don't keep the database locked for long
    db.commit()
    print(f"Looked up {len(todo) - failed} items" + (f" ({failed} failed, will retry)." if failed else "."))


RECIPES_MAX_AGE = 14 * DAY


def fill_recipes(api, db, force: bool = False):
    """Download every profession recipe (about 3,000) once, then again every two weeks."""
    row = db.execute("SELECT value FROM meta WHERE key='recipes'").fetchone()
    if row and not force and time.time() - float(row[0]) < RECIPES_MAX_AGE:
        return
    print("Downloading profession recipes (a few minutes, once every two weeks)...")
    got = api.recipes()
    if not got:
        print("No recipes came back; will try again next time.")
        return
    with db:
        db.execute("DELETE FROM recipes")
        db.execute("DELETE FROM reagents")
        db.executemany("INSERT OR REPLACE INTO recipes VALUES (?, ?, ?, ?, ?)",
                       [(r["id"], r["name"], r["profession"], r["item"], r["qty"]) for r in got])
        db.executemany("INSERT OR REPLACE INTO reagents VALUES (?, ?, ?)",
                       [(r["id"], item, qty) for r in got for item, qty in r["reagents"]])
        db.execute("INSERT OR REPLACE INTO meta VALUES ('recipes', ?)", (str(time.time()),))
    print(f"Saved {len(got)} recipes.")


def load_recipes(db) -> list[dict]:
    reagents: dict[int, list] = {}
    for recipe, item, qty in db.execute("SELECT recipe, item, qty FROM reagents"):
        reagents.setdefault(recipe, []).append((item, qty))
    return [{"id": r, "name": n, "profession": p, "item": i, "qty": q or 1, "reagents": reagents.get(r, [])}
            for r, n, p, i, q in db.execute("SELECT recipe, name, profession, item, qty FROM recipes")]


# =========================================================================== the addon's data file
def lua_str(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ") + '"'


def lua_val(v) -> str:
    if v is None:
        return "nil"
    if isinstance(v, str):
        return lua_str(v)
    if isinstance(v, float):
        return f"{v:g}"
    if isinstance(v, (list, tuple)):
        return "{" + ", ".join(lua_val(x) for x in v) + "}"
    return str(v)


def write_lua(path: Path, houses: dict[str, dict], deals: dict[str, list], item_names: dict[int, str]):
    out = ["-- Written by Pattern Broker. Do not edit: it is replaced every hour.",
           f"-- Generated {datetime.now(timezone.utc):%Y-%m-%d %H:%M} UTC",
           "PatternBroker_Official = {",
           f"  generated = {int(time.time())},",
           "  houses = {"]
    for kind, h in houses.items():
        out.append(f"    [{lua_str(kind)}] = {{ id = {h['id']}, snapshot = {h['snapshot']}, items = {{")
        for item, s in h["items"].items():
            row = [s["low"], s["market"], s["units"], s["avg14"], s["avg3"], s["sold_per_day"],
                   s["sell_day"], s["buy_day"], s["hours"], s["days"], 1 if s["mixed"] else None,
                   s.get("sold_hour"), s.get("sold_hour_value"),
                   s.get("sale24"), s.get("sale7d"), s.get("last_sale"), s.get("last_sale_ts"), s.get("timing")]
            out.append(f"      [{item}] = {{{', '.join(lua_val(v) for v in row)}}},")
        # sold out now (none listed): when it was last seen, its lowest then, its usual price, when to list
        out.append("    }, soldOut = {")
        for item, g in (h.get("gone") or {}).items():
            out.append(f"      [{item}] = {{{lua_val(g['last_seen'])}, {lua_val(g['last_low'])}, "
                       f"{lua_val(g['fair'])}, {lua_val(g.get('timing'))}}},")
        out.append("    } },")
    out.append("  },")
    out.append("  deals = {")
    # deals[kind] = { {item, name, lowest, sell for, units, profit, confidence, why, {reasons},
    #   flips only: house to sell at, units a day sold there at the price or more, their value a day} }
    for kind, rows in deals.items():
        out.append(f"    [{lua_str(kind)}] = {{")
        for item, low, usual, units, profit, conf, *more in rows:
            why, reasons, *flip = more + [None, []][len(more):]
            extra = "".join(f", {lua_val(v)}" for v in flip)
            out.append(f"      {{{item}, {lua_val(item_names.get(item))}, {low}, {usual}, {units}, {profit}, {conf}, "
                       f"{lua_val(why)}, {lua_val(reasons)}{extra}}},")
        out.append("    },")
    out.append("  },")
    # crafts[kind] = { {item, name, recipe, profession skill id, cost per item, sell for, units, profit,
    #   confidence, why, {reasons}} }: the addon keeps the ones for your professions
    out.append("  crafts = {")
    for kind, h in houses.items():
        out.append(f"    [{lua_str(kind)}] = {{")
        for item, recipe, prof, cost, resale, units, profit, conf, why, reasons in h.get("crafts") or []:
            out.append("      " + lua_val([item, item_names.get(item), recipe, prof, cost, resale, units, profit, conf,
                                           why, reasons]) + ",")
        out.append("    },")
    out.append("  },")
    # levels[kind] = { activity change (per mille), { {band, share now, share before, change} (per mille) } }
    out.append("  levels = {")
    for kind, h in houses.items():
        lv = h.get("levels")
        if lv:
            pmv = lambda v: round(v * 1000)
            bands = [[b, pmv(g["recent"]), pmv(g["before"]), pmv(g["growth"])] for b, g in lv["bands"].items()]
            out.append(f"    [{lua_str(kind)}] = {lua_val([pmv(lv['activity']), bands])},")
    out.append("  },")
    # weekend[kind] = { index = {change, supply, sales (per mille), items, weekends, up, down, 1 if one-sided},
    #   items = { [item] = {change, supply, sales (per mille), weekends, 1 if consistent, weekday price,
    #                       weekend price, 1 if one-sided} } }
    pm = lambda v: None if v is None else round(v * 1000)
    out.append("  weekend = {")
    for kind, h in houses.items():
        ix = h.get("weekend")
        if not ix:
            continue
        out.append(f"    [{lua_str(kind)}] = {{ index = {{{', '.join(lua_val(v) for v in (pm(ix['change']), pm(ix['supply']), pm(ix['sales']), ix['items'], ix['weekends'], ix['up'], ix['down'], 1 if ix['one_sided'] else None))}}}, items = {{")
        for item, st in h["items"].items():
            w = st.get("weekend")
            if weekend_listed(st):
                row = [pm(w["change"]), pm(w["supply"]), pm(w["sales"]), w["weekends"], 1 if w["consistent"] else None,
                       w["weekday_price"], w["weekend_price"], 1 if w["one_sided"] else None]
                out.append(f"      [{item}] = {{{', '.join(lua_val(v) for v in row)}}},")
        out.append("    } },")
    out.append("  },")
    # consumables[kind] = { {item, sell at, buy from, buy to, sell for, net each, margin per mille, sold a day
    #   there at the price, units, profit, listed there at or under the price, 1 if sold out there, confidence} }
    out.append("  consumables = {")
    for kind, h in houses.items():
        out.append(f"    [{lua_str(kind)}] = {{")
        for row in h.get("consumables") or []:
            out.append(f"      {{{', '.join(lua_val(v) for v in row)}}},")
        out.append("    },")
    out.append("  },")
    # outliers[kind] = { {"empty"/"high"/"low", item, price now (or last seen), 7-day average sale price (or usual),
    #   ratio per mille, sold a day there, units at that price, the other house, its lowest, last seen, list at} }
    out.append("  outliers = {")
    for kind, h in houses.items():
        out.append(f"    [{lua_str(kind)}] = {{")
        for row in h.get("outliers") or []:
            out.append(f"      {{{', '.join(lua_val(v) for v in row)}}},")
        out.append("    },")
    out.append("  },")
    # floors[kind][item] = {floor price, units at it, units cheaper, units between it and the next price,
    #   next price, days of sales to clear it, units of it ending within 2 hours, flip profit, flip units}
    out.append("  floors = {")
    for kind, h in houses.items():
        out.append(f"    [{lua_str(kind)}] = {{")
        for item, st in h["items"].items():
            f = st.get("floor")
            if f:
                row = [f["price"], f["units"], f["in_front"], f["thin"], f["next"],
                       None if f["clear_days"] is None else round(f["clear_days"], 1), f["ending"] or None,
                       f["flip"], f["flip_units"]]
                out.append(f"      [{item}] = {{{', '.join(lua_val(v) for v in row)}}},")
        out.append("    },")
    out.append("  },")
    # record[kind] = { {reason, suggestions checked, came true, average share of expected profit (per mille),
    #   confidence factor now (per mille), your finished trades, of them made money, their profit} }
    out.append("  record = {")
    for kind, h in houses.items():
        rows = [[label, n, hits, round(avg * 1000), round(f * 1000), mine, won, money]
                for label, n, hits, avg, f, mine, won, money in h.get("record") or []]
        out.append(f"    [{lua_str(kind)}] = {lua_val(rows)},")
    out.append("  },")
    out.append("}")
    tmp = path.with_suffix(".tmp")
    tmp.write_text("\n".join(out) + "\n", encoding="utf-8")
    os.replace(tmp, path)                        # never leave a half-written file for the game


# =========================================================================== PC commands
def load_config() -> configparser.ConfigParser:
    if not CONFIG_PATH.exists():
        sys.exit(f"Missing {CONFIG_PATH.name}. Copy config.example.ini to config.ini and fill it in.")
    cfg = configparser.ConfigParser()
    cfg.read(CONFIG_PATH, encoding="utf-8")
    return cfg


def house_list(cfg) -> list[tuple[str, int]]:
    """[('Horde', 114), ('Blackwater', 117)] from the [houses] section; blank entries are skipped."""
    out = []
    for kind in ("Horde", "Alliance", "Blackwater"):
        raw = cfg.get("houses", kind.lower(), fallback="").strip()
        if raw:
            out.append((kind, int(raw)))
    return out


def client(cfg) -> Blizzard:
    bn = cfg["battlenet"]
    if not bn.get("client_id") or "PUT_" in bn.get("client_id", ""):
        sys.exit("Fill in client_id and client_secret in config.ini (from https://develop.battle.net).")
    return Blizzard(bn["client_id"], bn["client_secret"], bn.get("region", "eu"))


def export(cfg, db, api: Blizzard | None = None):
    addon = Path(cfg.get("paths", "addon_folder"))
    if not addon.is_dir():
        sys.exit(f"Addon folder not found: {addon}\nCheck [paths] addon_folder in config.ini.")
    if api:
        try:
            fill_recipes(api, db)
            # new items on the auction house: names, merchant prices and levels feed the deal finder
            fill_names(api, db, [i for (i,) in db.execute("SELECT DISTINCT item FROM prev_auctions")], limit=1500)
        except (OSError, http.client.HTTPException, ValueError) as err:
            print(f"(item lookups skipped this time: {err})")
    read_trades(db, cfg)                             # your own trades, from the addon's saved data
    houses, deals = learn(db, house_list(cfg))
    if api:
        fill_names(api, db, [d[0] for rows in deals.values() for d in rows]
                   + [c[0] for h in houses.values() for c in h.get("crafts") or []], limit=300)
    target = addon / "PatternBroker_Data.lua"
    write_lua(target, houses, deals, names(db))
    total = sum(len(h["items"]) for h in houses.values())
    print(f"Wrote {target} ({total} item prices, {sum(len(d) for d in deals.values())} deals).")


def list_houses(api: Blizzard) -> list[dict]:
    out = []
    for h in api.houses():
        listings, snap = api.house_listings(h.get("id"))
        out.append({"id": h.get("id"), "name": h.get("name", "?"), "listings": len(listings), "snapshot": snap})
    return out


def cmd_houses(cfg):
    for h in list_houses(client(cfg)):
        when = datetime.fromtimestamp(h["snapshot"], timezone.utc).strftime("%H:%M UTC")
        print(f"id {h['id']:>4}  {h['name']:<32} {h['listings']:>7} listings  (snapshot {when})")
    print("\nPut the id of your Horde house (and the Blackwater one, if you use it) in config.ini under [houses].")
    print("Compare a few prices with what you see in game to be sure you picked the right one.")


def fetch_all(api: Blizzard, db, houses: list[tuple[str, int]]) -> bool:
    new_data = False
    for kind, house_id in houses:
        listings, snap = api.house_listings(house_id)
        if not listings:
            print(f"{kind} ({house_id}): no listings returned.")
        elif store_snapshot(db, house_id, snap, listings):
            new_data = True
            print(f"{kind} ({house_id}): saved snapshot {datetime.fromtimestamp(snap, timezone.utc):%Y-%m-%d %H:%M} "
                  f"UTC, {len(listings)} listings.")
        else:
            print(f"{kind} ({house_id}): no new snapshot yet.")
    return new_data


def cmd_fetch(cfg, db, api=None) -> bool:
    api = api or client(cfg)
    houses = house_list(cfg)
    if not houses:
        sys.exit("No houses set in config.ini [houses]. Run the 'houses' command first.")
    new_data = fetch_all(api, db, houses)
    prune(db, hourly_days=cfg.getint("options", "hourly_days", fallback=14),
          keep_days=cfg.getint("options", "keep_days", fallback=60))
    if new_data:
        export(cfg, db, api)
    return new_data


def pct(v) -> str:
    return "  n/a" if v is None else f"{v * 100:+.0f}%"


def cmd_weekend(cfg, db):
    """Print the weekend study for each auction house."""
    houses, _ = build(db, house_list(cfg))
    try:
        api = client(cfg)
        wanted = []
        for h in houses.values():
            ranked = [(i, s) for i, s in h["items"].items() if weekend_listed(s)]
            ranked.sort(key=lambda x: x[1]["weekend"]["change"])
            wanted += [i for i, _ in ranked[:15] + ranked[-15:]]
        fill_names(api, db, wanted, limit=60)
    except (OSError, http.client.HTTPException, ValueError, SystemExit) as err:
        print(f"(item names not looked up: {err})")
    item_names = names(db)
    for kind, h in houses.items():
        ix = h.get("weekend")
        print(f"\n=== {kind} auction house ===")
        if not ix:
            print("No weekend compared yet: it needs a weekend and the weekdays around it, at the same hours of the day.")
            continue
        early = ("  (weekdays on one side only: an early look)" if ix["one_sided"] else
                 "  (only 1 weekend so far: an early look, not a pattern)" if ix["weekends"] < 2 else "")
        print(f"Typical item at the weekend: price {pct(ix['change'])}, units listed {pct(ix['supply'])}, "
              f"sales {pct(ix['sales'])}  ({ix['items']} items, up to {ix['weekends']} weekend(s)){early}")
        print(f"Items that rose at least 5% every weekend: {ix['up']}; fell at least 5% every weekend: {ix['down']}")
        ranked = [(i, s) for i, s in h["items"].items() if weekend_listed(s)]
        ranked.sort(key=lambda x: x[1]["weekend"]["change"])
        if not ranked:
            print("\nItems are listed once a weekend has weekdays both before and after it (from the Monday after"
                  "\na weekend the companion ran on). Until then a price that is simply moving would look the same.")
        for title, part in (("Dearer at the weekend (sell then)", ranked[::-1][:15]),
                            ("Cheaper at the weekend (buy then)", ranked[:15])):
            if not ranked:
                break
            print(f"\n{title}:")
            for item, s in part:
                w = s["weekend"]
                tag = "every weekend" if w["consistent"] else f"{w['weekends']} weekend(s)"
                print(f"  {item_names.get(item, f'item {item}')[:34]:34} {pct(w['change']):>6}  "
                      f"weekdays {w['weekday_price']:>8}c  weekend {w['weekend_price']:>8}c  listed {pct(w['supply']):>6}  "
                      f"sales {pct(w['sales']):>6}  {tag}")


def gold(copper) -> str:
    if copper is None:
        return "-"
    g, s, c = copper // 10000, copper % 10000 // 100, copper % 100
    return f"{g}g {s:02d}s" if g else f"{s}s {c:02d}c" if s else f"{c}c"


def ago_text(ts: int) -> str:
    """'40 minutes ago', '3 hours ago', '2 days ago'."""
    secs = max(0, time.time() - ts)
    if secs < 5400:
        return f"{max(1, round(secs / 60))} minutes ago"
    if secs < 2 * DAY:
        return f"{round(secs / 3600)} hours ago"
    return f"{round(secs / DAY)} days ago"


def clears(days) -> str:
    if days is None:
        return "sales n/a"
    return f"{days * 24:.0f} hours" if days < 2 else f"{days:.0f} days"


def cmd_floors(cfg, db):
    """Print the price floors: where most stock sits, what is above it and how soon it could go."""
    houses, _ = build(db, house_list(cfg))
    picks = {}
    for kind, h in houses.items():
        fl = [(i, s) for i, s in h["items"].items() if s.get("floor")]
        fragile = sorted((x for x in fl if floor_fragile(x[1]["floor"])), key=lambda x: x[1]["floor"]["clear_days"])
        flips = sorted((x for x in fl if x[1]["floor"]["flip"]), key=lambda x: -x[1]["floor"]["flip"])
        biggest = sorted(fl, key=lambda x: -x[1]["floor"]["units"] * x[1]["floor"]["price"])
        picks[kind] = (fl, fragile[:20], flips[:20], biggest[:15])
    try:
        fill_names(client(cfg), db, [i for p in picks.values() for part in p[1:] for i, _ in part], limit=80)
    except (OSError, http.client.HTTPException, ValueError, SystemExit) as err:
        print(f"(item names not looked up: {err})")
    item_names = names(db)

    def line(item, s):
        f = s["floor"]
        nxt = f"then {gold(f['next'])} ({f['gap'] * 100:+.0f}%)" if f["next"] else "almost nothing above"
        end = f", {f['ending']} end within 2h" if f["ending"] else ""
        return (f"  {item_names.get(item, f'item {item}')[:32]:32} {f['units']:>6} at {gold(f['price']):>9}"
                f"  {f['in_front']:>5} cheaper  {f['thin']:>4} between  {nxt:28} sells {s['sold_per_day']:>6}/day"
                f"  clears in {clears(f['clear_days'])}{end}")
    for kind, (fl, fragile, flips, biggest) in picks.items():
        print(f"\n=== {kind} auction house: {len(fl)} items with a clear floor ===")
        print("\nFloors that could be bought out within a day, with a price jump of 15% or more behind them:")
        for item, s in fragile or []:
            print(line(item, s))
        if not fragile:
            print("  none right now")
        print("\nFlips: buy what is listed at least 5% under the floor and relist 1c under it "
              "(at most 2 days of sales):")
        for item, s in flips:
            f = s["floor"]
            print(f"  {item_names.get(item, f'item {item}')[:32]:32} buy {f['flip_units']:>5}  relist at "
                  f"{gold(f['price'] - 1):>9}  profit about {gold(f['flip']):>9}")
        if not flips:
            print("  none right now")
        print("\nBiggest floors (by gold sitting at them):")
        for item, s in biggest:
            print(line(item, s))


def cmd_items(cfg, db):
    """Look up every item on the auction houses (names, merchant prices, levels) and all recipes now,
    instead of a few hundred per hour."""
    api = client(cfg)
    fill_recipes(api, db, force=True)
    wanted = [i for (i,) in db.execute("SELECT DISTINCT item FROM prev_auctions")]
    wanted += [i for (i,) in db.execute("SELECT DISTINCT item FROM reagents UNION SELECT item FROM recipes")]
    fill_names(api, db, wanted, limit=len(wanted))


def cmd_learn(cfg, db):
    """Replay the saved history for a first track record, then show it."""
    print("Replaying the saved history: what would have been suggested every 6 hours, and what happened next...")
    replay(db, house_list(cfg))
    cmd_record(cfg, db)


def cmd_record(cfg, db):
    """How earlier suggestions turned out, per reason and auction house."""
    now = int(time.time())
    read_trades(db, cfg)
    record = track_record(db, now)
    counts = dict(db.execute("SELECT status, COUNT(*) FROM predictions GROUP BY status"))
    print(f"\nSuggestions written down: {sum(counts.values())}; checked {counts.get('done', 0)}, still waiting "
          f"{counts.get('open', 0)}, not enough data to tell {counts.get('nodata', 0)} (PC off).")
    for kind, _ in house_list(cfg):
        rows = record_summary(record, kind)
        print(f"\n=== {kind} auction house ===")
        if not rows:
            print("  nothing checked yet")
        for label, n, hits, avg, f, mine, won, money in sorted(rows, key=lambda r: -r[1]):
            print(f"  {label:22} {n:>5} checked  {hits:>5} came true ({hits / n:>4.0%})  average {avg:>5.0%} of the "
                  f"expected profit  confidence x{f:.2f}" + ("" if n >= 3 else "  (too few to use yet)")
                  + (f"\n  {'':22} your trades: {won} of {mine} made money, {'+' if money >= 0 else '-'}{gold(abs(money))}"
                     if mine else ""))
    n_trades, n_open = db.execute("SELECT COUNT(*), SUM(closed IS NULL) FROM trades").fetchone()
    if n_trades:
        print(f"\nYour trades read from the addon: {n_trades} ({n_open or 0} still selling). Each finished one counts "
              f"{TRADE_WEIGHT} times as much as an automatic check.")
    print("\n'Came true' = where it would be sold, the lowest price stayed at the resale price for at least two"
          "\nhourly snapshots, and in those hours at least half as many sold as it said to buy; all within its time"
          "\n(2 days; 1 for time of day, 3-4 for supply and levelling, the weekend for weekend rise). Otherwise the"
          "\nprofit counts at the price it mostly had instead, and at most half of it.")


def cmd_run(cfg, db):
    api = client(cfg)
    if not db.execute("SELECT 1 FROM meta WHERE key='replayed'").fetchone():
        try:
            cmd_learn(cfg, db)
        except sqlite3.Error as err:
            print(f"(history replay skipped: {err})")
    print("Running. Checking for a new hourly snapshot every 10 minutes. Press Ctrl+C to stop.")
    while True:
        try:
            cmd_fetch(cfg, db, api)
        except (OSError, http.client.HTTPException, ValueError, sqlite3.Error) as err:   # URLError is an OSError
            print(f"Problem, will retry in 10 minutes: {err}")
            try:
                db.rollback()
            except sqlite3.Error:
                pass
        time.sleep(600)


# =========================================================================== play: cloud prices + your trades
def cloud_repo(cfg) -> str:
    repo = cfg.get("cloud", "repo", fallback="").strip().strip("/")
    if not repo or "YOUR-" in repo or "/" not in repo:
        sys.exit("Set [cloud] repo in config.ini to your GitHub repository, e.g. YourName/pattern-broker.")
    return repo


def cloud_houses(cfg, repo: str, prefer_config: bool = True) -> list[tuple[str, int]]:
    """The houses from config.ini, or else the ones the cloud updater uses (from the phone app's data)."""
    houses = house_list(cfg) if prefer_config else []
    if houses:
        return houses
    owner, _, name = repo.partition("/")
    url = f"https://{owner.lower()}.github.io/{name}/data.json"
    req = urllib.request.Request(url, headers={"User-Agent": "pattern-broker-companion"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        data = json.load(resp)
    houses = [(kind, int(h["id"])) for kind, h in (data.get("houses") or {}).items()]
    if not houses:
        sys.exit("The cloud updater has no houses yet: set the HOUSES variable on GitHub (README part 2, step E).")
    return houses


def read_scans(cfg) -> dict:
    """The latest full scan per house kind saved by the addon (also ones Auctionator started)."""
    best = {}
    for path in saved_variables(cfg):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        at = text.find('["lastScans"] = {')
        if at < 0:
            continue
        try:
            scans, _ = lua_table(text, text.index("{", at))
        except (ValueError, IndexError) as err:
            print(f"(couldn't read your scans from {path.name}: {err})")
            continue
        for kind, sc in scans.items():
            if isinstance(sc, dict) and isinstance(sc.get("items"), dict) and int(sc.get("t") or 0) > best.get(kind, {}).get("t", 0):
                rows = {int(i): [int(r.get(1) or 0), int(r.get(2) or 0), int(r.get(3) or 0)]
                        for i, r in sc["items"].items() if isinstance(r, dict) and r.get(1)}
                best[kind] = {"t": int(sc["t"]), "items": rows}
    return best


def read_game_items(cfg) -> dict:
    """Item details the addon read from the game: {item: [type id, subtype id, slot, rarity, item level,
    required level, name, type name, subtype name, merchant price]}. They fill the gaps in Blizzard's
    web database, which is missing thousands of WoW Forever items."""
    out = {}
    for path in saved_variables(cfg):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        at = text.find('["itemInfo"] = {')
        if at < 0:
            continue
        try:
            table, _ = lua_table(text, text.index("{", at))
        except (ValueError, IndexError) as err:
            print(f"(couldn't read item details from {path.name}: {err})")
            continue
        for item, r in table.items():
            if isinstance(r, dict) and r.get(1) is not None and r.get(7):
                out[int(item)] = [r.get(i) for i in range(1, 11)]
    return out


def read_trade_costs(cfg) -> dict:
    """What you paid for each item, on average per unit, from your trades in the addon's saved data:
    {item: copper each}. Only the item and the price: for the profit of your sold auctions."""
    units, paid = {}, {}
    for path in saved_variables(cfg):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        at = text.find('["trades"] = {')
        if at < 0:
            continue
        try:
            trades, _ = lua_table(text, text.index("{", at))
        except (ValueError, IndexError):
            continue
        for t in trades.values():
            if isinstance(t, dict) and t.get("item") and t.get("qty") and t.get("cost"):
                item = int(t["item"])
                units[item] = units.get(item, 0) + int(t["qty"])
                paid[item] = paid.get(item, 0) + int(t["cost"])
    return {str(i): round(paid[i] / units[i]) for i in units if units[i]}


def read_my_auctions(cfg) -> dict:
    """Your own auctions as the addon noted them at the auction house: {auction number: {item, qty, left,
    kind, posted, expires, price, state}}. The cloud checks them against the hourly data for sales."""
    out = {}
    for path in saved_variables(cfg):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        at = text.find('["myAuctions"] = {')
        if at < 0:
            continue
        try:
            table, _ = lua_table(text, text.index("{", at))
        except (ValueError, IndexError) as err:
            print(f"(couldn't read your auctions from {path.name}: {err})")
            continue
        for auction, m in table.items():
            if isinstance(m, dict) and m.get("item"):
                out[str(int(auction))] = {k: m.get(k) for k in ("item", "qty", "left", "kind", "posted", "expires",
                                                                  "price", "state")}
    return out


def github(token: str, method: str, path: str, body: dict | None = None) -> dict:
    req = urllib.request.Request(f"https://api.github.com{path}", method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
                                          "User-Agent": "pattern-broker-companion"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.load(resp)


def upload_branch(repo: str, token: str, branch: str, name: str, payload: bytes, message: str):
    """Put one file on its own branch as a single commit, replaced every time, so the repository doesn't grow."""
    blob = github(token, "POST", f"/repos/{repo}/git/blobs",
                  {"content": base64.b64encode(payload).decode(), "encoding": "base64"})
    tree = github(token, "POST", f"/repos/{repo}/git/trees",
                  {"tree": [{"path": name, "mode": "100644", "type": "blob", "sha": blob["sha"]}]})
    commit = github(token, "POST", f"/repos/{repo}/git/commits",
                    {"message": message, "tree": tree["sha"], "parents": []})
    try:
        github(token, "PATCH", f"/repos/{repo}/git/refs/heads/{branch}", {"sha": commit["sha"], "force": True})
    except urllib.error.HTTPError as err:
        if err.code not in (404, 422):              # 422/404: the branch doesn't exist yet
            raise
        github(token, "POST", f"/repos/{repo}/git/refs", {"ref": f"refs/heads/{branch}", "sha": commit["sha"]})


# =========================================================================== your sales history, sealed
# The same figures as the addon's My trades > By item / By day (Trades.lua), from the same saved data (read
# only): purchases from your trades (plus "Auction won" mail from before trade tracking), sales from your
# "Auction successful" mail. They go to the phone sealed with your passphrase, since the site is public.

def _saved_table(text: str, name: str):
    at = text.find(f'["{name}"] = {{')
    if at < 0:
        return {}
    value, _ = lua_table(text, text.index("{", at))
    return value if isinstance(value, dict) else {}


def _id_for_name(name, names: dict):
    """Item ID for a name from the mail, as the addon's ns.ItemIDForName: random-suffix gear by its base name."""
    if not isinstance(name, str):
        return None
    if name in names:
        return names[name]
    base = name
    while " of " in base:
        base = base.rsplit(" of ", 1)[0]
        if base in names:
            return names[base]
    return None


def read_history(cfg) -> dict:
    """{items: [[item, name, bought, spent, sold, received, profit, held, heldCost, expired, days]],
        days: [[day, spent, received, profit, sales, buys, expired, running]] (newest first), generated}."""
    trades, mail, names = [], [], {}
    for path in saved_variables(cfg):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
            trades += [t for t in _saved_table(text, "trades").values() if isinstance(t, dict)]
            mail += [e for e in _saved_table(text, "sales").values() if isinstance(e, dict)]
            names.update({k: v for k, v in _saved_table(text, "names").items() if isinstance(k, str)})
        except (OSError, ValueError, IndexError):
            continue
    first = min((int(t.get("t") or 0) for t in trades if t.get("t")), default=None)
    buys = [{"t": int(t.get("t") or 0), "item": t.get("item"), "name": t.get("name"), "qty": int(t.get("qty") or 0),
             "cost": int(t.get("cost") or 0), "trade": t} for t in trades if t.get("qty")]
    buys += [{"t": int(e.get("t") or 0), "item": e.get("id") or _id_for_name(e.get("item"), names), "name": e.get("item"),
              "qty": int(e.get("qty") or 1), "cost": int(e.get("amount") or 0)}
             for e in mail if e.get("kind") == "bought" and (first is None or int(e.get("t") or 0) < first)]
    sold = [{"t": int(e.get("t") or 0), "item": e.get("id") or _id_for_name(e.get("item"), names), "name": e.get("item"),
             "qty": int(e.get("qty") or 1), "got": int(e.get("amount") or 0) - int(e.get("cut") or 0)}
            for e in mail if e.get("kind") == "sold"]
    key = lambda item, name: item if item else f"name:{name}"

    rows: dict = {}
    def row(item, name):
        r = rows.setdefault(key(item, name), {"item": item, "name": name, "bought": 0, "spent": 0, "sold": 0,
                                              "received": 0, "expired": 0, "held": 0, "heldCost": 0.0, "days": []})
        r["item"] = r["item"] or item
        r["name"] = r["name"] or name
        return r
    for b in buys:
        r = row(b["item"], b["name"])
        r["bought"] += b["qty"]
        r["spent"] += b["cost"]
        t = b.get("trade")
        if t:
            left = max(0, int(t.get("qty") or 0) - int(t.get("sold") or 0))
            r["held"] += left
            r["heldCost"] += (int(t.get("cost") or 0) / int(t["qty"]) * left) if t.get("qty") else 0
            if t.get("lastSale") and int(t["lastSale"]) >= int(t.get("t") or 0):
                r["days"].append((int(t["lastSale"]) - int(t["t"])) / DAY)
    for x in sold:
        r = row(x["item"], x["name"])
        r["sold"] += x["qty"]
        r["received"] += x["got"]
    for e in mail:
        if e.get("kind") in ("expired", "cancelled"):
            k = key(e.get("id") or _id_for_name(e.get("item"), names), e.get("item"))
            if k in rows:
                rows[k]["expired"] += int(e.get("returned") or e.get("qty") or 1)
    avg = {k: r["spent"] / r["bought"] for k, r in rows.items() if r["bought"]}
    items = []
    for k, r in rows.items():
        cost = avg.get(k, 0) * min(r["sold"], r["bought"])
        profit = round(r["received"] - cost)
        days = round(sum(r["days"]) / len(r["days"]), 2) if r["days"] else None
        items.append([r["item"], r["name"], r["bought"], r["spent"], r["sold"], r["received"], profit, r["held"],
                      round(r["heldCost"]), r["expired"], days])
    items.sort(key=lambda x: -x[6])

    by_day: dict = {}
    def day(t):
        k = datetime.fromtimestamp(t).strftime("%Y-%m-%d")
        return by_day.setdefault(k, {"spent": 0, "received": 0, "profit": 0.0, "sales": 0, "buys": 0, "expired": 0})
    for b in buys:
        d = day(b["t"])
        d["spent"] += b["cost"]
        d["buys"] += 1
    for x in sold:
        d = day(x["t"])
        d["received"] += x["got"]
        d["sales"] += 1
        d["profit"] += x["got"] - avg.get(key(x["item"], x["name"]), 0) * x["qty"]
    for e in mail:
        if e.get("kind") in ("expired", "cancelled"):
            day(int(e.get("t") or 0))["expired"] += 1
    days, running = [], 0
    for k in sorted(by_day):
        d = by_day[k]
        profit = round(d["profit"])
        running += profit
        days.append([k, d["spent"], d["received"], profit, d["sales"], d["buys"], d["expired"], running])
    days.reverse()
    return {"generated": int(time.time()), "items": items, "days": days}


PASSPHRASE_ROUNDS = 200_000


def _keystream_xor(key: bytes, nonce: bytes, data: bytes) -> bytes:
    """data XOR (HMAC-SHA256(key, nonce || block number) for block 0, 1, 2 ...): a stream cipher from the
    standard library alone, which the phone's browser can repeat with its built-in WebCrypto."""
    import hashlib
    import hmac
    out = bytearray(len(data))
    for i in range(0, len(data), 32):
        block = hmac.new(key, nonce + (i // 32).to_bytes(4, "big"), hashlib.sha256).digest()
        chunk = data[i:i + 32]
        out[i:i + len(chunk)] = bytes(a ^ b for a, b in zip(chunk, block))
    return bytes(out)


def _keys(passphrase: str, salt: bytes) -> tuple[bytes, bytes]:
    import hashlib
    material = hashlib.pbkdf2_hmac("sha256", passphrase.encode("utf-8"), salt, PASSPHRASE_ROUNDS, 64)
    return material[:32], material[32:]


def seal(obj, passphrase: str) -> dict:
    """Encrypt obj (as JSON) with the passphrase: PBKDF2-SHA256 keys, an HMAC-SHA256 keystream, and an
    HMAC-SHA256 tag over everything (encrypt-then-MAC), so a wrong passphrase or tampering is detected."""
    import hashlib
    import hmac
    salt, nonce = os.urandom(16), os.urandom(16)
    enc, mac = _keys(passphrase, salt)
    ct = _keystream_xor(enc, nonce, json.dumps(obj, separators=(",", ":")).encode("utf-8"))
    tag = hmac.new(mac, salt + nonce + ct, hashlib.sha256).digest()
    b64 = lambda b: base64.b64encode(b).decode()
    return {"v": 1, "rounds": PASSPHRASE_ROUNDS, "salt": b64(salt), "nonce": b64(nonce), "data": b64(ct), "tag": b64(tag)}


def unseal(box: dict, passphrase: str):
    """The reverse of seal(); raises ValueError for a wrong passphrase or a changed box."""
    import hashlib
    import hmac
    salt, nonce, ct, tag = (base64.b64decode(box[k]) for k in ("salt", "nonce", "data", "tag"))
    enc, mac = _keys(passphrase, salt)
    if not hmac.compare_digest(hmac.new(mac, salt + nonce + ct, hashlib.sha256).digest(), tag):
        raise ValueError("wrong passphrase, or the data was changed")
    return json.loads(_keystream_xor(enc, nonce, ct))


def upload_live(repo: str, token: str, scans: dict, items: dict | None = None, mine: dict | None = None,
                costs: dict | None = None, personal: dict | None = None):
    """Your latest scans on the 'live' branch as live.json, for the phone app, with the item details the
    game gave (the cloud adds the ones Blizzard's database lacks)."""
    payload = json.dumps({"generated": int(time.time()), "houses": scans, "items": items or {}, "mine": mine or {},
                          "costs": costs or {}, "personal": personal},
                         separators=(",", ":")).encode()
    upload_branch(repo, token, "live", "live.json", payload, "Your latest auction house scan")


def send_scans(cfg, repo: str, houses: list[tuple[str, int]], sent: dict) -> dict:
    """Upload scans newer than the ones already sent. Returns what has been sent now."""
    token = cfg.get("cloud", "token", fallback="").strip()
    scans = {k: v for k, v in read_scans(cfg).items() if k in {kind for kind, _ in houses}}
    items = read_game_items(cfg)
    mine = read_my_auctions(cfg)
    costs = read_trade_costs(cfg)
    passphrase = cfg.get("cloud", "passphrase", fallback="").strip()
    history = read_history(cfg) if passphrase and not passphrase.startswith("PUT_") else None
    if history is None and not sent.get("_said_passphrase"):
        print("To see your sales history on the phone, set [cloud] passphrase in config.ini (see config.example.ini).")
        sent = {**sent, "_said_passphrase": 1}
    mine_key = json.dumps([mine, costs, history and {k: v for k, v in history.items() if k != "generated"}],
                          sort_keys=True)
    if (not scans and not items and not mine) or (all(sent.get(k) == v["t"] for k, v in scans.items())
                                                  and len(items) <= sent.get("_items", 0)
                                                  and mine_key == sent.get("_mine", "{}")):
        return sent
    if not token or token.startswith("PUT_"):
        if not sent.get("_warned"):
            print("Found a full scan, but [cloud] token isn't set in config.ini, so it isn't sent to the phone app.")
        return {**sent, "_warned": 1}
    try:
        upload_live(repo, token, scans, items, mine, costs, seal(history, passphrase) if history else None)
    except urllib.error.HTTPError as err:
        hint = " Check [cloud] token in config.ini (it needs Contents: Read and write)." if err.code in (401, 403, 404) else ""
        print(f"{datetime.now():%H:%M}  Couldn't send your scan to the phone app (GitHub said {err.code}).{hint}")
        return sent
    for kind, v in scans.items():
        when = datetime.fromtimestamp(v["t"]).strftime("%H:%M")
        if sent.get(kind) != v["t"]:
            print(f"{datetime.now():%H:%M}  Sent your {kind} scan from {when} to the phone app "
                  f"({len(v['items']):,} items).")
    if len(items) > sent.get("_items", 0):
        print(f"{datetime.now():%H:%M}  Sent details of {len(items):,} items from the game.")
    if mine_key != sent.get("_mine", "{}"):
        up = sum(1 for m in mine.values() if not m.get("state"))
        print(f"{datetime.now():%H:%M}  Sent your auctions: {up} up, {len(mine) - up} finished. "
              f"You'll get a phone alert when one sells.")
        if history:
            print(f"{datetime.now():%H:%M}  Sent your sales history, sealed with your passphrase "
                  f"({len(history['items'])} items, {len(history['days'])} days).")
    return {**sent, **{k: v["t"] for k, v in scans.items()}, "_items": len(items), "_mine": mine_key}


SEED_HOURLY_DAYS = 7               # what the cloud keeps hour by hour; older days go as one row per day
SEED_KEEP_DAYS = 90


def cmd_seed(cfg, db):
    """Send the price history this PC collected to the cloud, once, so the cloud doesn't start from zero.
    Only prices and sales of the cloud's auction houses go: never your trades or anything personal (the
    repository is public). The cloud's next run merges it, keeping its own data where both have an hour."""
    repo = cloud_repo(cfg)
    token = cfg.get("cloud", "token", fallback="").strip()
    if not token or token.startswith("PUT_"):
        sys.exit("Set [cloud] token in config.ini first (see the README, part 2 step I).")
    houses = cloud_houses(cfg, repo, prefer_config=False)
    ids = {house_id for _, house_id in houses}
    found = {h: (n, lo, hi) for h, n, lo, hi in db.execute(
        "SELECT house, COUNT(*), MIN(ts), MAX(ts) FROM snapshots GROUP BY house")}
    print("The cloud uses: " + ", ".join(f"{kind} {house_id}" for kind, house_id in houses))
    for h, (n, lo, hi) in sorted(found.items()):
        print(f"  this PC has house {h}: {n} hourly snapshots, {datetime.fromtimestamp(lo):%d %b %H:%M} to "
              f"{datetime.fromtimestamp(hi):%d %b %H:%M}" + ("" if h in ids else "  (not used by the cloud: left out)"))
    days = db.execute(f"SELECT COUNT(DISTINCT day) FROM daily WHERE house IN ({','.join('?' * len(ids))})",
                      tuple(ids)).fetchone()[0]
    if not any(h in ids for h in found) and not days:
        sys.exit("This PC has no history for the cloud's auction houses, so there is nothing to send.")
    tmp = HERE / "history_seed.sqlite"
    tmp.unlink(missing_ok=True)
    seed = sqlite3.connect(tmp)
    db.backup(seed)                                   # a copy: your own history file is left as it is
    marks = ",".join("?" * len(ids))
    with seed:
        for table in ("snapshots", "prices", "daily"):
            seed.execute(f"DELETE FROM {table} WHERE house NOT IN ({marks})", tuple(ids))
        for table in ("trades", "predictions", "alerts_sent", "meta", "prev_auctions"):
            seed.execute(f"DELETE FROM {table}")      # personal, or only useful on this PC
    prune(seed, hourly_days=SEED_HOURLY_DAYS, keep_days=SEED_KEEP_DAYS)
    seed.execute("VACUUM")
    seed.close()
    print("Packing it...")
    packed = lzma.compress(tmp.read_bytes(), preset=6)
    tmp.unlink(missing_ok=True)
    print(f"Sending {len(packed) / 1e6:.1f} MB to github.com/{repo} ...")
    try:
        upload_branch(repo, token, "seed", "history-seed.sqlite.xz", packed, "Price history from the PC companion")
    except urllib.error.HTTPError as err:
        hint = " Check [cloud] token in config.ini (it needs Contents: Read and write)." if err.code in (401, 403, 404) else ""
        sys.exit(f"Couldn't send it (GitHub said {err.code}).{hint}")
    print("Sent. The cloud merges it on its next run (within half an hour), then removes the copy.")


def lua_generated(text: str) -> int:
    """The 'generated = ...' time in an addon data file, 0 when it has none."""
    m = re.search(r"^\s*generated\s*=\s*(\d+)", text[:2000], re.M)
    return int(m.group(1)) if m else 0


def download_addon_data(repo: str, target: Path) -> bool:
    """Fetch the cloud's finished addon file (about 1.5 MB) from the phone app's site into target.
    Only downloads when it changed, and never replaces a newer file with an older one. True when replaced."""
    owner, _, name = repo.partition("/")
    url = f"https://{owner.lower()}.github.io/{name}/PatternBroker_Data.lua"
    tag_file = target.with_name("PatternBroker_Data.etag")
    headers = {"User-Agent": "pattern-broker-companion"}
    if target.exists() and tag_file.exists():
        etag = tag_file.read_text(encoding="utf-8").strip()
        if etag:
            headers["If-None-Match"] = etag
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=120) as resp:
            body = resp.read()
            etag = resp.headers.get("ETag") or ""
    except urllib.error.HTTPError as err:
        if err.code == 304:
            return False
        if err.code == 404:
            raise OSError("no prices on the phone app's site yet: check that the 'Update prices' workflow "
                          "has run successfully on GitHub") from None
        raise
    text = body.decode("utf-8", errors="replace")
    got = lua_generated(text)
    if "PatternBroker_Official = {" not in text[:2000] or not got:
        raise ValueError("the downloaded prices file doesn't look right; keeping the one you have")
    try:
        have = lua_generated(target.read_text(encoding="utf-8", errors="replace")) if target.exists() else 0
    except OSError:
        have = 0
    tag_file.write_text(etag, encoding="utf-8")
    if got <= have:
        return False
    tmp = target.with_suffix(".tmp")
    tmp.write_bytes(body)
    os.replace(tmp, target)                          # never leave a half-written file for the game
    return True


def toc_version(text: str) -> tuple:
    """(0, 10, 0) from a .toc's '## Version: 0.10.0' line, () when it has none."""
    m = re.search(r"^## Version:\s*([\d.]+)", text, re.M)
    return tuple(int(x) for x in m.group(1).split(".") if x.isdigit()) if m else ()


def check_for_update(repo: str, addon: Path):
    """Say so when the addon installed is older than the one on GitHub (pc\\install_update.bat updates it)."""
    try:
        have = toc_version((addon / "PatternBroker.toc").read_text(encoding="utf-8", errors="replace"))
        url = f"https://raw.githubusercontent.com/{repo}/main/PatternBroker/PatternBroker.toc"
        req = urllib.request.Request(url, headers={"User-Agent": "pattern-broker-companion"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            latest = toc_version(resp.read().decode("utf-8", errors="replace"))
    except (OSError, ValueError):
        return
    show = lambda v: ".".join(map(str, v)) or "?"
    if have and latest and have < latest:
        print(f"Update available: you have Pattern Broker {show(have)}, GitHub has {show(latest)}. "
              f"Close WoW and run pc\\install_update.bat.")
    elif have:
        print(f"Pattern Broker {show(have)}: up to date.")


def cmd_play(cfg):
    """While you play: keep the addon's prices current from the cloud, and send your scans to the phone app.

    Downloads only the cloud's finished addon file (about 1.5 MB, and only when it changed), not the full
    price history: the cloud already works out the deals and the track record. Your trades and sales are
    tracked by the addon itself. Checks every 5 minutes for new prices, and every 15 seconds for full scans
    saved by the game (when you /reload or log out). With [cloud] token set, your latest full scan (yours or
    Auctionator's) is sent to the phone app."""
    repo = cloud_repo(cfg)
    addon = Path(cfg.get("paths", "addon_folder"))
    if not addon.is_dir():
        sys.exit(f"Addon folder not found: {addon}\nCheck [paths] addon_folder in config.ini.")
    data_file = addon / "PatternBroker_Data.lua"
    houses = None
    seen_saves = None
    sent = {}
    print(f"Play mode: prices from github.com/{repo}, scans from your addon. Press Ctrl+C to stop.")
    check_for_update(repo, addon)
    next_cloud = 0.0
    while True:
        try:
            saves = tuple((str(p), p.stat().st_mtime) for p in saved_variables(cfg))
            if saves != seen_saves:
                houses = houses or cloud_houses(cfg, repo)
                sent = send_scans(cfg, repo, houses, sent)
                seen_saves = saves
            if time.time() >= next_cloud:
                next_cloud = time.time() + 300
                if download_addon_data(repo, data_file):
                    text = data_file.read_text(encoding="utf-8", errors="replace")
                    snaps = [int(x) for x in re.findall(r"snapshot = (\d+)", text[:200000])]
                    when = datetime.fromtimestamp(max(snaps)).strftime("%H:%M") if snaps else "?"
                    print(f"{datetime.now():%H:%M}  Addon updated: cloud prices from {when}. "
                          f"Type /reload in game to see it.")
        except (OSError, http.client.HTTPException, ValueError) as err:   # URLError is an OSError
            print(f"{datetime.now():%H:%M}  Problem, will retry shortly: {err}")
            next_cloud = min(next_cloud, time.time() + 300)
        time.sleep(15)


def main(argv: list[str]):
    command = argv[1] if len(argv) > 1 else "fetch"
    cfg = load_config()
    if command == "houses":
        cmd_houses(cfg)
        return
    if command == "play":
        cmd_play(cfg)
        return
    db = open_db(HERE / cfg.get("paths", "history_file", fallback="pattern_broker_history.sqlite"))
    if command == "fetch":
        cmd_fetch(cfg, db)
    elif command == "run":
        cmd_run(cfg, db)
    elif command == "export":
        export(cfg, db)
    elif command == "weekend":
        cmd_weekend(cfg, db)
    elif command == "floors":
        cmd_floors(cfg, db)
    elif command == "items":
        cmd_items(cfg, db)
    elif command == "record":
        cmd_record(cfg, db)
    elif command == "learn":
        cmd_learn(cfg, db)
    elif command == "seed":
        cmd_seed(cfg, db)
    else:
        print(__doc__)


if __name__ == "__main__":
    main(sys.argv)
