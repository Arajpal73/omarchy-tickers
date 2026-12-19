// Pure helpers for the tickers plugin: config parsing, Yahoo Finance response
// parsing, cross-unit conversion and number formatting. No QML imports so the
// file can be unit-tested with node (see test.js).
//
// Every price is normalized to USD first, then divided by the USD value of the
// display unit. A unit is either USD itself (symbol ""), a fiat currency
// (symbol "CADUSD=X" = USD per 1 CAD), or any Yahoo symbol (BTC-USD, GC=F,
// AAPL...), which means "how many of these is the ticker worth".

var FIAT = [
  "USD", "CAD", "EUR", "GBP", "JPY", "CHF", "AUD", "NZD", "CNY", "HKD", "SGD",
  "INR", "KRW", "MXN", "BRL", "ZAR", "SEK", "NOK", "DKK", "PLN", "CZK", "HUF",
  "TRY", "ILS", "AED", "SAR", "THB", "TWD", "IDR", "MYR", "PHP", "RUB", "ARS",
  "CLP", "COP", "PEN", "EGP", "NGN", "KES", "PKR", "VND", "ISK"
]

var METALS = {
  GOLD:      { label: "Gold",      symbol: "GC=F", inline: "oz Au" },
  XAU:       { label: "Gold",      symbol: "GC=F", inline: "oz Au" },
  SILVER:    { label: "Silver",    symbol: "SI=F", inline: "oz Ag" },
  XAG:       { label: "Silver",    symbol: "SI=F", inline: "oz Ag" },
  PLATINUM:  { label: "Platinum",  symbol: "PL=F", inline: "oz Pt" },
  XPT:       { label: "Platinum",  symbol: "PL=F", inline: "oz Pt" },
  PALLADIUM: { label: "Palladium", symbol: "PA=F", inline: "oz Pd" },
  XPD:       { label: "Palladium", symbol: "PA=F", inline: "oz Pd" },
  COPPER:    { label: "Copper",    symbol: "HG=F", inline: "lb Cu" }
}

var CRYPTO = ["BTC", "ETH", "SOL", "XRP", "ADA", "DOGE", "LTC", "DOT", "AVAX", "LINK", "XMR", "BNB", "TRX", "TON", "SHIB"]

// Currencies Yahoo quotes in minor units (pence, cents, agorot).
var MINOR_UNITS = { GBp: { code: "GBP", scale: 0.01 }, GBX: { code: "GBP", scale: 0.01 }, ZAc: { code: "ZAR", scale: 0.01 }, ILA: { code: "ILS", scale: 0.01 } }

var DEFAULT_CONFIG = {
  tickers: ["BTC-USD", "ETH-USD", "AAPL", "SHOP.TO"],
  units: ["CAD", "USD", "BTC", "GOLD", "SILVER"],
  refreshSeconds: 60,
  rotateSeconds: 5,
  barLabel: "ticker",  // "ticker" (AAPL) or "name" (Apple Inc.)
  colorChange: false   // tint the bar text green/red by the day's move
}

var ROTATE_MIN = 1
var ROTATE_MAX = 3600
var NAME_MAX = 24

function clampRotate(value) {
  var n = parseInt(value, 10)
  if (!isFinite(n) || n < ROTATE_MIN) n = ROTATE_MIN
  return Math.min(ROTATE_MAX, n)
}

function normalizeBarLabel(value) {
  return value === "name" ? "name" : "ticker"
}

function trim(value) {
  return String(value === undefined || value === null ? "" : value).replace(/^\s+|\s+$/g, "")
}

function isFiat(code) {
  return FIAT.indexOf(String(code).toUpperCase()) !== -1
}

function fxSymbol(code) {
  var c = String(code || "").toUpperCase()
  return c === "" || c === "USD" ? "" : c + "USD=X"
}

// "BTC-USD" → "BTC", "CADUSD=X" → "CAD", anything else unchanged.
function shortSymbol(symbol) {
  var s = String(symbol || "")
  var crypto = /^([A-Z0-9]+)-USD$/.exec(s)
  if (crypto) return crypto[1]
  var fx = /^([A-Z]{3})USD=X$/.exec(s)
  if (fx) return fx[1]
  return s
}

