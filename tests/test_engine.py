"""The price engine: sales from snapshots, flips between the houses, sale prices, the addon's data file."""
import pattern_broker_companion as pb
from conftest import HOUSES, HORDE, BLACKWATER, HOUR, Listings


def test_sales_are_counted_from_listings_that_disappear(flip_history):
    db, now = flip_history
    houses, _ = pb.build(db, HOUSES, now=now)
    linen_bw = houses["Blackwater"]["items"][2589]
    assert linen_bw["sold_hour"] == 12                  # last hour's 12 single ones were all bought
    assert linen_bw["sold_per_day"] > 100
    assert houses["Horde"]["items"][2589]["sold_hour"] == 0     # the same 30 stacks sit there all along


def test_reposts_are_not_sales(db):
    """Listings replaced by near-identical new ones each hour are sellers reposting, not sales."""
    make = Listings()
    now = 1_800_000_000 // HOUR * HOUR
    for k in range(8):
        pb.store_snapshot(db, BLACKWATER, now - (7 - k) * HOUR, make.fresh(2589, 1, 9000, 12))
    houses, _ = pb.build(db, [("Blackwater", BLACKWATER)], now=now)
    assert houses["Blackwater"]["items"][2589]["sold_hour"] == 0


def test_flip_found_between_the_houses(flip_history):
    db, now = flip_history
    _, deals = pb.build(db, HOUSES, now=now)
    flips = {d[0]: d for d in deals["Horde"]}
    assert 2589 in flips, deals
    d = flips[2589]
    assert d[6].startswith("Sell at Blackwater")
    assert d[1] == 5000 and d[2] >= 9000                 # buy at 50s, sell for 90s or more
    assert d[4] >= pb.MIN_FLIP_PROFIT
    assert d[8] == "Blackwater" and d[9] >= 1           # the house to sell at, and units a day sold there


def test_no_flip_when_both_houses_charge_the_same(flip_history):
    db, now = flip_history
    _, deals = pb.build(db, HOUSES, now=now)
    assert all(d[0] != 4304 for rows in deals.values() for d in rows)


def test_sale_prices_average_and_last(flip_history):
    db, now = flip_history
    houses, _ = pb.build(db, HOUSES, now=now)
    s = houses["Blackwater"]["items"][2589]
    assert 9000 <= s["sale24"] <= 9600 and 9000 <= s["sale7d"] <= 9600
    assert s["last_sale"] in (9000, 9600) and s["last_sale_ts"] == now


def test_sale_prices_estimated_for_hours_without_them():
    """Hours from before sale prices were recorded are valued at the market price of the hour before."""
    hourly = [(0, 100, 110, 50, 0, None, None), (HOUR, 100, 120, 40, 10, None, None),
              (2 * HOUR, 100, 130, 30, 5, None, 700)]
    priced = pb.priced_sales(hourly, hourly[1:])
    assert priced == [(HOUR, 10, 10 * 110), (2 * HOUR, 5, 700)]


def test_addon_data_file_has_prices_and_flips(flip_history, tmp_path):
    db, now = flip_history
    houses, deals = pb.build(db, HOUSES, now=now)
    out = tmp_path / "PatternBroker_Data.lua"
    pb.write_lua(out, houses, deals, {2589: "Linen Cloth"})
    text = out.read_text(encoding="utf-8")
    assert text.startswith("-- Written by Pattern Broker")
    assert "PatternBroker_Official" in text and '"Linen Cloth"' in text
    assert '"Blackwater"' in text and "[2589]" in text


def test_lua_table_reads_saved_variables():
    text = 'X = {\n["a"] = {\n1, -- [1]\n"two", -- [2]\n},\n["b"] = true,\n[3] = -4.5,\n}'
    value, _ = pb.lua_table(text, text.index("{"))
    assert value == {"a": {1: 1, 2: "two"}, "b": True, 3: -4.5}


def test_outliers_empty_high_and_low(db):
    """An item none listed at Blackwater though it sold 100+ a day there; one listed far above and one far below
    what it really sold for. A slow consumable is left out of the trade lists."""
    make = Listings()
    now = 1_800_000_000 // HOUR * HOUR
    for k in range(30):
        ts = now - (29 - k) * HOUR
        last = k == 29
        bw = [] if last else make.fresh(2589, 1, 900 if k % 2 else 960, 12)          # sells ~12 an hour, then none
        horde = Listings.fixed(5_000_000, 2589, 20, 500, 10)
        # 4306: sells at ~1000 all along; in the last hour only dear ones are left (high)
        horde += make.fresh(4306, 1, 1000 if k % 2 else 1040, 8) if not last else Listings.fixed(6_000_000, 4306, 1, 2500, 5)
        # 4338: sells at ~1000; in the last hour a cheap stack appears (low)
        horde += make.fresh(4338, 1, 1000 if k % 2 else 1040, 8) + (Listings.fixed(7_000_000, 4338, 10, 400, 1) if last else [])
        pb.store_snapshot(db, HORDE, ts, horde)
        pb.store_snapshot(db, BLACKWATER, ts, bw)
    houses, _ = pb.build(db, HOUSES, now=now)
    bw_out = {r[1]: r for r in houses["Blackwater"]["outliers"]}
    assert bw_out[2589][0] == "empty" and bw_out[2589][7] == "Horde" and bw_out[2589][8] == 500
    horde_out = {r[1]: r for r in houses["Horde"]["outliers"]}
    assert horde_out[4306][0] == "high" and horde_out[4306][10] < 2500        # list just under, at most 2x usual
    assert horde_out[4338][0] == "low" and horde_out[4338][6] == 10


def test_slow_consumables_left_out():
    assert pb.slow_consumable(0, {"sold_per_day": 149})
    assert not pb.slow_consumable(0, {"sold_per_day": 150})
    assert pb.slow_consumable(6, None)                     # ammunition counts as a consumable here
    assert not pb.slow_consumable(7, {"sold_per_day": 1})  # trade goods: the rule doesn't apply
