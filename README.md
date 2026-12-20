# Pattern Broker 0.9 – WoW Forever auction house helper

- **Phone app**: deals, rising and falling prices, item charts and your watchlist, on iPhone or Android.
- **Phone alerts**: a notification when a watched item drops under your target or a good deal appears.
- **Cloud updater**: GitHub downloads Blizzard's official prices every hour for free, so your PC can stay off.
- **In-game addon**: prices on tooltips (the core lines; hold **Shift** for the rest), a Deals window (`/pb deals`, the minimap button or the auction house tab),
  and your own sales from the mailbox. Tooltips show the newest lowest price at your faction's auction house and
  at Blackwater (with how old each is), units sold in the last hour at each (and what they were listed at), sold
  per day, and the flip if there is one.
- **Flips only**: the deals are now only flips between the two auction houses: buy where it's cheap, sell where
  enough sells at the higher price. Ranked by expected profit, which is capped at a day of proven sales there.
- **Your own full scans**: a full scan in game (Auctionator's Full Scan button or `/pb scan`) updates tooltips at
  once, and the phone app within a minute of `/reload` (with play mode running, step I).
- **Phone app**, four tabs:
  - **Now:** what to act on at a glance: how fresh each house's prices are (green, amber, red), what sold since
    you last looked, your auctions that need relisting, the best flips and the outliers.
  - **Flips:** Consumables, All flips and Outliers.
  - **Market:** Browse and Sales (per day and last hour at each house, side by side).
  - **Me:** Listed (your auctions) and Sold (recent sales, and your history by item and by day).
  Tap any item for Horde and Blackwater side by side: lowest, listed, average sale price over 24 hours and
  7 days, last sale, sold a day and last hour, with both houses on one price chart.
  Browse works like the auction house, by type and subtype (Armor › Leather…), slot, level range and rarity, with
  names coloured by rarity and sorting by price, level, name or sales. The cloud downloads the item details
  from Blizzard once every two weeks (about 18,000 items in a minute). Items Blizzard has no details for are
  under "Other".

Nothing ever buys or sells for you: every purchase is your own click in game.

---

## Part 1 – The addon (5 minutes)

1. Copy the `PatternBroker` folder into `World of Warcraft\_forever_\Interface\AddOns\`.
2. Start the game. On the character screen click **AddOns**, tick **Pattern Broker** (and **Load out of date AddOns** if it asks).
3. Log in and type `/pb` to see the commands.

## Part 2 – The cloud updater and phone app (about 20 minutes, easiest on a PC)

### A. Get a Blizzard API key
1. Go to https://develop.battle.net and sign in with your Battle.net account.
2. Open **API Access** → **Create Client**. Any name; redirect URL `http://localhost`. Save.
3. Keep the page open: you need the **Client ID** and **Client Secret** in step C.

### B. Make your GitHub repository
1. Create a free account at https://github.com.
2. Click **+** (top right) → **New repository**. Name it `pattern-broker`, choose **Public**, click **Create repository**.
   (Public is needed for free hourly runs and the free website. Your API secret stays hidden; only prices are public.)
3. On the new repository page click **uploading an existing file**.
4. Open the unzipped `pattern-broker` folder on your PC, select its contents (including the `.github`
   folder) and drag them onto the upload page. Click **Commit changes**.
   **Never upload `companion\config.ini`**: it holds your API secret, and the repository is public. Leave out
   `companion\pattern_broker_history.sqlite` too. If you have used the PC companion in this folder, upload from a
   freshly unzipped copy instead.
5. Check that the file `.github/workflows/update-prices.yml` is listed in your repository. If the `.github`
   folder didn't upload: **Add file → Create new file**, type `.github/workflows/update-prices.yml` as the name,
   paste in the contents of that file from the zip, and commit.

### C. Add your settings
In your repository go to **Settings → Secrets and variables → Actions**.

**Secrets** tab → **New repository secret**, add two:

| Name | Value |
| --- | --- |
| `BNET_CLIENT_ID` | your Client ID from step A |
| `BNET_CLIENT_SECRET` | your Client Secret from step A |

**Variables** tab → **New repository variable**:

| Name | Value |
| --- | --- |
| `NTFY_TOPIC` | a private alert name that's hard to guess, e.g. `stray-broker-k7m2q9` |
| `REGION` | `eu` (optional; `eu` is the default) |
| `ALERT_MIN_PROFIT_GOLD` | optional: only alert deals worth at least this much gold (default `5`) |

### D. Turn on the website
**Settings → Pages** → under **Source** choose **GitHub Actions**.

### E. First run and picking your auction house
1. Open the **Actions** tab. If GitHub asks, click **I understand my workflows, go ahead and enable them**.
2. Click **Update prices** → **Run workflow** → **Run workflow**. Wait 3–5 minutes until it shows a green tick.
3. On your phone open `https://YOUR-GITHUB-NAME.github.io/pattern-broker/`.
   It shows the 15 WoW Forever auction houses with how many listings each has.
4. Back in **Settings → Secrets and variables → Actions → Variables**, add `HOUSES` with your Horde house
   and (optionally) Blackwater, e.g. `Horde=114,Blackwater=117`. Pick the busiest Horde house, then compare a
   couple of prices with the game to make sure it's yours.
5. Run the workflow again (step 2). From now on it runs by itself every hour.

### F. Put the app on your phone
- **iPhone**: open the page in Safari → **Share** → **Add to Home Screen**.
- **Android**: open the page in Chrome → **⋮ menu** → **Add to home screen** (or **Install app**).

### G. Phone alerts
1. Install the free **ntfy** app (App Store or Google Play).
2. Tap **+** and subscribe to the same topic name you used for `NTFY_TOPIC`.
3. To watch items, edit `watchlist.json` in your repository (open it, click the pencil icon), for example:

   ```json
   [
     {"item": 4304, "house": "Horde", "below_gold": 0.04},
     {"item": 8170, "house": "Horde", "below_gold": 0.06}
   ]
   ```

   `item` is the number in the item's Wowhead Forever link; `below_gold` is your target in gold
   (0.04 = 4 silver). You'll get one alert per item per day when the lowest price drops under it.

### H. Get the prices into the game
1. Open `pc\update_prices.bat` in Notepad. Set `SITE` to your page address and check `ADDON` points at your
   addon folder. Save.
2. Double-click it before you play (or put a shortcut in `shell:startup` to run it when Windows starts).
3. If WoW is already open, type `/reload`.

### I. While you play: track your own sales (optional, needs Python)
The addon tracks your purchases and sales by itself. To have them also count in the track record and the
deals' confidence (the cloud can't see your PC), run the companion in **play mode** while you play:

1. In the `companion` folder copy `config.example.ini` to `config.ini`. Under `[cloud]` set
   `repo = YOUR-GITHUB-NAME/pattern-broker`, and check `addon_folder` under `[paths]`. No Blizzard key needed.
2. To send your full scans to the phone app, make a GitHub token: open
   https://github.com/settings/personal-access-tokens/new, give it any name and an expiry (up to a year),
   under **Repository access** choose **Only select repositories** → `pattern-broker`, under **Permissions →
   Repository permissions** set **Contents** to **Read and write**, and click **Generate token**. Copy it into
   `config.ini` as `token = ...` under `[cloud]`. Keep it secret and never upload `config.ini`.
3. Double-click `companion\play_companion.bat` when you start playing. Every 5 minutes it checks for the cloud's
   newest prices and, when they've changed, copies the cloud's finished addon file (about 1.5 MB) into the
   addon. Type `/reload` to see it. Use it instead of
   `update_prices.bat`.
4. Do a full scan at the auction house (Auctionator's **Full Scan**, or `/pb scan`), then `/reload`. Within
   15 seconds play mode sends it to the phone app, which shows "Your scan … ago" at the top and uses your
   prices until the next hourly update is newer. The app checks every 2 minutes while it is open.
5. Close its window when you stop playing. The cloud keeps collecting prices with your PC off.

The game only writes addon data to disk on `/reload` or log out, so a scan reaches the phone after a `/reload`.
Your scan updates prices and units listed only; sales per day and the history stay built from the hourly
snapshots, which list every auction.

Play mode no longer downloads the cloud's full history (about 55 MB each time it changed): the cloud already
works out the deals. If you have an old `companion\cloud_history.sqlite`, nothing uses it any more and you can
delete it. Your old PC history is left as it was.

The addon keeps only a short history of its own (3 days of points, then one summary a day for 14 days, and at
most one full-scan point per item a day), so the saved file stays small. The long history lives in the cloud.

### Already ran the PC companion? Send its history to the cloud (once)
So the cloud doesn't start from zero: with `[cloud]` repo and token set in `config.ini`, run
`python pattern_broker_companion.py seed` in the `companion` folder. It sends the prices and sales your PC
collected for the cloud's auction houses (never your trades: the repository is public). The cloud's next run
merges it and removes the copy. Hours the cloud already has keep the cloud's data.

### Items Blizzard's database doesn't know
Blizzard's web database is missing thousands of WoW Forever items (no name, type or slot), so they can't be
browsed by type in the app. The addon notes each item's details from the game when you scan or search at the
auction house, play mode sends them with your scan, and the cloud fills the gaps on its next run (Blizzard's
own details are kept where it has them). One full scan covers almost everything listed.

### Phone alerts when your auctions sell
With play mode running, the addon notes your own auctions at the auction house (by their auction number) and
play mode sends them with your scan after `/reload`. Every hour the cloud checks them against Blizzard's data:
gone before its time is up = bought, and your phone gets an ntfy alert ("Sold: …", or "Sold 8: …" when part of a
stack goes); gone at its end time = expired. Cancelling at the auction house is noted, so it isn't reported as a
sale (cancel elsewhere and play mode won't know). The app's **Me › Listed** lists them. Alerts come up to about an
hour after the sale, when Blizzard publishes the next snapshot; the "Auction successful" mail stays the proof.
Your auctions are in the public repository's data, like the prices.

**Undercut check:** for each auction of yours that is up, the cloud counts the units listed cheaper than yours at
that house and compares them with how many sell there a day. When more are ahead of yours than sell in a day,
**Me › Listed** (and the Now screen) says **Relist**, with a price that leaves at most a day's sales ahead of you, and your phone gets one
alert for it (cancelling loses the deposit, so check it's worth it).

### Always the newest prices in game
WoW only reads addon data at login or `/reload`, so the addon can't pull new prices by itself. To keep them as
fresh as Blizzard publishes them (hourly):
- **Play mode starts with Windows:** double-click `pc\play_mode_autostart.bat` once. Play mode then runs minimised
  and keeps the newest prices on disk (`pc\play_mode_autostart.bat remove` undoes it).
- **The addon says when newer prices are ready:** once the loaded prices are over an hour old, opening the auction
  house asks "Load latest prices?" (once an hour), and the Deals window shows a **Load latest prices** button.
  At login, prices over 2 hours old get a chat note.
- **Your own `/pb scan` is the freshest:** it updates tooltips and that house's deals straight away.

### Outliers
Unusual moments, worked out by the cloud every hour at each auction house:
- **Empty house:** none listed, though it usually sells 100 or more a day there. Whoever lists first sets the price;
  the other house's lowest says where to buy it.
- **Unusually high:** the lowest is 1.5x or more what it really sold for over the last 7 days. Sell yours (a price
  to list at: just under the lowest, at most twice the usual), don't buy.
- **Unusually low:** the lowest is 60% or less of it: a buy chance.

Only items selling 10+ a day (consumables 150+) with 10+ hours of recorded sale prices count. They're in the
Deals window's **Outliers** view, on tooltips, under **Flips > Outliers** on the phone, and as phone alerts (empty
houses, and high prices for items you've bought before).

**Consumables** (and ammunition) selling under **150 a day** at the house you'd sell at are left out of every
trade list: the Consumables list, the flips, and the flips your own scan works out.

### Your sales history
The Deals window's **My trades** has three views (buttons at the top): **Each trade**, **By item** and **By day**.
- **By item:** bought, average buy price, sold, average sell price after the cut, gold received, profit, units still
  held, and the return on what the sold ones cost. Click a row for days to sell, how many came back and what the
  unsold ones are worth at today's lowest price.
- **By day:** spent, received, profit, sales, purchases, auctions that came back, and a running total. Click a day
  for every sale and purchase on it.
- The line at the bottom: total profit, return, the last 7 days, days to sell, sold against came back, and unsold
  stock at cost and at today's price.
- `/pb days` and `/pb items` print the same in chat.

**On the phone** (Me › Sold: Recent sales / By item / By day, with a profit-per-day chart): set `passphrase =` under
`[cloud]` in `companion\config.ini`. Play mode then sends the same figures sealed with it (the site is public, so
nobody can read them without the passphrase); the phone asks for it once and keeps it on the phone. Without a
passphrase the history stays on your PC.

Everything is read from your trades (purchases) and your "Auction successful" mail (sales, exact gold after the
cut), so open your mailbox to bring sales in. Things you never bought (farmed or crafted) count in full as profit.
Nothing in your saved data is changed.

### Updating later
Double-click `pc\install_update.bat`. It downloads the newest version from GitHub, installs the addon and
updates the companion, keeping your settings, prices and history. Close WoW first, or `/reload` afterwards.

---

## How long until it's useful?

| After | You get |
| --- | --- |
| 1 hour | Current prices on the phone and in tooltips |
| 6 watched hours | Sell-rate estimates |
| 3 days, with 6 watched hours | Deals (strict at first; confidence grows with history) |
| 3–14 days | Rising and falling items |
| A weekend with weekdays on both sides | Weekend view: which items are dearer or cheaper at the weekend |
| 14 days or more | Best day to buy and sell each item (needs two nearly full days of each weekday) |

An hour is "watched" when there is a snapshot both before and after it. Hours when the PC is off aren't watched:
the prices are simply missing, and sales in those hours count as none.

## Good to know

- Blizzard hasn't officially documented the WoW Forever auction API yet. This uses the paths the developer
  community found working since 6 November 2026; if Blizzard changes them, the updater will need a fix.
- GitHub's hourly runs can start a few minutes late when GitHub is busy.
- GitHub pauses scheduled runs in a repository with no activity for 60 days. The updater saves data every
  hour, which should count as activity, but if updates stop, open **Actions** and re-enable the workflow.
- "Sells per day" is an estimate from listings that vanish between hourly snapshots. Listings that may have
  expired, that had cheaper ones left behind, or that were reposted are left out, but some cancelled auctions
  still count, and unwatched hours are missed.
- Deals are short dips only: at least 30% under a cautious resale price, not steadily falling, not often that
  cheap, and no more cheap stock than sells in about 2 days. Random-suffix gear ("of the Monkey") is left out.
- Your own sales come from the mailbox. Amounts are what the mail says, but the sale time of some stackable items
  isn't known, and mail you take before the addon sees it isn't logged. `/pb sales` shows those times as "seen".
- WoW Forever has no realm names, so prices are kept per server number from your character's ID.
- Blackwater (the goblin-town auction house) takes 15% of a sale instead of 5%; deal profits allow for that.

## Weekend vs weekdays

`/pb weekend` (or the Weekend button in the Deals window) shows how prices, units listed and sales change at the
weekend; item tooltips show it too. On the PC, `python pattern_broker_companion.py weekend` prints a report.

- The weekend is Saturday and Sunday in EU server time (Central European Time), whatever your PC's clock says.
- Each weekend is compared with the weekdays just before and after it, and only at the same hours of the day,
  so a price that is rising or falling anyway, or a PC that runs at different hours on weekdays, doesn't skew it.
- Only steady items with at least 20 units listed are compared; random-suffix gear is left out.
- Until a weekend has weekdays on both sides, only an overall figure is shown, marked as an early look. An item
  with "every" in the Weekends column went the same way on every weekend seen; one weekend is not a pattern.
- Sales are compared only from hours the companion watched, so leave it running at the weekend.

## The deal finder

**Now set to flips only** (`FLIP_ONLY = True` in `companion/pattern_broker_companion.py`): only "Sell at
Blackwater / Horde" is suggested. A flip needs 10 hours of prices and recorded sale prices at the other house
showing that units sell there at the resale price or more. The other reasons below are switched off; set
`FLIP_ONLY = False` to bring them back.

**Volume rules** (settings at the top of the volume section in `companion/pattern_broker_companion.py`):
- Deals under **20s** profit are left out.
- **Cheap, slow items are left out**: fewer than 10 a day sold at the price where you sell, and reselling for
  under 2g.
- **Except gear bargains**: armour and weapons reselling for 5g or more, bought at 60% of that or less, always stay.
- **High volume** (100+ a day sold at the price) and **Very high volume** (1,000+ a day) get a badge in the phone
  app, a coloured reason in the addon (gold and green) and a line in the item tooltip.
- Deals are ranked by profit × confidence, × 1.25 for high volume and × 1.5 for very high volume.

The Deals list weighs everything below for every item and lists the best buying chances. The **Why** column gives
the main reason ("+2" means two more agree); **click a row** for all the reasons, warnings and your own sales.

| Why | What it means |
| --- | --- |
| Vendor | A merchant pays more than it's listed for: buy and sell it to any merchant. |
| Dip | A short dip: at least 30% under its usual price, not simply falling. |
| Sell at Blackwater / Horde | Clearly cheaper here than at the other auction house, after that house's cut (1 day of its sales at most). |
| Floor flip | Buy what's listed well under a price floor and relist just under the floor. |
| Buy the floor | A small floor with little above it that sells out within 2 days: buy it and relist at the next price. |
| Supply falling | Fewer new listings than before while sales hold up, or stock at half its usual level: the price usually rises. |
| Time of day | Usually cheaper at this hour (server time); sell it at the dearer hour. |
| Weekend rise | Usually dearer at the weekend: buy on a weekday, sell on Saturday or Sunday. |
| Levelling demand | Items for its level band take a growing share of all sales as players level up, and it sells faster. |
| Craft | Materials bought now cost clearly less than the item sells for (your professions only). |

- **New listings** are counted every hour (units put up since the last snapshot), compared with the days before,
  and at the weekend against weekdays. More stock arriving than usual is a warning and lowers the confidence.
- **Professions:** the addon reads your character's professions, and the recipes you know when you open a
  profession window. "Craft (check)" means open that window once; "Craft (learn it)" means you have the
  profession but not the recipe. All about 2,300 recipes come from Blizzard, downloaded every two weeks; materials
  sold by merchants (threads, vials, flux, salt, dyes) count at their merchant price when that is cheaper.
- **Players levelling:** Blizzard doesn't publish player numbers (new players or players online), so the auction
  house is the measure: each level band's share of all sales over the last 3 days against the 11 days before.
  `/pb status` shows it.
- Never more than about 2 days of sales is suggested, and the slower signals (supply, time of day, weekend,
  levelling) are only used for steady items with at least 20 listed and have lower confidence: they wait for a rise.
- `python pattern_broker_companion.py items` looks up every item and recipe at once (it otherwise happens
  gradually, up to 1,500 items an hour).

## Learning from results

Every suggestion is written down and checked once its time is up: 2 days (1 for time of day, 3 for supply
falling, 4 for levelling demand, until Sunday night for weekend rise). It **came true** if, where it would be sold,
the lowest price stayed at the resale price for at least two hourly snapshots while at least half as many sold as
it said to buy. Otherwise the profit counts at the price the item mostly had instead, and at most half of it.

- Each reason builds a track record per auction house, and per item. A new suggestion's confidence becomes how
  often similar ones came true: reasons that work rise up the list, ones that don't sink. The **Why** panel says
  so, e.g. "Sell at Horde suggestions at Blackwater reached their price 130 of 162 times".
- Early results are blended with the app's own estimate (about 8 results before the record outweighs it), and a
  result 2 weeks old counts half, because the market changes as the game ages.
- On first start, the companion replays the saved history (every 6 hours, as if it were then) for a head start.
  Past listings aren't kept, so those use the lowest price only (no floors) and count half.
  `python pattern_broker_companion.py learn` replays it again.
- If the PC was off for most of a suggestion's time, it is left out ("not enough data").
- `/pb record` in game, or `python pattern_broker_companion.py record` on the PC, shows the track record.
- Your own trades count too (see below), each as much as 3 automatic checks. Your purchases can change the
  market, so a strong record is still no guarantee.

## Your trades

When you buy at the auction house, the addon tracks the purchase until it sells. It sees purchases made through
Auctionator too, and "Auction won" mail is the backup. A purchase of something on the deals list is tied to that
deal: its reason, resale price, expected profit and where to sell it (e.g. Blackwater).

- **My trades** (a button in the Deals window) lists each trade: bought, paid each, sold, got each after the
  cut, profit so far and status. Click a row for the details: listings, deposits, sales and the expected profit.
- Listings are noted with their deposit. Sales come from "Auction successful" mail (open your mailbox), matched
  to your oldest units of that item first. Expired or cancelled listings lose their deposit.
- Bought something the addon didn't notice? **Right-click the deal** and type how many (`20`), or how many and
  the price in gold each (`20@1.05`). Right-click a trade to stop tracking it.
- `/pb trades` gives the totals per reason. Shift-click a row at the auction house to search for it in the
  Buy tab.
- The PC companion reads your trades from the addon's saved data, which WoW writes when you `/reload` or log
  out. The cloud version can't see them: run the companion in play mode while you play (Part 2, step I).

## Trips to the other auction house

A "Sell at Blackwater" (or "Sell at Horde") deal checks the volume there: how many sell a day, whether sales
held up in the last day, how many are listed there at or under your price, and (from 0.9 on, once 12 watched
hours have it) how many sold at your price or above. It never suggests more than one day of those sales, or
half of what's listed there, and the ones already listed there at or under your price count as ahead of
yours: everything has to sell within 2 days, or the trip isn't suggested. A good track record never raises
the confidence of a trip whose sales have slowed. If your units would sell within 12 hours it says **(quick)** in the Why column;
slow ones lose confidence. Sales are only seen in hours the companion watched, so leave it running.

## Consumable flips

The app opens on **Consumables**: every consumable (potions, elixirs, food, scrolls, bombs...) and ammunition
flip between your faction's auction house and Blackwater, both ways, ranked by **profit a day**: the price gap
after the cut times the units a day that sell at the other house at that price.

- **Buy:** the cheapest listings here, only while at least 5% is left after the cut.
- **Sell for:** its lowest there now, no higher than its usual price.
- **Units:** at most a day of its sales there, half of what's listed there, and room behind what's already
  listed there at your price. When it's sold out there, half a day of sales.
- **Gap:** what you keep there after the cut, against what you pay. **Sold/day** is green at 1,000+ and gold
  at 100+.

In game it's the first tab of the Deals window. Use the house buttons to see what to buy at each house. In
the phone app it's the Flips tab; tap **All flips** for everything else.

## When to list

Some items run thin at the same time most days. Thorium Headed Arrows at Blackwater, for example, are often
nearly gone in the early morning, then a flood of new listings arrives in the afternoon and the price drops. From
14 days of hourly snapshots, the app finds, per item and auction house:

- the 3 hours with the fewest listed, and the usual lowest price then;
- the 3 hours when it's cheapest;
- how many days it ran out or nearly (under a tenth of the usual number listed);
- the 3 hours when the most new listings arrive.

It's only shown when the item sells at least 2 a day, has been seen on 5 or more days, the thin hours have at most
60% of the usual listings, and the lowest price then is at least 8% above the cheapest hours. It shows:

- in the addon, on the item's tooltip and below a deal's reasons;
- in the phone app, on flips, on your own auctions and in the item details.

Times are on your own PC's or phone's clock. The idea: list in the thin hours, at the higher price, but only as
many as sell before the flood. Keep the rest for later.

**Sold out.** When none are listed at a house at the latest snapshot, but it was seen in the last 3 days and sells
at least 2 a day, the app still knows it: the tooltip says "none listed", with its last and usual price, and the
when-to-list advice stays. A trip to that house is still suggested, priced at its usual price (no higher than the
last 3 days' average), for half a day of its sales, since others relist before long. Its reason starts "None
listed at Blackwater right now: yours would set the price."

## Price floors

`/pb floors` (or the Floors button in the Deals window) lists items with a price floor: a price where far more units
are listed than just above it, e.g. 3,000 at 9s 99c with a few dozen cheaper and little more until 20s. Tooltips
show it too. On the PC, `python pattern_broker_companion.py floors` prints a report.

- **Floor**: the price (within 1%) with the most units. It needs at least 50 units and a quarter of everything
  listed, more than all the cheaper units together, and no more than half as much again within 20% above it.
- **Then / Jump**: the next price where real stock sits (5% of the floor's units). If the floor is bought out,
  that becomes the lowest price.
- **Clears in**: how long today's sales would take to use up the floor and everything cheaper. A short time with
  a big jump behind it is shown in yellow: the price could rise soon, unless sellers keep restocking.
- **Flip**: buy what is listed at least 5% under the floor and relist 1c under it. It's only shown when the floor
  is not above the usual price and those units sell in about 2 days. Someone can still undercut you.
- It uses the latest hourly data only, so a floor can be gone by the time you look.

## Prefer to run it on your PC instead?
The `companion` folder is the PC-only version from 0.1: see the comments at the top of
`companion/pattern_broker_companion.py` and `companion/config.example.ini`.
