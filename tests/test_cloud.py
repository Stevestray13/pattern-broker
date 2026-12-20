"""The cloud updater: saving the history, merging the PC's history, your auctions, item details from the game."""
import json
import sqlite3

import pytest

import cloud_update as cu
import pattern_broker_companion as pb
from conftest import HOUSES, HORDE, HOUR, Listings, listing


@pytest.fixture
def cloud_root(tmp_path, monkeypatch):
    monkeypatch.setattr(cu, "ROOT", tmp_path)
    monkeypatch.setattr(cu, "HIST", tmp_path / "history")
    monkeypatch.setattr(cu, "DB", tmp_path / "history.sqlite")
    monkeypatch.setattr(cu, "DB_GZ", tmp_path / "history" / "history.sqlite.gz")
    monkeypatch.setattr(cu, "LIVE", tmp_path / "live.json")
    for name in ("SEED", "SEED_DB", "SEED_DONE"):
        monkeypatch.setattr(cu, name, tmp_path / getattr(cu, name).name)
    return tmp_path


def _counts(path):
    con = sqlite3.connect(path)
    out = {t: con.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0] for t in ("snapshots", "prices", "prev_auctions")}
    con.close()
    return out


@pytest.mark.parametrize("part_size", [45 * 1000 * 1000, 2000])
def test_history_saved_in_parts_and_restored_unchanged(cloud_root, flip_history, monkeypatch, part_size):
    db, _ = flip_history
    db.commit()
    monkeypatch.setattr(cu, "PART_SIZE", part_size)
    src = cloud_root / "src.sqlite"
    sqlite3.connect(db.execute("PRAGMA database_list").fetchone()[2]).backup(sqlite3.connect(src))
    before = _counts(src)
    src.rename(cu.DB)
    cu.save_db(pb.open_db(cu.DB))
    parts = cu.history_parts()
    assert parts and all(p.stat().st_size <= part_size for p in parts)
    assert (len(parts) > 1) == (part_size == 2000)
    cu.DB.unlink()
    cu.restore_db()
    assert _counts(cu.DB) == before


def test_old_gzip_history_is_still_read(cloud_root, flip_history):
    import gzip
    db, _ = flip_history
    db.commit()
    path = db.execute("PRAGMA database_list").fetchone()[2]
    cu.HIST.mkdir()
    with open(path, "rb") as f, gzip.open(cu.DB_GZ, "wb") as g:
        g.write(f.read())
    cu.restore_db()
    assert _counts(cu.DB) == _counts(path)


def test_my_auctions_sold_part_sold_expired_cancelled_unmatched(cloud_root, db):
    db.execute("INSERT INTO item_names (item, name, checked, vendor) VALUES (15751, 'Pattern: Blue Suede Bracers', 0, 0), "
               "(2589, 'Linen Cloth', 0, 0)")
    db.commit()
    t0 = 1_800_000_000 // HOUR * HOUR
    others = Listings.fixed(900, 2589, 20, 100, 5)
    mine = {
        "101": {"item": 15751, "qty": 1, "kind": "Horde", "posted": t0 - 600, "expires": t0 + 47 * HOUR},
        "102": {"item": 2589, "qty": 20, "kind": "Horde", "posted": t0 - 600, "expires": t0 + 47 * HOUR},
        "103": {"item": 15751, "qty": 1, "kind": "Horde", "posted": t0 - 600, "expires": t0 + 2 * HOUR},
        "104": {"item": 15751, "qty": 1, "kind": "Horde", "posted": t0 - 600, "expires": t0 + 47 * HOUR},
        "105": {"item": 15751, "qty": 1, "kind": "Horde", "posted": t0 - 600, "expires": t0 + 47 * HOUR},
    }
    snaps = [
        [listing(101, 15751, 1, 420000), listing(102, 2589, 20, 120), listing(103, 15751, 1, 430000), listing(104, 15751, 1, 440000)],
        [listing(101, 15751, 1, 420000), listing(102, 2589, 12, 120), listing(103, 15751, 1, 430000), listing(104, 15751, 1, 440000)],
        [listing(102, 2589, 12, 120), listing(103, 15751, 1, 430000)],
        [listing(102, 2589, 12, 120)],
    ]
    alerts = []
    for k, snap in enumerate(snaps):
        if k == 2:
            mine["104"]["state"] = "cancelled"          # cancelled at the auction house, sent by play mode
        cu.LIVE.write_text(json.dumps({"mine": mine, "costs": {"15751": 260000}}))
        pb.store_snapshot(db, HORDE, t0 + k * HOUR, snap + others)
        alerts += cu.track_my_auctions(db, HOUSES)
    states = {r[0]: r[5] for r in cu.my_auctions_for_app(db)}
    assert states == {101: "sold", 102: "listed", 103: "expired", 104: "cancelled", 105: "unmatched"}
    titles = [a[0] for a in alerts]
    assert "Sold 8: Linen Cloth" in titles
    assert "Sold: Pattern: Blue Suede Bracers" in titles and "Expired: Pattern: Blue Suede Bracers" in titles
    sold = next(a[1] for a in alerts if a[0] == "Sold: Pattern: Blue Suede Bracers")
    assert "Profit about 13g 90s" in sold                 # 42g less the 5% cut, less the 26g paid
    assert not any("Cancelled" in t for t in titles)


def test_undercut_advice(cloud_root, db):
    db.execute("INSERT INTO item_names (item, name, checked, vendor) VALUES (9264, 'Elixir of Shadow Power', 0, 0)")
    db.commit()
    t0 = 1_800_000_000 // HOUR * HOUR
    cu.LIVE.write_text(json.dumps({"mine": {"1": {"item": 9264, "qty": 20, "kind": "Horde", "posted": t0 - 600,
                                                  "expires": t0 + 40 * HOUR}}}))
    others = [listing(500 + k, 9264, 20, 25000 + 400 * k) for k in range(10)]
    stats = {"Horde": {9264: {"sold_per_day": 60.0}}}
    alerts = []
    for k in range(2):
        pb.store_snapshot(db, HORDE, t0 + k * HOUR, others + [listing(1, 9264, 20, 30000)])
        alerts += cu.track_my_auctions(db, HOUSES, stats)
    row = cu.my_auctions_for_app(db)[0]
    assert row[10] == 200 and row[12] == 26199          # 200 cheaper; relist just under the 4th cheapest
    assert [a[0] for a in alerts].count("Undercut: Elixir of Shadow Power") == 1


def test_game_item_details_fill_gaps_but_keep_blizzards(cloud_root, db):
    db.execute("INSERT INTO item_info VALUES (8203, 4, 3, 'CHEST', 2, 44, 39)")
    db.execute("INSERT INTO item_names (item, name, checked, vendor) VALUES (754, '', 0, 0)")
    db.commit()
    cu.LIVE.write_text(json.dumps({"items": {
        "754": [2, 7, "WEAPON", 3, 26, 21, "Shortsword of Vengeance", "Weapon", "One-Handed Swords", 1503],
        "8203": [4, 1, "ROBE", 1, 1, 1, "Wrong", "Armor", "Cloth", 1]}}))
    cu.merge_game_items(db)
    assert db.execute("SELECT * FROM item_info WHERE item=754").fetchone() == (754, 2, 7, "WEAPON", 3, 26, 21)
    assert db.execute("SELECT * FROM item_info WHERE item=8203").fetchone() == (8203, 4, 3, "CHEST", 2, 44, 39)
    assert db.execute("SELECT name FROM item_names WHERE item=754").fetchone()[0] == "Shortsword of Vengeance"
