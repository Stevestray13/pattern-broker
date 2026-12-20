#!/usr/bin/env python3
"""Pattern Broker cloud updater. GitHub Actions runs this every hour.

It downloads the newest Blizzard snapshot for your auction houses, updates the price history,
writes the phone app's data (data.json) and the addon's data file (PatternBroker_Data.lua),
and sends phone alerts through ntfy.

Settings come from GitHub (Settings > Secrets and variables > Actions):
  secrets:   BNET_CLIENT_ID, BNET_CLIENT_SECRET
  variables: HOUSES        e.g.  Horde=114,Blackwater=117   (leave unset to list the houses first)
             REGION        eu (default) or us
             NTFY_TOPIC    your private alert topic name (optional)
             ALERT_MIN_PROFIT_GOLD   only alert deals worth at least this much (default 5)
"""
from __future__ import annotations

import gzip
import json
import lzma
import os
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "companion"))
import pattern_broker_companion as pb  # noqa: E402

# The price history lives on the 'data' branch, which the workflow unpacks into HIST before this runs and
# publishes from it afterwards: xz-compressed and split into parts under GitHub's file size limit (100 MB;
# it warns from 50 MB). Before December 2026 it was one gzip file, which is still read once if found.
HIST = ROOT / "history"
PART_NAME = "history.sqlite.xz"
PART_SIZE = 45 * 1000 * 1000
DB_GZ = HIST / "history.sqlite.gz"
DB = ROOT / "history.sqlite"
SEED = ROOT / "history-seed.sqlite.xz"   # price history sent once from the PC companion ('seed' branch)
SEED_DB = ROOT / "history-seed.sqlite"
SEED_DONE = ROOT / "seed_merged"
LIVE = ROOT / "live.json"                # your latest scan and the game's item details ('live' branch)         # tells the workflow it can remove the 'seed' branch
OUT = ROOT / "site_out"
NAME_LOOKUPS_PER_RUN = 400


def env(name: str, default: str = "") -> str:
    return (os.environ.get(name) or default).strip()


def parse_houses(raw: str) -> list[tuple[str, int]]:
    out = []
    for part in raw.replace(";", ",").split(","):
        if "=" in part:
            kind, hid = part.split("=", 1)
            out.append((kind.strip().title(), int(hid.strip())))
    return out


def site_build() -> str:
    """A short fingerprint of the app's page: changes whenever a new version of the app is published."""
    import hashlib
    return hashlib.sha1((ROOT / "site" / "index.html").read_bytes()).hexdigest()[:12]


def copy_site():
    if OUT.exists():
        shutil.rmtree(OUT)
    shutil.copytree(ROOT / "site", OUT)
    page = OUT / "index.html"                     # stamp the page, so open copies can tell they're outdated
    page.write_text(page.read_text(encoding="utf-8").replace('"__BUILD__"', f'"{site_build()}"', 1), encoding="utf-8")


def history_parts() -> list[Path]:
    return sorted(HIST.glob(PART_NAME + ".*"))


def restore_db():
    """Unpack the saved history into DB: the xz parts, or the older single gzip file."""
    parts = history_parts()
    if parts:
        packed = b"".join(p.read_bytes() for p in parts)
        if shutil.which("xz"):
            DB.write_bytes(subprocess.run(["xz", "-d", "-c"], input=packed, capture_output=True, check=True).stdout)
        else:
            DB.write_bytes(lzma.decompress(packed))
        print(f"History restored: {len(packed) / 1e6:.1f} MB in {len(parts)} part(s).")
    elif DB_GZ.exists():
        with gzip.open(DB_GZ, "rb") as src, open(DB, "wb") as dst:
            shutil.copyfileobj(src, dst)
        print(f"History restored from the older gzip file ({DB_GZ.stat().st_size / 1e6:.1f} MB).")
    else:
        print("No history yet: starting fresh.")


