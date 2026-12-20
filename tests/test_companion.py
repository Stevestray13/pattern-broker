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
