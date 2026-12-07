# Time is Money, Friend

An auction house addon for World of Warcraft 1.12 (Turtle WoW / OctoWow), based on
[aux](https://github.com/shirsig/aux-addon-vanilla) by shirsig and its Turtle WoW
version. All credit for aux itself goes to its authors (their documentation is in
`README_aux.md`); this is a personal fork with extra features.

Command: **`/timf`** (all of aux's usual options).

## Install

Install it like any addon from GitHub: the folder must be called `TimeIsMoneyFriend`
inside `Interface\AddOns` (an addon installer that takes the GitHub link does this for
you). With **Code → Download ZIP**, GitHub names the folder `TimeIsMoneyFriend-main`:
rename it to `TimeIsMoneyFriend`.

**Do not run it together with aux** – both use the same internal names and saved data,
so disable aux first. To keep your aux price history and settings, copy
`WTF\Account\<account>\SavedVariables\aux-addon.lua` to `TimeIsMoneyFriend.lua` in the
same folder (with the game closed).

## What is different from aux

**Ledger tab** – daily bars of AH spending, deposits lost on unsold auctions, AH sales,
trade income and trade payments (gold handed over in player trades), vendor sales and
vendor spending (repairs, reagents) and items bought, each with a colour toggle, 7/14/30/90
day ranges and a net total. **`/timf ledger`** opens the Ledger and Trades tabs anywhere,
away from the auction house (type it again to close).

**Accounts in the Ledger** – each WoW account keeps its own ledger. With every WoW
window closed, run `tools\SyncLedger.bat` (copy both files from `tools` into your WoW
folder first): it copies each account's ledger into the others, so the **Accounts** button
on the Ledger tab can show any mix of your accounts. Each file is backed up first.

**Scans** – the *Scans* button on the Search tab opens a buying panel; the button at its top
right switches between the **Disenchant scan** (green and blue gear by level band) and the
**Herb scan** (Dreamfoil, Mountain Silversage, Gromsblood, Plaguebloom, Firebloom, Black
Lotus). Set a budget and a highest price per line, and order the lines with ^ and v:
*Scan & Buy* searches one line at a time from the top and buys everything at or under its
price while the budget lasts. After a scan, the *Lowest* column shows the cheapest one
left and what share of your price it is. Shift-click *Scans* for the older disenchant scan
that only lists what it finds.

**Trades tab** – every item you traded, and groups such as *Level 56-60 green armour*;
tick them to graph the lowest auction house price per day with your own purchase and
sale prices and the quantities bought and sold.

**Professions panel** – beside the Search tab: open each profession window once and
click a recipe to search its item and all its materials at once. These searches never
auto-buy.

**Post tab** – item type, rarity and sort-order filters, and a compact list that fits
twice as many items.

**Descending post** – tick the box beside the Post button and fill in *To* (a target price
per item), *in* (how many auctions to get there) and *+* (how many more at the target).
Each auction is the same step cheaper than the last, the last step lands on the target,
and the rest go up at the target. Hover it to see the prices. It turns itself off after a
reload.

**Shift + click a bag item** while the window is open: on the Search tab it searches for
it, on the Post tab it picks it for posting.

**Tooltips** – a small graph of your recent searches; the per-unit value of enchanting
and crafting materials when crafted into common products (oils, elixirs, enchanted
bars and leather, Greater Fire Protection Potion) against selling them as they are;
two-day prices for crafting costs.

**Oils** – wizard and mana oils are priced and posted per oil (they stack on this
server), and partly used oils are never posted.

## Notes

- Trading stats start from when you install it. Sales, won bids and expired auctions
  are counted when you take them from the mail; buyouts and deposits immediately.
- The professions panel and the Post tab filters come from another fork of aux and were
  merged into this one.