def merge_seed(db, houses_cfg):
    """Add the PC's history, for hours before the cloud's own first snapshot of each house (where both have
    data, the cloud's is kept). Prices and sales only."""
    if not SEED.exists():
        return
    SEED_DB.write_bytes(lzma.decompress(SEED.read_bytes()))
    pb.open_db(SEED_DB).close()                      # same columns as here, even from an older version
    db.execute("ATTACH DATABASE ? AS seed", (str(SEED_DB),))
    cols = lambda t: ", ".join(r[1] for r in db.execute(f"PRAGMA main.table_info({t})"))
    added = {}
    with db:
        for _, house in houses_cfg:
            first = db.execute("SELECT MIN(ts) FROM snapshots WHERE house=?", (house,)).fetchone()[0] or 2 ** 62
            for table, tcol in (("snapshots", "ts"), ("prices", "ts"), ("daily", "day")):
                c = cols(table)
                cur = db.execute(f"INSERT OR IGNORE INTO main.{table} ({c}) SELECT {c} FROM seed.{table} "
                                 f"WHERE house=? AND {tcol} < ?", (house, first))
                added[table] = added.get(table, 0) + cur.rowcount
        for table in ("item_names", "recipes", "reagents"):
            c = cols(table)
            db.execute(f"INSERT OR IGNORE INTO main.{table} ({c}) SELECT {c} FROM seed.{table}")
    db.execute("DETACH DATABASE seed")
    SEED_DB.unlink(missing_ok=True)
    SEED_DONE.touch()
    print(f"Merged the PC's history: {added.get('snapshots', 0)} snapshots, {added.get('prices', 0):,} hourly prices, "
          f"{added.get('daily', 0):,} daily rows.")


def merge_game_items(db):
    """Item details the addon read from the game, for items Blizzard's web database doesn't have (or has
    no name for). Blizzard's own details are kept wherever it has them."""
    if not LIVE.exists():
        return
    try:
        items = json.loads(LIVE.read_text(encoding="utf-8")).get("items") or {}
    except ValueError as err:
        print(f"(live.json unreadable: {err})")
        return
    added = named = 0
    with db:
        for key, r in items.items():
            if not isinstance(r, list) or len(r) < 10 or r[0] is None or not r[6]:
                continue
            item = int(key)
            cls, sub, slot, quality, ilvl, req, name, type_name, sub_name, sell = r[:10]
            cur = db.execute("INSERT OR IGNORE INTO item_info VALUES (?, ?, ?, ?, ?, ?, ?)",
                             (item, int(cls), int(sub or 0), slot or "", int(quality or 1), int(ilvl or 0), int(req or 0)))
            added += cur.rowcount
            level = int(req or 0) or min(60, int(ilvl or 0))
            cur = db.execute("UPDATE item_names SET name=?, vendor=COALESCE(NULLIF(vendor, 0), ?), lvl=COALESCE(NULLIF(lvl, 0), ?) "
                             "WHERE item=? AND (name IS NULL OR name='')", (name, int(sell or 0), level, item))
            if not cur.rowcount:
                cur = db.execute("INSERT OR IGNORE INTO item_names (item, name, checked, vendor, buy, lvl) VALUES (?, ?, ?, ?, ?, ?)",
                                 (item, name, int(time.time()), int(sell or 0), 0, level))
            named += cur.rowcount
            if type_name:
                db.execute("INSERT OR IGNORE INTO item_labels VALUES ('class', ?, ?)", (str(int(cls)), type_name))
            if sub_name:
                db.execute("INSERT OR IGNORE INTO item_labels VALUES ('sub', ?, ?)", (f"{int(cls)}.{int(sub or 0)}", sub_name))
    if added or named:
        print(f"Item details from the game: {added} new items, {named} names filled in.")


def save_db(db):
    """Pack DB for the 'data' branch: xz (about 40% smaller than gzip), split into parts under PART_SIZE.
    Only the new parts are left in HIST, so the workflow publishes exactly these."""
    db.execute("VACUUM")
    db.close()
    if shutil.which("xz"):                         # the runner's xz uses every core: about 20 s for 175 MB
        packed = subprocess.run(["xz", "-T0", "-6", "-c", str(DB)], capture_output=True, check=True).stdout
    else:
        packed = lzma.compress(DB.read_bytes(), preset=6)
    if HIST.exists():
        shutil.rmtree(HIST)
    HIST.mkdir(parents=True)
    count = 0
    for i in range(0, len(packed), PART_SIZE):
        (HIST / f"{PART_NAME}.{count:03d}").write_bytes(packed[i:i + PART_SIZE])
        count += 1
    print(f"History saved: {len(packed) / 1e6:.1f} MB compressed, in {count} part(s).")