// Free text → unit, resolved without the network. Returns null when the text
// is not a known alias; callers can then fall back to a Yahoo symbol search.
function unitFromInput(text) {
  var raw = trim(text)
  if (raw === "") return null
  var upper = raw.toUpperCase()
  if (upper === "USD") return { label: "USD", symbol: "", inline: "USD" }
  if (isFiat(upper)) return { label: upper, symbol: fxSymbol(upper), inline: upper }
  if (METALS[upper]) return { label: METALS[upper].label, symbol: METALS[upper].symbol, inline: METALS[upper].inline }
  if (CRYPTO.indexOf(upper) !== -1) return { label: upper, symbol: upper + "-USD", inline: upper }
  return null
}

// Unit built from an explicit Yahoo symbol (e.g. a search result).
function unitFromSymbol(symbol) {
  var sym = trim(symbol).toUpperCase()
  if (sym === "") return null
  var known = unitFromInput(shortSymbol(sym))
  if (known && known.symbol === sym) return known
  for (var key in METALS) if (METALS[key].symbol === sym) return unitFromInput(key)
  var label = shortSymbol(sym)
  return { label: label, symbol: sym, inline: label }
}

function normalizeUnit(value) {
  if (!value) return null
  if (typeof value === "string") return unitFromInput(value) || unitFromSymbol(value)
  if (typeof value !== "object") return null
  var symbol = trim(value.symbol).toUpperCase()
  var label = trim(value.label)
  if (symbol === "" && label === "") return null
  if (symbol === "" && label.toUpperCase() !== "USD") return unitFromInput(label)
  var base = symbol === "" ? unitFromInput("USD") : unitFromSymbol(symbol)
  return {
    label: label || base.label,
    symbol: base.symbol,
    inline: trim(value.inline) || (label && label !== base.label ? label : base.inline)
  }
}

function normalizeTicker(value) {
  if (!value) return null
  var symbol = trim(typeof value === "string" ? value : value.symbol).toUpperCase()
  if (symbol === "") return null
  var name = typeof value === "object" ? trim(value.name) : ""
  return { symbol: symbol, name: name }
}

function dedupe(list, keyFn) {
  var seen = {}
  var out = []
  for (var i = 0; i < list.length; i++) {
    if (!list[i]) continue
    var key = keyFn(list[i])
    if (seen[key]) continue
    seen[key] = true
    out.push(list[i])
  }
  return out
}

function tickerKey(t) { return t.symbol }
function unitKey(u) { return u.symbol === "" ? "USD" : u.symbol }

// Accepts the canonical file shape and hand-written shorthand
// ({"tickers": ["AAPL"], "units": ["CAD", "gold"]}). Missing or broken files
// fall back to the defaults.
function parseConfig(raw) {
  var data = null
  try { data = JSON.parse(String(raw || "")) } catch (e) { data = null }
  if (!data || typeof data !== "object") data = {}

  var tickers = Array.isArray(data.tickers) ? data.tickers : DEFAULT_CONFIG.tickers
  var units = Array.isArray(data.units) ? data.units : DEFAULT_CONFIG.units

  return {
    tickers: dedupe(tickers.map(normalizeTicker), tickerKey),
    units: dedupe(units.map(normalizeUnit), unitKey),
    refreshSeconds: Math.max(15, parseInt(data.refreshSeconds, 10) || DEFAULT_CONFIG.refreshSeconds),
    rotateSeconds: clampRotate(parseInt(data.rotateSeconds, 10) || DEFAULT_CONFIG.rotateSeconds),
    barLabel: normalizeBarLabel(data.barLabel),
    colorChange: data.colorChange === true
  }
}

function serializeConfig(config) {
  return JSON.stringify({
    tickers: config.tickers.map(function(t) { return t.name ? { symbol: t.symbol, name: t.name } : { symbol: t.symbol } }),
    units: config.units.map(function(u) { return { label: u.label, symbol: u.symbol, inline: u.inline } }),
    refreshSeconds: config.refreshSeconds,
    rotateSeconds: config.rotateSeconds,
    barLabel: config.barLabel,
    colorChange: config.colorChange
  }, null, 2) + "\n"
}

function withTicker(config, ticker) {
  var t = normalizeTicker(ticker)
  if (!t) return config
  var next = copyConfig(config)
  next.tickers = dedupe(next.tickers.concat([t]), tickerKey)
  return next
}

