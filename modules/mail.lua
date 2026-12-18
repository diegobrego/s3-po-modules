-- Email: who wrote and what about, the moment a new email arrives in one of your inboxes.
--
-- Up to 4 accounts, read over IMAP (port 993, encrypted, the server's certificate
-- checked). S3-PO only reads: it opens the inbox read-only and fetches the sender and the
-- subject of new emails, so nothing gets marked as read. On the round display a letter
-- flies in, wiggles and flies off, then the popup says who wrote and what about.
--
-- What it leaves out:
--   - spam: only the inbox is read (spam folders never), and mail the server marked as
--     spam (X-Spam-Flag) is skipped too.
--   - senders on the "Never notify about" list (an address or a whole domain). One of
--     your own addresses on that list silences that account.
--   - categories you don't want: social networks, promotions, updates, forums. Gmail
--     sorts mail into these itself, and S3-PO asks Gmail. For other providers it guesses
--     from the email: social networks by the sender's domain, promotions and newsletters
--     by their unsubscribe header, forums and mailing lists by their list headers,
--     updates (receipts, notifications) by being sent automatically.
--
-- Passwords: Gmail, iCloud, Yahoo and AOL need an app password (made in the account's
-- security settings, needs two-step sign-in). GMX and web.de need IMAP switched on in
-- their web mail settings. Outlook and Hotmail no longer accept passwords for IMAP at all.
--
-- Needs S3-PO firmware with API 3 (imap.open, the letter on the display).

local M = {
  key = "mail",
  name = "Email",
  version = "1.0.0",
  about = "Shows who wrote and what about when a new email arrives, for up to 4 accounts (IMAP), with a letter flying across the display. No spam; social, promotions and the like only if you want them.",
  order = 30,
  every = 2,
  minEvery = 1,
  api = 3,
  settings = {
    { "account1", "Account 1", "",
      hint = "your address, e.g. you@gmail.com. The server is known for Gmail, GMX, web.de, iCloud, Yahoo, AOL, T-Online, freenet, posteo and mailbox.org; for others add it after the address: you@example.com imap.example.com" },
    { "password1", "Password 1", "", secret = true, hint = "Gmail, iCloud, Yahoo: an app password" },
    { "account2", "Account 2", "", hint = "optional" },
    { "password2", "Password 2", "", secret = true },
    { "account3", "Account 3", "", hint = "optional" },
    { "password3", "Password 3", "", secret = true },
    { "account4", "Account 4", "", hint = "optional" },
    { "password4", "Password 4", "", secret = true },
    { "mute", "Never notify about", "", long = true,
      hint = "one per line (or comma separated): a sender's address (news@shop.de) or a whole domain (@shop.de). One of your own addresses here: no notifications for that account" },
    { "social", "Show social networks", false, hint = "Facebook, Instagram, LinkedIn and the like" },
    { "promos", "Show promotions and newsletters", false },
    { "updates", "Show updates", true, hint = "receipts, bills, shipping, confirmations" },
    { "forums", "Show forums and mailing lists", true },
    { "letter", "Letter animation on the display", true, hint = "a letter flies in before the popup shows" },
  },
}

local ACCOUNTS = 4
local MAX_FETCH = 10   -- new emails looked at per account and check (the newest)
local MAX_PUSH = 5     -- pushes per check; more come as one summary
local RECENT = 10      -- emails kept for the screen and the "mail" command

-- Where each provider's IMAP server is. Outlook and Hotmail need OAuth sign-in for
-- IMAP (no passwords), which S3-PO can't do.
local SERVERS = {
  ["gmail.com"] = "imap.gmail.com", ["googlemail.com"] = "imap.gmail.com",
  ["gmx.de"] = "imap.gmx.net", ["gmx.net"] = "imap.gmx.net", ["gmx.at"] = "imap.gmx.net",
  ["gmx.ch"] = "imap.gmx.net", ["gmx.com"] = "imap.gmx.com",
  ["web.de"] = "imap.web.de",
  ["icloud.com"] = "imap.mail.me.com", ["me.com"] = "imap.mail.me.com", ["mac.com"] = "imap.mail.me.com",
  ["yahoo.com"] = "imap.mail.yahoo.com", ["yahoo.de"] = "imap.mail.yahoo.com",
  ["aol.com"] = "imap.aol.com", ["aol.de"] = "imap.aol.com",
  ["t-online.de"] = "secureimap.t-online.de", ["magenta.de"] = "secureimap.t-online.de",
  ["freenet.de"] = "mx.freenet.de",
  ["posteo.de"] = "posteo.de", ["posteo.net"] = "posteo.de",
  ["mailbox.org"] = "imap.mailbox.org",
}
local NO_PASSWORDS = { ["outlook.com"] = true, ["hotmail.com"] = true, ["hotmail.de"] = true, ["live.com"] = true,
                       ["live.de"] = true, ["msn.com"] = true, ["outlook.de"] = true }