# --------------------------------------------------------------------------- phone alerts
def notify(topic: str, title: str, message: str, click: str):
    req = urllib.request.Request(f"https://ntfy.sh/{topic}", data=message.encode("utf-8"), method="POST",
                                 headers={"Title": title.encode("utf-8").decode("latin-1", "ignore"),
                                          "Tags": "moneybag", "Click": click})
    try:
        urllib.request.urlopen(req, timeout=20).read()
    except Exception as err:
        print(f"Alert not sent: {err}")


def money(c: int) -> str:
    g, s = c // 10000, (c % 10000) // 100
    return f"{g}g {s:02d}s" if g else f"{s}s {c % 100:02d}c"


def send_alerts(db, houses: dict, deals: dict, item_names: dict, watchlist: list, topic: str, site_url: str):
    if not topic:
        return
    now = int(time.time())
    min_profit = float(env("ALERT_MIN_PROFIT_GOLD", "5")) * 10000

    def once(key: str) -> bool:
        if db.execute("SELECT 1 FROM alerts_sent WHERE key=?", (key,)).fetchone():
            return False
        db.execute("INSERT INTO alerts_sent VALUES (?, ?)", (key, now))
        return True

    sent = 0
    for w in watchlist:
        kind = w.get("house", "Horde")
        s = houses.get(kind, {}).get("items", {}).get(int(w["item"]))
        target = int(float(w.get("below_gold", 0)) * 10000)
        if s and target and s["low"] <= target and once(f"watch:{kind}:{w['item']}:{now // 86400}"):
            name = item_names.get(int(w["item"]), f"Item {w['item']}")
            notify(topic, f"{name} is under your target",
                   f"{kind}: lowest {money(s['low'])} (target {money(target)}), {s['units']} listed.", site_url)
            sent += 1
    for kind, rows in deals.items():
        for item, low, usual, units, profit, conf, *more in rows[:5]:
            if profit >= min_profit and conf >= 70 and once(f"deal:{kind}:{item}:{now // 86400}"):
                name = item_names.get(item, f"Item {item}")
                why = more[0] if more else "Deal"
                notify(topic, f"{why}: {name}",
                       f"{kind}: buy {units} from {money(low)}, sell for {money(usual)}, profit about {money(profit)} "
                       f"(confidence {conf}).", site_url)
                sent += 1
    # outliers: an empty house where it sells 100+ a day (up to 3), and unusually high prices for items you've
    # bought before, so you may hold some (up to 2); each item once a day
    yours = set(trade_costs())
    empty = high = 0
    for kind, h in houses.items():
        for kind_of, item, now_price, avg, ratio, per_day, units, other, other_low, seen, list_at in h.get("outliers") or []:
            name = item_names.get(item, f"Item {item}")
            if kind_of == "empty" and empty < 3 and once(f"empty:{kind}:{item}:{now // 86400}"):
                where = f" {other} has it from {money(other_low)}." if other and other_low else ""
                notify(topic, f"Empty at {kind}: {name}",
                       f"None listed at {kind}, where about {per_day:.0f} sell a day at around {money(avg)}.{where} "
                       f"Whoever lists first sets the price.", site_url)
                empty += 1
                sent += 1
            elif kind_of == "high" and item in yours and high < 2 and once(f"high:{kind}:{item}:{now // 86400}"):
                notify(topic, f"Selling high at {kind}: {name}",
                       f"The lowest is {money(now_price)}, {ratio / 1000:.1f}x its usual {money(avg)} (about "
                       f"{per_day:.0f} sell a day). If you hold some, list at about {money(list_at)}.", site_url)
                high += 1
                sent += 1
    db.commit()
    print(f"Alerts sent: {sent}.")


# --------------------------------------------------------------------------- your own auctions
MINE_KEEP = 30 * 86400            # finished auctions stay in the app (the Sold tab) this long


def trade_costs() -> dict:
    """{item: what you paid each, on average}, sent by play mode from your trades."""
    try:
        return {int(k): int(v) for k, v in (json.loads(LIVE.read_text(encoding="utf-8")).get("costs") or {}).items()}
    except (OSError, ValueError, AttributeError):
        return {}


def profit_text(item: int, units: int, net: float, costs: dict) -> str:
    cost = costs.get(item)
    if not cost:
        return ""
    profit = round(net - cost * units)
    return f" Profit about {'-' if profit < 0 else ''}{pb.gold(abs(profit))} (you paid {pb.gold(cost)} each)."