function withoutTicker(config, symbol) {
  var next = copyConfig(config)
  next.tickers = next.tickers.filter(function(t) { return t.symbol !== symbol })
  return next
}

function withUnit(config, unit) {
  var u = normalizeUnit(unit)
  if (!u) return config
  var next = copyConfig(config)
  next.units = dedupe(next.units.concat([u]), unitKey)
  return next
}

function withoutUnit(config, key) {
  var next = copyConfig(config)
  next.units = next.units.filter(function(u) { return unitKey(u) !== key })
  return next
}

// Moves a unit to the front; the first unit is the one the bar shows.
function withPrimaryUnit(config, key) {
  var next = copyConfig(config)
  var picked = next.units.filter(function(u) { return unitKey(u) === key })
  if (picked.length === 0) return config
  next.units = picked.concat(next.units.filter(function(u) { return unitKey(u) !== key }))
  return next
}

function moveTicker(config, symbol, delta) {
  var next = copyConfig(config)
  var i = -1
  for (var k = 0; k < next.tickers.length; k++) if (next.tickers[k].symbol === symbol) i = k
  var j = i + delta
  if (i < 0 || j < 0 || j >= next.tickers.length) return config
  var tmp = next.tickers[i]
  next.tickers[i] = next.tickers[j]
  next.tickers[j] = tmp
  return next
}

function copyConfig(config) {
  return {
    tickers: config.tickers.slice(),
    units: config.units.slice(),
    refreshSeconds: config.refreshSeconds,
    rotateSeconds: config.rotateSeconds,
    barLabel: config.barLabel,
    colorChange: config.colorChange
  }
}

function withColorChange(config, on) {
  var next = copyConfig(config)
  next.colorChange = on === true
  return next
}

function withRotateSeconds(config, seconds) {
  var next = copyConfig(config)
  next.rotateSeconds = clampRotate(seconds)
  return next
}

function withBarLabel(config, mode) {
  var next = copyConfig(config)
  next.barLabel = normalizeBarLabel(mode)
  return next
}

// ---- Yahoo Finance

function sparkUrl(symbols) {
  return "https://query1.finance.yahoo.com/v7/finance/spark?symbols="
    + symbols.map(encodeURIComponent).join(",") + "&range=1d&interval=1d"
}

function searchUrl(query) {
  return "https://query1.finance.yahoo.com/v1/finance/search?q=" + encodeURIComponent(query)
    + "&quotesCount=6&newsCount=0&listsCount=0"
}

// Yahoo's spark endpoint caps a request at 20 symbols.
function chunk(list, size) {
  var out = []
  for (var i = 0; i < list.length; i += size) out.push(list.slice(i, i + size))
  return out
}

// Spark response → { SYMBOL: { price, prev, currency, name, type } }.
// Symbols Yahoo does not know are simply absent from the result.
function parseSpark(raw) {
  var out = {}
  var data = null
  try { data = JSON.parse(String(raw || "")) } catch (e) { return out }
  var results = data && data.spark && data.spark.result
  if (!results) return out
  for (var i = 0; i < results.length; i++) {
    var r = results[i]
    var meta = r && r.response && r.response[0] && r.response[0].meta
    if (!meta) continue
    var price = Number(meta.regularMarketPrice)
    if (!isFinite(price)) continue
    var prev = Number(meta.chartPreviousClose !== undefined ? meta.chartPreviousClose : meta.previousClose)
    out[String(r.symbol || meta.symbol)] = {
      price: price,
      prev: isFinite(prev) && prev > 0 ? prev : price,
      currency: String(meta.currency || "USD"),
      name: String(meta.shortName || meta.longName || ""),
      type: String(meta.instrumentType || "")
    }
  }
  return out
}

function parseSearch(raw) {
  var data = null
  try { data = JSON.parse(String(raw || "")) } catch (e) { return [] }
  var quotes = data && data.quotes
  if (!quotes) return []
  var out = []
  for (var i = 0; i < quotes.length; i++) {
    var q = quotes[i]
    if (!q || !q.symbol || !q.quoteType || q.quoteType === "OPTION") continue
    out.push({
      symbol: String(q.symbol),
      name: String(q.shortname || q.longname || ""),
      description: [q.quoteType, q.exchDisp || q.exchange].filter(function(p) { return !!p }).join(" · ")
    })
  }
  return out
}

