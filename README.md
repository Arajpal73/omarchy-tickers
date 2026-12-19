# Tickers

An Omarchy shell bar widget that rotates through stock, crypto, currency and
metal prices, e.g. `AAPL 342.96 CAD ▲0.50%`, with a popup table pricing every
ticker in any set of units (CAD, USD, BTC, gold…).

## Install

```bash
omarchy plugin add https://github.com/Arajpal73/omarchy-tickers
```

## Use

- **Bar:** left click opens the table, middle click refreshes, right click or
  scroll steps to the next ticker.
- **Table:** `e` edits the watchlist and units, `r` refreshes, `s` opens
  settings. Click a unit's column header to show that unit in the bar.
- **Settings** (gear, top right):
  - *Display time*: seconds each price stays in the bar.
  - *Show in bar*: the ticker symbol or the company name.
  - *Color by change*: the price in green when up, red when down.

Settings and the watchlist live in `~/.config/omarchy/tickers.json`, which you
can also edit by hand.

## Network

Prices come from Yahoo Finance's public endpoints (no account or key), fetched
with `curl` every 60 seconds by default (`refreshSeconds` in the config file)
while the widget is on the bar. Ticker search queries Yahoo as you type.

## Tests

```bash
node test.js
```
