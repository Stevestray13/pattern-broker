"""The PC companion: what it reads from the game's saved data (read only) and sends on."""
import json

import pattern_broker_companion as pb


def test_reads_scans_items_auctions_and_costs(wow_folder):
    assert pb.read_scans(wow_folder) == {"Horde": {"t": 1795870060, "items": {2589: [550, 550, 40]}}}
    items = pb.read_game_items(wow_folder)
    assert items[754][:7] == [2, 7, "WEAPON", 3, 26, 21, "Shortsword of Vengeance"]
    mine = pb.read_my_auctions(wow_folder)
    assert mine["343003548"]["item"] == 13445 and mine["343003548"]["kind"] == "Blackwater"
    assert pb.read_trade_costs(wow_folder) == {"15751": 260000}        # (50g + 28g) / 3


def test_saved_data_is_never_written(wow_folder, monkeypatch):
    saved = next(iter(pb.saved_variables(wow_folder)))
    before = saved.read_bytes()
    sent = {}
    monkeypatch.setattr(pb, "upload_branch", lambda repo, token, branch, name, payload, msg: sent.update(payload=payload))
    state = pb.send_scans(wow_folder, "owner/repo", [("Horde", 114), ("Blackwater", 117)], {})
    assert saved.read_bytes() == before
    payload = json.loads(sent["payload"])
    assert set(payload) >= {"houses", "items", "mine", "costs"}
    # nothing new: nothing sent again
    sent.clear()
    assert pb.send_scans(wow_folder, "owner/repo", [("Horde", 114)], state) == state and not sent


HISTORY_SAVED = """PatternBrokerDB = {
["trades"] = {
{ ["id"] = 1, ["item"] = 15751, ["name"] = "Pattern: Blue Suede Bracers", ["qty"] = 2, ["cost"] = 500000, ["sold"] = 1,
  ["got"] = 399000, ["t"] = %(d1)d, ["lastSale"] = %(d2)d, },
{ ["id"] = 2, ["item"] = 13445, ["name"] = "Elixir of Greater Defense", ["qty"] = 20, ["cost"] = 12000, ["sold"] = 10,
  ["got"] = 142500, ["t"] = %(d2)d, ["lastSale"] = %(d3)d, },
},
["sales"] = {
{ ["kind"] = "sold", ["t"] = %(d2)d, ["item"] = "Pattern: Blue Suede Bracers", ["id"] = 15751, ["qty"] = 1, ["amount"] = 420000, ["cut"] = 21000, },
{ ["kind"] = "sold", ["t"] = %(d3)d, ["item"] = "Elixir of Greater Defense", ["id"] = 13445, ["qty"] = 10, ["amount"] = 150000, ["cut"] = 7500, },
{ ["kind"] = "sold", ["t"] = %(d3)d, ["item"] = "Linen Cloth", ["qty"] = 20, ["amount"] = 20000, ["cut"] = 1000, },
{ ["kind"] = "expired", ["t"] = %(d3)d, ["item"] = "Elixir of Greater Defense", ["id"] = 13445, ["qty"] = 1, },
},
["names"] = { ["Linen Cloth"] = 2589, },
}
"""


def test_sales_history_matches_the_addon(wow_folder):
    """The same example as the addon's test (tests/lua/test_addon.lua): the phone must show the same figures."""
    now, day = 1_800_000_000, 86400
    saved = next(iter(pb.saved_variables(wow_folder)))
    saved.write_text(HISTORY_SAVED % {"d1": now - 3 * day, "d2": now - 2 * day, "d3": now - day}, encoding="utf-8")
    h = pb.read_history(wow_folder)
    items = {r[0]: r for r in h["items"]}
    #                 item   name                           bought spent  sold received profit held heldCost exp days
    assert items[15751] == [15751, "Pattern: Blue Suede Bracers", 2, 500000, 1, 399000, 149000, 1, 250000, 0, 1.0]
    assert items[13445][2:10] == [20, 12000, 10, 142500, 136500, 10, 6000, 1]
    assert items[2589][2:7] == [0, 0, 20, 19000, 19000]           # farmed: named through the addon's name list
    days = h["days"]
    assert [d[1:] for d in days] == [[0, 161500, 155500, 2, 0, 1, 304500],
                                     [12000, 399000, 149000, 1, 1, 0, 149000],
                                     [500000, 0, 0, 0, 1, 0, 0]]


def test_sealed_with_the_passphrase():
    box = pb.seal({"days": [["2026-12-19", 1, 2, 3]]}, "correct horse battery staple")
    text = json.dumps(box)
    assert "2026-12-19" not in text                      # nothing readable without the passphrase
    assert pb.unseal(box, "correct horse battery staple") == {"days": [["2026-12-19", 1, 2, 3]]}
    import pytest
    with pytest.raises(ValueError):
        pb.unseal(box, "wrong passphrase")
    changed = dict(box, data=box["data"][:-4] + ("AAAA" if box["data"][-4:] != "AAAA" else "BBBB"))
    with pytest.raises(ValueError):
        pb.unseal(changed, "correct horse battery staple")


def test_history_sent_only_with_a_passphrase(wow_folder, monkeypatch):
    sent = {}
    monkeypatch.setattr(pb, "upload_branch", lambda repo, token, branch, name, payload, msg: sent.update(payload=payload))
    pb.send_scans(wow_folder, "owner/repo", [("Horde", 114)], {})
    assert json.loads(sent["payload"])["personal"] is None
    wow_folder.set("cloud", "passphrase", "a long passphrase")
    pb.send_scans(wow_folder, "owner/repo", [("Horde", 114)], {})
    box = json.loads(sent["payload"])["personal"]
    assert set(pb.unseal(box, "a long passphrase")) == {"generated", "items", "days"}


def test_phone_opens_what_the_pc_sealed(tmp_path):
    """The phone app's unseal() (site/index.html, run in Node's WebCrypto) opens the PC's seal(), and refuses a
    wrong passphrase."""
    import shutil
    import subprocess
    import pytest
    if not shutil.which("node"):
        pytest.skip("Node isn't installed")
    data = {"items": [[15751, "Pattern: Blue Suede Bracers", 2, 500000]], "days": [["2026-12-19", 0, 161500, 155500]],
            "note": "x" * 1000}                     # longer than one keystream block
    box = tmp_path / "box.json"
    box.write_text(json.dumps(pb.seal(data, "a long passphrase")))
    run = lambda pw: subprocess.run(["node", "tests/app/unseal.js", str(box), pw], capture_output=True, text=True,
                                    cwd=pb.HERE.parent).stdout.strip()
    assert json.loads(run("a long passphrase")) == data
    assert run("not it").startswith("ERROR wrong passphrase")


def test_version_numbers_compare_as_numbers():
    assert pb.toc_version("## Interface: 16001\n## Version: 0.10.0\n") == (0, 10, 0)
    assert pb.toc_version("## Version: 0.9.0") < pb.toc_version("## Version: 0.10.0")
    assert pb.toc_version("no version here") == ()