function mergeQuotes(base, update) {
  var out = {}
  for (var a in base) out[a] = base[a]
  for (var b in update) out[b] = update[b]
  return out
}

// ---- Conversion

function currencyInfo(currency) {
  var c = String(currency || "USD")
  if (MINOR_UNITS[c]) return MINOR_UNITS[c]
  return { code: c.toUpperCase(), scale: 1 }
}

// USD value of one unit of `symbol` ("price" now, or "prev" at last close).
function usdValue(symbol, quotes, which) {
  if (symbol === "") return 1
  var q = quotes[symbol]
  if (!q) return null
  var info = currencyInfo(q.currency)
  var fx = 1
  if (info.code !== "USD") {
    var fxQuote = quotes[fxSymbol(info.code)]
    if (!fxQuote) return null
    fx = fxQuote[which]
  }
  return q[which] * info.scale * fx
}

// Every symbol needed to price the tickers in every unit, including the FX
// pairs for currencies the quotes revealed. Run again after each fetch until
// it stops growing.
function requiredSymbols(config, quotes) {
  var seen = {}
  var out = []
  function add(sym) {
    if (!sym || seen[sym]) return
    seen[sym] = true
    out.push(sym)
  }
  var i
  for (i = 0; i < config.tickers.length; i++) add(config.tickers[i].symbol)
  for (i = 0; i < config.units.length; i++) add(config.units[i].symbol)
  var base = out.slice()
  for (i = 0; i < base.length; i++) {
    var q = quotes[base[i]]
    if (q) add(fxSymbol(currencyInfo(q.currency).code))
  }
  return out
}

function missingSymbols(config, quotes) {
  return requiredSymbols(config, quotes).filter(function(s) { return !quotes[s] })
}

// → { value, change } where change is the percentage move since last close,
// measured in the unit itself (so AAPL in BTC moves with both AAPL and BTC).
function convert(symbol, unit, quotes) {
  var now = usdValue(symbol, quotes, "price")
  var unitNow = usdValue(unit.symbol, quotes, "price")
  if (now === null || unitNow === null || unitNow === 0) return null
  var value = now / unitNow
  var prev = usdValue(symbol, quotes, "prev")
  var unitPrev = usdValue(unit.symbol, quotes, "prev")
  var change = null
  if (prev !== null && unitPrev !== null && unitPrev !== 0 && prev !== 0)
    change = (value / (prev / unitPrev) - 1) * 100
  return { value: value, change: change }
}

// ---- Formatting

function groupThousands(intString) {
  return intString.replace(/\B(?=(\d{3})+(?!\d))/g, ",")
}

function formatValue(value) {
  if (value === null || value === undefined || !isFinite(value)) return "—"
  var abs = Math.abs(value)
  var decimals
  if (abs === 0) decimals = 2
  else if (abs >= 10000) decimals = 0
  else if (abs >= 1) decimals = 2
  else decimals = Math.min(10, Math.ceil(-Math.log(abs) / Math.LN10) + 3)
  var fixed = abs.toFixed(decimals)
  var parts = fixed.split(".")
  var text = groupThousands(parts[0]) + (parts.length > 1 ? "." + parts[1] : "")
  return (value < 0 ? "-" : "") + text
}

function formatChange(change) {
  if (change === null || change === undefined || !isFinite(change)) return ""
  var arrow = change > 0.005 ? "▲" : (change < -0.005 ? "▼" : "•")
  return arrow + Math.abs(change).toFixed(2) + "%"
}

function changeDirection(change) {
  if (change === null || change === undefined || !isFinite(change)) return 0
  return change > 0.005 ? 1 : (change < -0.005 ? -1 : 0)
}

function tickerLabel(ticker) {
  return shortSymbol(ticker.symbol)
}

// Company / asset name for the bar: the name saved with the ticker, else the
// one Yahoo reported, else the symbol. Names come from the network, so strip
// control characters and cap the length to keep the pill a sane width.
function tickerName(ticker, quotes) {
  if (!ticker) return ""
  var q = quotes ? quotes[ticker.symbol] : null
  var name = trim(ticker.name) || (q ? trim(q.name) : "")
  name = name.replace(/[\u0000-\u001f\u007f-\u009f]+/g, " ").replace(/\s+/g, " ")
  if (/-USD$/.test(ticker.symbol)) name = name.replace(/ USD$/, "")
  name = trim(name)
  if (name === "") return tickerLabel(ticker)
  return name.length > NAME_MAX ? trim(name.slice(0, NAME_MAX - 1)) + "…" : name
}