-- Senders that count as social networks (outside Gmail, which knows by itself).
local SOCIAL = { "facebookmail.com", "facebook.com", "instagram.com", "linkedin.com", "twitter.com", "x.com",
                 "tiktok.com", "pinterest.com", "reddit.com", "redditmail.com", "xing.com", "discord.com",
                 "snapchat.com", "tumblr.com", "quora.com", "nextdoor.com", "meetup.com", "threads.net",
                 "strava.com", "goodreads.com", "bsky.app", "vk.com", "whatsapp.com", "telegram.org" }

local CATEGORIES = {   -- setting, Gmail's name
  { "social", "social" }, { "promos", "promotions" }, { "updates", "updates" }, { "forums", "forums" },
}

-- ---------------------------------------------------------------------------
-- Accounts
-- ---------------------------------------------------------------------------
local function domainOf(address)
  return (address:match("@([^@]+)$") or ""):lower()
end

-- The accounts that are set: { n, address, password, host, port, gmail }, or the
-- problems found (for notReady).
local function accounts()
  local list, problems = {}, {}
  for n = 1, ACCOUNTS do
    local line = trim(cfg["account" .. n])
    if line ~= "" then
      local parts = split(line, " ")
      local address = (parts[1] or ""):lower()
      local domain = domainOf(address)
      local host = parts[2] or SERVERS[domain]
      local port = 993
      if host then
        local h, p = host:match("^(.-):(%d+)$")
        if h then host, port = h, tonumber(p) end
        host = host:lower()
      end
      local password = cfg["password" .. n]
      if not address:find("@") then
        problems[#problems + 1] = "account " .. n .. " is not an email address"
      elseif not parts[2] and NO_PASSWORDS[domain] then
        problems[#problems + 1] = "account " .. n .. ": Outlook and Hotmail no longer allow IMAP with a password"
      elseif not host then
        problems[#problems + 1] = "account " .. n .. ": add the IMAP server after the address (" .. address .. " imap." .. domain .. ")"
      elseif password == "" then
        problems[#problems + 1] = "account " .. n .. " has no password"
      else
        list[#list + 1] = { n = n, address = address, password = password, host = host, port = port,
                            gmail = host == "imap.gmail.com" }
      end
    end
  end
  return list, problems
end

-- The "Never notify about" list: { addresses = {...}, domains = {...} }
local function muteList()
  local m = { addresses = {}, domains = {} }
  for _, line in ipairs(split((cfg.mute:gsub("[\r\n;]", ",")), ",")) do
    local e = line:lower():gsub("^<", ""):gsub(">$", "")
    if e:sub(1, 1) == "@" then m.domains[#m.domains + 1] = e:sub(2)
    elseif e:find("@") then m.addresses[e] = true
    elseif e:find("%.") then m.domains[#m.domains + 1] = e end
  end
  return m
end

local function inDomain(domain, list)
  for _, d in ipairs(list) do
    if domain == d or domain:sub(-(#d + 1)) == "." .. d then return true end
  end
  return false
end

local function muted(mute, address)
  address = address:lower()
  return mute.addresses[address] or inDomain(domainOf(address), mute.domains)
end

-- ---------------------------------------------------------------------------
-- Reading headers: encoded words (RFC 2047), character sets, the sender
-- ---------------------------------------------------------------------------
local B64 = {}
do
  local abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  for i = 1, #abc do B64[abc:byte(i)] = i - 1 end
end

local function base64(s)
  local out, bits, n = {}, 0, 0
  for i = 1, #s do
    local v = B64[s:byte(i)]
    if v then
      bits = (bits << 6) | v
      n = n + 6
      if n >= 8 then
        n = n - 8
        out[#out + 1] = string.char((bits >> n) & 0xFF)
      end
    end
  end
  return table.concat(out)
end

local function quoted(s)
  return (s:gsub("_", " "):gsub("=(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- Windows-1252's extra characters (0x80-0x9F); Latin-1 maps the rest 1:1.
local CP1252 = { [0x80] = 0x20AC, [0x82] = 0x201A, [0x84] = 0x201E, [0x85] = 0x2026, [0x8A] = 0x160,
                 [0x8C] = 0x152, [0x8E] = 0x17D, [0x91] = 0x2018, [0x92] = 0x2019, [0x93] = 0x201C,
                 [0x94] = 0x201D, [0x95] = 0x2022, [0x96] = 0x2013, [0x97] = 0x2014, [0x99] = 0x2122,
                 [0x9A] = 0x161, [0x9C] = 0x153, [0x9E] = 0x17E, [0x9F] = 0x178 }

local function latin1(s)
  return (s:gsub("[\128-\255]", function(ch)
    local b = ch:byte()
    return utf8.char(CP1252[b] or b)
  end))
end

-- Text in UTF-8: as it is when it already is, else read as Latin-1/Windows-1252.
local function utf8Text(s, charset)
  charset = (charset or ""):lower()
  if charset:find("8859") or charset:find("1252") or charset:find("latin") then return latin1(s) end
  if utf8.len(s) then return s end
  return latin1(s)
end

-- "=?UTF-8?B?SGFsbG8=?= =?UTF-8?Q?Welt?=" -> "HalloWelt" (space between two encoded words goes)
local function decodeWords(s)
  s = s:gsub("(%?=)%s+(=%?)", "%1%2")
  s = s:gsub("=%?([^?]+)%?([BbQq])%?([^?]*)%?=", function(charset, enc, text)
    local raw = enc:upper() == "B" and base64(text) or quoted(text)
    return utf8Text(raw, (charset:gsub("%*.*$", "")))
  end)
  return utf8Text(s)
end

-- The headers of one email: lower-case name -> value (unfolded, decoded).
local function headers(block)
  local h = {}
  block = block:gsub("\r\n", "\n"):gsub("\n[ \t]+", " ")
  for line in block:gmatch("[^\n]+") do
    local name, value = line:match("^([%w%-]+):%s*(.*)$")
    if name then h[name:lower()] = trim(decodeWords(value)) end
  end
  return h
end

-- "Anna Berger" <anna@example.com> -> "Anna Berger", "anna@example.com"
local function sender(from)
  from = from or ""
  local address = from:match("<([^>]+)>") or from:match("[%w%._%%%+%-]+@[%w%.%-]+") or ""
  local name = from:match("^%s*\"(.-)\"%s*<") or from:match("^%s*(.-)%s*<") or from:match("%((.-)%)") or ""
  name = trim((name:gsub("\\\"", "\""):gsub("^'(.*)'$", "%1")))
  if name == "" then name = address end
  if name == "" then name = "Unknown sender" end
  return name, address:lower()
end

-- ---------------------------------------------------------------------------
-- Categories (outside Gmail: a guess from the headers)
-- ---------------------------------------------------------------------------
local function isSpam(h)
  return (h["x-spam-flag"] or ""):lower():find("^yes") or (h["x-spam-status"] or ""):lower():find("^yes")
end

local function guessCategory(h, address)
  local domain = domainOf(address)
  if inDomain(domain, SOCIAL) then return "social" end
  local precedence = (h["precedence"] or ""):lower()
  if precedence == "list" or (h["list-id"] and h["list-post"]) then return "forums" end
  if h["list-unsubscribe"] or precedence == "bulk" or precedence == "junk" then return "promotions" end
  local auto = (h["auto-submitted"] or "no"):lower()
  local localPart = (address:match("^([^@]+)") or ""):lower()
  if auto ~= "no" or localPart:find("no%-?reply") or localPart:find("notification") or localPart:find("^alerts?$") then
    return "updates"
  end
  return "primary"
end

local function wanted(category)
  for _, c in ipairs(CATEGORIES) do
    if c[2] == category then return cfg[c[1]] end
  end
  return true
end

-- ---------------------------------------------------------------------------
-- IMAP
-- ---------------------------------------------------------------------------
-- "* SEARCH 4 7 9" -> { 4, 7, 9 }
local function searchResult(text)
  local list = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local rest = line:match("^%* SEARCH(.*)$")
    if rest then
      for n in rest:gmatch("%d+") do list[#list + 1] = tonumber(n) end
    end
  end
  return list
end

-- The reply to UID FETCH (UID BODY.PEEK[HEADER.FIELDS (...)]): { [uid] = header text }
local function fetchResult(text)
  local out, pos = {}, 1
  while true do
    local _, e = text:find("%* %d+ FETCH %(", pos)
    if not e then break end
    local lb, le, n = text:find("{(%d+)}\r\n", e)
    if not lb then break end
    n = tonumber(n)
    local block = text:sub(le + 1, le + n)
    local after = le + n + 1
    local nextAt = text:find("\r\n%* %d+ FETCH", after) or #text
    local uid = text:sub(e, lb):match("UID (%d+)") or text:sub(after, nextAt):match("UID (%d+)")
    if uid then out[tonumber(uid)] = block end
    pos = after
  end
  return out
end

local FIELDS = "FROM SUBJECT LIST-UNSUBSCRIBE LIST-ID LIST-POST PRECEDENCE AUTO-SUBMITTED X-SPAM-FLAG X-SPAM-STATUS"

-- One account: unread count and the new emails since `known` (the UID it looked at
-- last). Returns { unread, next, validity, mails = { {name, address, subject, category} } }.
local function readAccount(a, known)
  local box, err = imap.open(a.host, a.port)
  if not box then return nil, err end
  local ok, why = box:login(a.address, a.password)
  if not ok then
    box:close()
    why = trim((why or ""):gsub("^NO%s*", ""):gsub("^%[[^%]]*%]%s*", ""))
    if a.gmail then why = why .. " (Gmail needs an app password)" end
    return nil, "login failed: " .. why
  end
  local st, serr = box:command("STATUS INBOX (UIDNEXT UIDVALIDITY UNSEEN)")
  if not st then
    box:close()
    return nil, "STATUS: " .. tostring(serr)
  end
  local r = {
    unread = tonumber(st:match("UNSEEN (%d+)")) or 0,
    next = tonumber(st:match("UIDNEXT (%d+)")),
    validity = st:match("UIDVALIDITY (%d+)"),
    mails = {},
  }
  -- Without UIDNEXT (rare), the highest UID there is, plus one.
  if not r.next then
    box:command("EXAMINE INBOX")
    local all = searchResult(box:command("UID SEARCH ALL"))
    r.next = (all[#all] or 0) + 1
  end
  -- The first look at this inbox (or it was rebuilt): from here on, nothing before.
  if not known or known.validity ~= r.validity or r.next <= known.next then
    box:close()
    return r
  end
  local opened, oerr = box:command("EXAMINE INBOX")   -- read-only: nothing gets marked as read
  if not opened then
    box:close()
    return nil, "EXAMINE: " .. tostring(oerr)
  end
  local range = known.next .. ":" .. (r.next - 1)
  local uids = {}
  for _, uid in ipairs(searchResult(box:command("UID SEARCH UID " .. range .. " UNSEEN"))) do
    if uid >= known.next and uid < r.next then uids[#uids + 1] = uid end   -- "n:*" can return older ones
  end
  table.sort(uids)
  while #uids > MAX_FETCH do table.remove(uids, 1) end
  if #uids == 0 then
    box:close()
    return r
  end
  -- Gmail sorts by itself: ask it which of them are in the categories you don't want.
  local gmailCategory = {}
  if a.gmail then
    for _, c in ipairs(CATEGORIES) do
      if not cfg[c[1]] then
        local text = box:command("UID SEARCH UID " .. range .. " X-GM-RAW \"category:" .. c[2] .. "\"")
        for _, uid in ipairs(searchResult(text)) do gmailCategory[uid] = c[2] end
      end
    end
  end
  local text, ferr = box:command("UID FETCH " .. table.concat(uids, ",") .. " (UID BODY.PEEK[HEADER.FIELDS (" .. FIELDS .. ")])")
  box:close()
  if not text then return nil, "FETCH: " .. tostring(ferr) end
  local blocks = fetchResult(text)
  for _, uid in ipairs(uids) do
    if blocks[uid] then
      local h = headers(blocks[uid])
      local name, address = sender(h["from"])
      local category = a.gmail and (gmailCategory[uid] or "primary") or guessCategory(h, address)
      r.mails[#r.mails + 1] = { uid = uid, name = name, address = address, spam = isSpam(h),
                                subject = h["subject"] ~= nil and h["subject"] ~= "" and h["subject"] or "(no subject)",
                                category = category }
    end
  end
  return r
end

-- ---------------------------------------------------------------------------
-- Screen, status, the "mail" command
-- ---------------------------------------------------------------------------
local unread = {}   -- address -> unread count, from the last check

local function clock()
  return nowText():sub(-5)
end

local function whenLabel(m)
  if m.day == today() then return m.time end
  if m.day == today(-1) then return "yesterday" end
  return dateLabel(m.day)
end

local function totalUnread()
  local total, n = 0, 0
  for _, count in pairs(unread) do
    total = total + count
    n = n + 1
  end
  return total, n
end

local function showScreen(list, recent)
  if not screen then return end
  local total = totalUnread()
  local lines = {}
  if #list > 1 then
    for _, a in ipairs(list) do
      if unread[a.address] and #lines < 3 then lines[#lines + 1] = a.address .. ": " .. unread[a.address] end
    end
  end
  local cards = {
    { id = "unread", kind = "big", icon = "envelope", title = "Email", value = total == 1 and "1 unread" or total .. " unread",
      caption = #list == 1 and list[1].address or #list .. " accounts", lines = lines, color = total > 0 and "blue" or "grey" },
  }
  if #recent > 0 then
    local items = {}
    for i = 1, math.min(4, #recent) do
      local m = recent[i]
      items[#items + 1] = { whenLabel(m), m.name, m.subject, "blue" }
    end
    cards[#cards + 1] = { id = "latest", kind = "list", title = "Latest emails", items = items }
  end
  screen(cards)
end

M.commands = {
  { "mail", "email, e-mail, inbox, posteingang", "unread emails and the latest ones", function()
      local list = accounts()
      if #list == 0 then return "No email account set up yet." end
      local out = {}
      local total, n = totalUnread()
      if n == 0 then
        out[1] = "Not checked yet."
      else
        out[1] = (total == 1 and "1 unread email" or total .. " unread emails") .. (#list > 1 and ":" or ".")
        if #list > 1 then
          for _, a in ipairs(list) do out[#out + 1] = a.address .. ": " .. tostring(unread[a.address] or "?") end
        end
      end
      local recent = recall("recent") or {}
      if #recent > 0 then
        out[#out + 1] = "\nLatest:"
        for i = 1, math.min(5, #recent) do
          local m = recent[i]
          out[#out + 1] = whenLabel(m) .. "  " .. m.name .. ": " .. m.subject
        end
      end
      return table.concat(out, "\n")
    end },
}

function M.notReady()
  local list, problems = accounts()
  if #problems > 0 then return problems[1] end
  if #list == 0 then return "no email account set" end
end

function M.check()
  local list = accounts()
  local mute = muteList()
  local state = recall("accounts") or {}
  local recent = recall("recent") or {}
  local fresh, errors, news = {}, {}, {}

  for _, a in ipairs(list) do
    local r, err = readAccount(a, state[a.address])
    if not r then
      errors[#errors + 1] = a.address .. ": " .. err
      fresh[a.address] = state[a.address]   -- try the same range again next time
    else
      unread[a.address] = r.unread
      fresh[a.address] = { validity = r.validity, next = r.next }
      local quiet = muted(mute, a.address)   -- your own address on the list: this account stays quiet
      for _, m in ipairs(r.mails) do
        if not quiet and not m.spam and wanted(m.category) and not muted(mute, m.address) then
          m.account = a
          news[#news + 1] = m
        end
      end
    end
  end
  remember(fresh, "accounts")

  local several = #list > 1
  for i, m in ipairs(news) do
    if i <= MAX_PUSH then
      local message = m.subject
      if several then message = message .. "\nto " .. m.account.address end
      local buttons
      if m.account.gmail then
        buttons = { { "Open Gmail", url = "https://mail.google.com/mail/u/?authuser=" .. urlEncode(m.account.address) } }
      end
      notify{ title = m.name, message = message, tag = "envelope", buttons = buttons, card = "latest",
              effect = cfg.letter and "letter" or nil }
    end
    table.insert(recent, 1, { day = today(), time = clock(), name = m.name, subject = m.subject,
                              account = m.account.address })
  end
  if #news > MAX_PUSH then
    local names = {}
    for i = MAX_PUSH + 1, #news do
      if #names < 4 then names[#names + 1] = news[i].name end
    end
    local more = #news - MAX_PUSH
    notify{ title = more .. " more new email" .. (more == 1 and "" or "s"), message = "From " .. table.concat(names, ", ") ..
            (more > #names and ", ..." or ""), tag = "envelope", card = "latest" }
  end
  while #recent > RECENT do table.remove(recent) end
  if #news > 0 then remember(recent, "recent") end

  showScreen(list, recent)
  local total = totalUnread()
  local line = (total == 1 and "1 unread" or total .. " unread") .. (#list > 1 and " in " .. #list .. " accounts" or "")
  if #news > 0 then line = line .. ", " .. #news .. " new" end
  if #errors > 0 then
    status(table.concat(errors, "; "))
    return false, table.concat(errors, "; ")
  end
  status(line)
end

function M.settingsChanged()
  unread = {}
end

return M
