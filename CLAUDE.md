# Pattern Broker: rules for working on this repository

Read this before changing anything. More than one Claude session works on this code, so these rules keep the
app consistent.

## What the app is for
A WoW Forever auction house helper for one player, Steve. Its purpose: **the newest prices on both auction houses
(Horde and Blackwater), always**, and the trades that are least speculative: flips between the two houses,
backed by proof that enough really sells at the higher price. Every feature should serve that. When a price is
shown, say how old it is. Nothing ever buys or sells for the player.

## How it fits together
- `cloud/cloud_update.py` runs on GitHub Actions (`.github/workflows/update-prices.yml`), started every 30
  minutes by cron-job.org. It downloads Blizzard's hourly snapshot, works out sales and deals with
  `companion/pattern_broker_companion.py` (the engine), and publishes:
  - the phone app (`site/index.html` and `data.json`) and the addon's price file, on GitHub Pages;
  - the price history on the `data` branch: xz, in parts under 45 MB, because GitHub refuses files over 100 MB.
- **Play mode** (`companion/play_companion.bat`) runs on the player's PC. It downloads the addon's price file and
  sends the `live` branch's `live.json`: scans, game item details, auctions, average purchase prices, and the
  sales history **sealed** with the player's passphrase.
- **The addon** (`PatternBroker/*.lua`, Lua 5.1) shows tooltips and the Deals window, records trades and mail,
  and works out flips from the player's own full scan.
- **The phone app** (`site/index.html`, one file, no build step) reads `data.json` and `live.json`.

## Rules
- **The player's data is precious.** Never write to the game's saved data (`WTF/.../SavedVariables`) from the
  companion: it only reads. Never delete trades or the mailbox log. Migrations must keep everything; test them on
  a copy of real data.
- **The site and repository are public.** Nothing personal goes there unsealed: trades and sales history only
  through `seal()`. Auctions and average purchase prices are public by the player's choice.
- **The companion uses the Python standard library only.** The player runs it on Windows without installing
  packages.
- **The game only reads addon data at login or `/reload`.** Freshness in game comes from play mode, the reload
  prompt and the player's own scans; don't promise live prices without them.
- **Deal rules live in named constants** in the engine: `FLIP_*`, `MIN_FLIP_PROFIT`,
  `CONSUMABLE_MIN_PER_DAY` (150), `EMPTY_MIN_PER_DAY` (100), `SPIKE_RATIO`, `LOW_RATIO`, and so on. Change the
  constant, not copies of the number. The addon's scan flips (`Deals.lua`, `scanFlips`) follow the same rules:
  keep them in step.
- **The phone's history must match the addon's.** `read_history` (Python) and `ns.TradeItems` / `ns.TradeDays`
  (Lua) work out the same figures. Change both, and keep the shared test example passing.
- **Bump the version** in `PatternBroker/PatternBroker.toc` (`## Version:`) with every change that reaches the
  player. Play mode tells the player when theirs is older.
- **Run every check before pushing:** `bash tests/run_all.sh`. It covers the addon in Lua 5.1, the engine,
  cloud and companion with pytest, and the phone app in Chromium. GitHub runs the same on every pull request.
  Add a test with each feature.
- **Write for the player.** He reads on his phone. In the app, the README and pull requests, use plain words,
  no jargon, and say what he needs to do.
- **One pull request per change,** starting from the latest `main`. Another session may have merged since.