def relist_price(book: list[tuple[int, int]], per_day: float) -> int | None:
    """The price to relist at so that no more than a day's sales are listed cheaper than you: just under the
    first listing beyond a day's worth of cheaper units. book = [(price each, units)] of the others."""
    cum = 0
    for price, units in sorted(book):
        if cum + units > per_day:
            return max(1, price - 1)
        cum += units
    return None


def undercut_check(db, house: int, kind: str, stats: dict, names: dict, my_ids: set) -> list[tuple[str, str]]:
    """For each of your listed auctions at this house: units listed cheaper than yours, how many sell a day
    there, and when more are ahead of you than sell in a day, a relist price. One alert per auction."""
    alerts = []
    rows = db.execute("SELECT id, item, price, seen_left, advised FROM my_auctions WHERE kind=? AND state='listed'",
                      (kind,)).fetchall()
    for aid, item, price, left, advised in rows:
        if not price:
            continue
        book = [(p, q) for a, p, q in db.execute("SELECT auction, price, qty FROM prev_auctions WHERE house=? AND item=? "
                                                 "AND price IS NOT NULL", (house, item)) if a not in my_ids]
        ahead = sum(q for p, q in book if p < price)
        s = stats.get(item) or {}
        per_day = s.get("sold_per_day") or 0.0
        advice = None
        if per_day > 0 and ahead > per_day:
            advice = relist_price(book, per_day)
            if advice is not None and advice >= price:
                advice = None
        db.execute("UPDATE my_auctions SET ahead=?, per_day=?, advice=?, advised=? WHERE id=?",
                   (ahead, per_day, advice, (advised or 1) if advice else None, aid))
        if advice and not advised:
            name = names.get(item) or f"Item {item}"
            alerts.append((f"Undercut: {name}",
                           f"{kind}: {ahead} listed cheaper than your {pb.gold(price)}, and about {per_day:.0f} sell a day, "
                           f"so yours may not sell before it ends. Relisting at {pb.gold(advice)} puts at most a day's sales "
                           f"ahead of you (cancelling loses the deposit)."))
    return alerts