// 1 up, -1 down, 0 flat or not priced yet, for the ticker in `unit`.
function barDirection(ticker, unit, quotes) {
  if (!ticker || !unit) return 0
  var c = convert(ticker.symbol, unit, quotes)
  return c ? changeDirection(c.change) : 0
}

// "AAPL 342.96 CAD ▲0.50%" or, with mode "name", "Apple Inc. 342.96 CAD ▲0.50%"
// The bar line in three pieces, so the price alone can be colored:
// { head: "AAPL ", price: "342.96", tail: " CAD ▲0.50%" }.
function barParts(ticker, unit, quotes, mode) {
  if (!ticker || !unit) return { head: "", price: "", tail: "" }
  var head = mode === "name" ? tickerName(ticker, quotes) : tickerLabel(ticker)
  var c = convert(ticker.symbol, unit, quotes)
  if (!c) return { head: head + " …", price: "", tail: "" }
  var change = formatChange(c.change)
  return { head: head + " ", price: formatValue(c.value), tail: " " + unit.inline + (change ? " " + change : "") }
}

function barText(ticker, unit, quotes, mode) {
  var p = barParts(ticker, unit, quotes, mode)
  return p.head + p.price + p.tail
}

// ---- colors.toml (theme) → red/green for price moves

function hexHue(hex) {
  var m = /^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})/.exec(String(hex || ""))
  if (!m) return null
  var r = parseInt(m[1], 16) / 255, g = parseInt(m[2], 16) / 255, b = parseInt(m[3], 16) / 255
  var max = Math.max(r, g, b), min = Math.min(r, g, b), d = max - min
  if (d < 0.08) return null  // too grey to read as a direction
  var h
  if (max === r) h = ((g - b) / d) % 6
  else if (max === g) h = (b - r) / d + 2
  else h = (r - g) / d + 4
  return (h * 60 + 360) % 360
}

// Theme's red/green when they actually look red/green; some themes map them
// to monochrome palettes, where up and down would be indistinguishable.
function themeColor(tomlText, key, fallback) {
  var re = new RegExp("^\\s*" + key + "\\s*=\\s*[\"']?(#[0-9a-fA-F]{6,8})", "m")
  var m = re.exec(String(tomlText || ""))
  if (!m) return fallback
  var hue = hexHue(m[1])
  if (hue === null) return fallback
  var ok = key === "green" ? (hue >= 70 && hue <= 170) : (hue >= 330 || hue <= 25)
  return ok ? m[1] : fallback
}

if (typeof module !== "undefined") {
  module.exports = {
    DEFAULT_CONFIG: DEFAULT_CONFIG,
    fxSymbol: fxSymbol,
    shortSymbol: shortSymbol,
    unitFromInput: unitFromInput,
    unitFromSymbol: unitFromSymbol,
    normalizeUnit: normalizeUnit,
    normalizeTicker: normalizeTicker,
    unitKey: unitKey,
    parseConfig: parseConfig,
    serializeConfig: serializeConfig,
    withTicker: withTicker,
    withoutTicker: withoutTicker,
    withUnit: withUnit,
    withoutUnit: withoutUnit,
    withPrimaryUnit: withPrimaryUnit,
    moveTicker: moveTicker,
    withRotateSeconds: withRotateSeconds,
    withBarLabel: withBarLabel,
    withColorChange: withColorChange,
    barDirection: barDirection,
    tickerName: tickerName,
    sparkUrl: sparkUrl,
    searchUrl: searchUrl,
    chunk: chunk,
    parseSpark: parseSpark,
    parseSearch: parseSearch,
    mergeQuotes: mergeQuotes,
    currencyInfo: currencyInfo,
    usdValue: usdValue,
    requiredSymbols: requiredSymbols,
    missingSymbols: missingSymbols,
    convert: convert,
    formatValue: formatValue,
    formatChange: formatChange,
    changeDirection: changeDirection,
    tickerLabel: tickerLabel,
    barText: barText,
    barParts: barParts,
    themeColor: themeColor
  }
}