def track_my_auctions(db, houses_cfg, stats_by_kind: dict | None = None) -> list[tuple[str, str]]:
    """Check your auctions (sent by play mode) against the newest hourly snapshot of their house. An auction
    first has to be seen in a snapshot (that also shows its number matches Blizzard's); when it is then gone
    before its time is up and you didn't cancel it, it was bought. Returns the phone alerts to send:
    [(title, message)]. States: waiting (not in a snapshot yet), listed, sold, expired, cancelled, unmatched
    (never appeared: the numbers may not match)."""
    alerts = []
    mine = {}
    if LIVE.exists():
        try:
            mine = json.loads(LIVE.read_text(encoding="utf-8")).get("mine") or {}
        except ValueError:
            mine = {}
    names = pb.names(db)
    costs = trade_costs()
    house_of = {kind: house for kind, house in houses_cfg}
    cut_of = lambda kind: pb.AH_CUT_NEUTRAL if kind == "Blackwater" else pb.AH_CUT
    with db:
        for key, m in mine.items():
            if not isinstance(m, dict) or m.get("kind") not in house_of or not m.get("item"):
                continue
            db.execute("INSERT OR IGNORE INTO my_auctions (id, kind, item, qty, posted, state) VALUES (?, ?, ?, ?, ?, 'waiting')",
                       (int(key), m["kind"], int(m["item"]), int(m.get("qty") or 1), int(m.get("posted") or 0)))
            db.execute("UPDATE my_auctions SET expires=?, game_state=? WHERE id=?",
                       (int(m.get("expires") or 0) or None, m.get("state"), int(key)))
        now = int(time.time())
        for kind, house in house_of.items():
            snap = db.execute("SELECT MAX(ts) FROM snapshots WHERE house=?", (house,)).fetchone()[0]
            if not snap:
                continue
            current = {a: (q, p) for a, q, p in db.execute("SELECT auction, qty, price FROM prev_auctions WHERE house=?", (house,))}
            rows = db.execute("SELECT id, item, qty, posted, expires, game_state, state, seen_ts, seen_left, price, sold "
                              "FROM my_auctions WHERE kind=? AND state IN ('waiting', 'listed')", (kind,)).fetchall()
            for aid, item, qty, posted, expires, game, state, seen_ts, seen_left, price, sold in rows:
                name = names.get(item) or f"Item {item}"
                if game == "cancelled":
                    db.execute("UPDATE my_auctions SET state='cancelled', done_ts=? WHERE id=?", (now, aid))
                    continue
                if aid in current:
                    left, unit = current[aid]
                    if state == "listed" and seen_left and left < seen_left:       # part of a stack was bought
                        n = seen_left - left
                        sold = (sold or 0) + n
                        alerts.append((f"Sold {n}: {name}",
                                       f"{kind}: {n} of {qty} sold at {pb.gold(unit)} each (about {pb.gold(round(unit * n * (1 - cut_of(kind))))} "
                                       f"after the cut). {left} still listed."
                                       + profit_text(item, n, unit * n * (1 - cut_of(kind)), costs)))
                    db.execute("UPDATE my_auctions SET state='listed', seen_ts=?, seen_left=?, price=?, sold=? WHERE id=?",
                               (snap, left, unit, sold or 0, aid))
                elif state == "listed" and snap > (seen_ts or 0):
                    left = seen_left or qty
                    if expires and snap >= expires - 900:
                        db.execute("UPDATE my_auctions SET state='expired', done_ts=? WHERE id=?", (snap, aid))
                        alerts.append((f"Expired: {name}", f"{kind}: your {left} didn't sell and came back by mail. "
                                                           f"Relist, or check the price."))
                    else:
                        db.execute("UPDATE my_auctions SET state='sold', sold=?, done_ts=? WHERE id=?",
                                   ((sold or 0) + left, snap, aid))
                        total = (price or 0) * left
                        alerts.append((f"Sold: {name}", f"{kind}: {left} sold at {pb.gold(price or 0)} each, about "
                                                        f"{pb.gold(round(total * (1 - cut_of(kind))))} after the cut. "
                                                        f"Collect it from your mailbox."
                                                        + profit_text(item, left, total * (1 - cut_of(kind)), costs)))
                elif state == "waiting" and posted and snap - posted > 2 * 3600:
                    db.execute("UPDATE my_auctions SET state=? , done_ts=? WHERE id=?",
                               ("sold" if game == "sold" else "unmatched", snap, aid))
        my_ids = {i for (i,) in db.execute("SELECT id FROM my_auctions")}
        for kind, house in house_of.items():
            alerts += undercut_check(db, house, kind, (stats_by_kind or {}).get(kind) or {}, names, my_ids)
        db.execute("DELETE FROM my_auctions WHERE done_ts IS NOT NULL AND done_ts < ?", (now - MINE_KEEP,))
    unmatched = db.execute("SELECT COUNT(*) FROM my_auctions WHERE state='unmatched'").fetchone()[0]
    listed = db.execute("SELECT COUNT(*) FROM my_auctions WHERE state='listed'").fetchone()[0]
    print(f"Your auctions: {listed} listed, {len(alerts)} changes to report"
          + (f", {unmatched} never found in Blizzard's data (auction numbers may not match)." if unmatched else "."))
    return alerts


def my_auctions_for_app(db) -> list:
    """[[auction, item, house, units, units left, state, price each, expires, finished at, units sold,
    units listed cheaper, units sold a day there, suggested relist price]]"""
    return [list(r) for r in db.execute(
        "SELECT id, item, kind, qty, seen_left, state, price, expires, done_ts, sold, ahead, per_day, advice FROM my_auctions "
        "ORDER BY COALESCE(done_ts, 9e18) DESC, posted DESC")]


# --------------------------------------------------------------------------- phone app data
def write_app_data(db, houses: dict, deals: dict, item_names: dict, watchlist: list, region: str):
    data = {"generated": int(time.time()), "build": site_build(), "region": region, "houses": {}, "deals": deals,
            "names": {}, "watchlist": watchlist}
    used = set()
    for kind, h in houses.items():
        items = {}
        for item, s in h["items"].items():
            items[item] = [s["low"], s["market"], s["units"], s["avg14"], s["avg3"], s["sold_per_day"],
                           s["sell_day"], s["buy_day"], s["spark"], s.get("sold_hour"), s.get("sold_hour_value"),
                           s.get("timing"), s.get("sale24"), s.get("sale7d"), s.get("last_sale"), s.get("last_sale_ts")]
            used.add(item)
        sold_out = {item: [g["last_seen"], g["last_low"], g["fair"], g.get("timing")]
                    for item, g in (h.get("gone") or {}).items()}
        data["houses"][kind] = {"id": h["id"], "snapshot": h["snapshot"], "items": items, "soldOut": sold_out}
        used.update(sold_out)
        data.setdefault("consumables", {})[kind] = h.get("consumables") or []
        used.update(r[0] for r in data["consumables"][kind])
        data.setdefault("outliers", {})[kind] = h.get("outliers") or []
        used.update(r[1] for r in data["outliers"][kind])
    data["mine"] = my_auctions_for_app(db)
    costs = trade_costs()
    data["costs"] = {r[1]: costs[r[1]] for r in data["mine"] if r[1] in costs}    # what you paid each, for profit
    used |= {r[1] for r in data["mine"]}
    data["names"] = {i: n for i, n in item_names.items() if i in used}
    # for browsing like the auction house: {item: [type, subtype, slot, rarity 0-7, item level, required level]}
    data["info"], data["labels"] = pb.item_details(db, used)
    (OUT / "data.json").write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")


def setup_mode(api, region: str):
    """No houses chosen yet: list them so the phone app can show which to pick."""
    houses = pb.list_houses(api)
    for h in houses:
        print(f"id {h['id']:>4}  {h['name']:<32} {h['listings']:>7} listings")
    (OUT / "data.json").write_text(json.dumps({"setup": True, "region": region, "generated": int(time.time()),
                                               "houseList": houses}), encoding="utf-8")
    print("Set the HOUSES variable (for example Horde=114) and run the workflow again.")


def main():
    client_id, secret = env("BNET_CLIENT_ID"), env("BNET_CLIENT_SECRET")
    if not client_id or not secret:
        sys.exit("Add BNET_CLIENT_ID and BNET_CLIENT_SECRET as repository secrets.")
    region = env("REGION", "eu").lower()
    api = pb.Blizzard(client_id, secret, region)
    copy_site()

    houses_cfg = parse_houses(env("HOUSES"))
    if not houses_cfg:
        setup_mode(api, region)
        return

    restore_db()
    db = pb.open_db(DB)
    merge_seed(db, houses_cfg)
    merge_game_items(db)
    new_data = pb.fetch_all(api, db, houses_cfg)
    pb.prune(db, hourly_days=7, keep_days=90)
    try:
        pb.fill_recipes(api, db)
        pb.fill_item_info(api, db)                  # type, slot, rarity, levels: for browsing in the app
        pb.fill_names(api, db, [i for (i,) in db.execute("SELECT DISTINCT item FROM prev_auctions")], 1500)
    except Exception as err:                        # lookups help the deal finder but aren't essential
        print(f"Item lookups skipped: {err}")
    houses, deals = pb.learn(db, houses_cfg)         # also scores earlier suggestions and logs these
    mine_alerts = track_my_auctions(db, houses_cfg, {k: h["items"] for k, h in houses.items()})

    watchlist = json.loads((ROOT / "watchlist.json").read_text(encoding="utf-8")) if (ROOT / "watchlist.json").exists() else []
    wanted = [d[0] for rows in deals.values() for d in rows] + [int(w["item"]) for w in watchlist]
    for h in houses.values():
        wanted += sorted(h["items"], key=lambda i: -h["items"][i]["units"])
    pb.fill_names(api, db, wanted, NAME_LOOKUPS_PER_RUN)
    item_names = pb.names(db)

    pb.write_lua(OUT / "PatternBroker_Data.lua", houses, deals, item_names)
    write_app_data(db, houses, deals, item_names, watchlist, region)
    repo = env("GITHUB_REPOSITORY", "you/pattern-broker")
    owner, _, name = repo.partition("/")
    site = f"https://{owner}.github.io/{name}/"
    if env("NTFY_TOPIC"):
        for title, message in mine_alerts:
            notify(env("NTFY_TOPIC"), title, message, site)
    if new_data:
        send_alerts(db, houses, deals, item_names, watchlist, env("NTFY_TOPIC"), site)
    save_db(db)


if __name__ == "__main__":
    main()
