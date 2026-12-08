-- Steam games: how many people play your games right now, and a push when a game gets
-- new reviews. Follow several games, each by its Steam app ID (the number in the store
-- address: store.steampowered.com/app/1145350/Hades_II/ -> 1145350).
--
-- Data, all public, no account needed (an optional key raises Steam's rate limit):
--   players: https://api.steampowered.com/ISteamUserStats/GetNumberOfCurrentPlayers/v1/?appid=1145350
--            -> {"response":{"player_count":41203,"result":1}}
--   reviews: https://api.steampowered.com/IUserReviewsService/GetAppReviews/v1/?input_json={...}
--            newest first (filter 1 = Recent); the first page also carries the score
--            ("Very Positive", positive and total counts). The older
--            store.steampowered.com/appreviews/<id>?json=1 is used when that one fails.
--   name:    https://store.steampowered.com/api/appdetails?appids=1145350&filters=basic
--            (once per game, when the games list gives no name)
--
-- Reviews already there when a game is added are not pushed: only the ones written after.
--
-- On the round display each game gets a card with its players over the last 24 hours;
-- pushes about a game open its card.

local M = {
  key = "steam",
  name = "Steam games",
  version = "1.1.0",
  about = "Player counts of your Steam games, and a push when a game gets new reviews. Follow several games by their Steam app ID.",
  order = 44,
  every = 15,
  minEvery = 5,
  settings = {
    { "games", "Games", "", long = true,
      hint = "one per line: the Steam app ID (the number in the store address), then a name if you like, e.g. \"1145350 Hades II\". A store link works too. Add >20000 to be told when more than 20000 play. Up to 10 games." },
    { "reviews", "Push new reviews", true },
    { "kind", "Which reviews", "all", options = { "all|All", "negative|Only negative", "positive|Only positive" } },
    { "lang", "Review languages", "all",
      options = { "all|All languages", "english|English", "german|German", "english,german|English and German" } },
    { "minHours", "Only from players with at least (hours played)", 0, range = { 0, 10000 } },
    { "maxPush", "Reviews per push", 3, range = { 1, 10 },
      hint = "more new reviews at once come as one summary (popular games get many: use the filters above)" },
    { "record", "Push when a game has more players than ever (since S3-PO watches it)", false },
    { "apikey", "Steam Web API key", "", secret = true, hint = "optional, raises Steam's rate limit; steamcommunity.com/dev/apikey" },
  },
}

local MAX_GAMES = 10
local LANGS = { english = "English", german = "German", french = "French", spanish = "Spanish", latam = "Spanish",
                russian = "Russian", schinese = "Chinese", tchinese = "Chinese", japanese = "Japanese",
                koreana = "Korean", brazilian = "Portuguese", portuguese = "Portuguese", polish = "Polish",
                italian = "Italian", turkish = "Turkish", ukrainian = "Ukrainian" }

-- 41203 -> "41,203"
local function fmt(n)
  local s = tostring(math.floor(n + 0.5))
  return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

-- The games list: "<id> [name] [>players]" per line, or a store link.
local function games()
  local list, seen = {}, {}
  for line in (cfg.games .. "\n"):gmatch("([^\n]*)\n") do
    line = trim(line)
    local id = line:match("/app/(%d+)") or line:match("^(%d+)")
    if id and not seen[id] and #list < MAX_GAMES then
      seen[id] = true
      local slug = line:match("/app/%d+/([^/%s?#]+)")
      local rest = line:gsub("%a+://%S+", ""):gsub("^%s*%d+", "")
      local above = rest:match(">%s*([%d%.,]+)")
      rest = trim((rest:gsub(">%s*[%d%.,]+", "")))
      local name = rest ~= "" and rest or (slug and (slug:gsub("_", " "))) or nil
      list[#list + 1] = { id = id, name = name, above = above and tonumber((above:gsub("[%.,]", ""))) or nil }
    end
  end
  return list
end

local function withKey(url)
  if cfg.apikey ~= "" then return url .. "&key=" .. urlEncode(cfg.apikey) end
  return url
end

local function players(id)
  local body, err = http.get(withKey("https://api.steampowered.com/ISteamUserStats/GetNumberOfCurrentPlayers/v1/?appid=" .. id))
  if not body then return nil, "players: " .. err end
  local d = json.decode(body)
  local r = type(d) == "table" and d.response
  if type(r) ~= "table" or r.result ~= 1 or type(r.player_count) ~= "number" then
    return nil, "Steam has no player count for app " .. id .. " (check the app ID)"
  end
  return r.player_count
end

-- The game's name from the store, once (remembered in the game's state).
local function gameName(game, g)
  if game.name then return game.name end
  if g.name then return g.name end
  local body = http.get("https://store.steampowered.com/api/appdetails?appids=" .. game.id .. "&filters=basic")
  local d = body and json.decode(body)
  local e = type(d) == "table" and d[game.id]
  if type(e) == "table" and type(e.data) == "table" and type(e.data.name) == "string" then
    g.name = e.data.name
    return g.name
  end
  return "App " .. game.id
end

local function languages()
  return split(cfg.lang, ",")
end

-- Reviews, newest first, in one shape for both Steam endpoints.
local function normalize(raw)
  local list = {}
  for _, r in ipairs(raw or {}) do
    local a = type(r.author) == "table" and r.author or {}
    local id = r.recommendationid
    list[#list + 1] = {
      id = tostring(math.tointeger(id) or id),
      ts = tonumber(r.timestamp_created) or 0,
      up = r.voted_up == true or r.voted_up == 1,
      minutes = tonumber(a.playtime_at_review) or tonumber(a.playtime_forever) or 0,
      lang = r.language or "",
      text = type(r.review) == "string" and r.review or "",
    }
  end
  return list
end

local function summaryOf(q)
  if type(q) ~= "table" or not q.total_reviews or q.total_reviews == 0 then return nil end
  return { desc = q.review_score_desc or "", pos = q.total_positive or 0, total = q.total_reviews }
end

local function fetchReviews(id)
  local query = json.encode({ appid = tonumber(id), filter = 1, languages = languages(), num_per_page = 20,
                              cursor = "*", purchase_type = 1, review_type = 0 })
  local body, err = http.get(withKey("https://api.steampowered.com/IUserReviewsService/GetAppReviews/v1/?input_json=" ..
                                     urlEncode(query)))
  local d = body and json.decode(body)
  local r = type(d) == "table" and (type(d.response) == "table" and d.response or d)
  if type(r) == "table" and (r.reviews or r.query_summary) then
    return normalize(r.reviews), summaryOf(r.query_summary)
  end
  -- The older endpoint: one language or all.
  local lang = cfg.lang:find(",") and "all" or cfg.lang
  local old, err2 = http.get("https://store.steampowered.com/appreviews/" .. id ..
                             "?json=1&filter=recent&language=" .. lang .. "&num_per_page=20&purchase_type=all")
  local o = old and json.decode(old)
  if type(o) == "table" and o.success == 1 then return normalize(o.reviews), summaryOf(o.query_summary) end
  return nil, "reviews: " .. (err or err2 or "unexpected answer")
end

local function wanted(r)
  if cfg.kind == "positive" and not r.up then return false end
  if cfg.kind == "negative" and r.up then return false end
  if r.minutes < cfg.minHours * 60 then return false end
  if cfg.lang ~= "all" and r.lang ~= "" and not contains(languages(), r.lang) then return false end
  return true
end

-- The review text, without Steam's [b]formatting[/b], shortened at a word.
local function excerpt(text, max)
  text = text:gsub("%[/?[%w%*]+[^%]]*%]", ""):gsub("%s+", " ")
  text = trim(text)
  if #text <= max then return text end
  local cut = text:sub(1, max):match("^(.*)%s") or text:sub(1, max)
  return cut .. "…"
end

local function hours(r)
  local h = math.floor(r.minutes / 60 + 0.5)
  if r.minutes < 60 then return "under an hour played" end
  return fmt(h) .. " h played"
end

local function score(s)
  if not s then return "" end
  local pct = math.floor(s.pos * 100 / s.total + 0.5)
  return (s.desc ~= "" and (s.desc .. ": ") or "") .. pct .. " % positive of " .. fmt(s.total) .. " reviews"
end

local function buttons(id)
  return { { "Reviews", url = "https://store.steampowered.com/app/" .. id .. "/#app_reviews_hash" }, { "Players", cmd = "steam" } }
end

-- Minutes since 2026-01-01, local time: for the 24-hour player history.
local function minuteNow()
  local h, m = nowText():match("(%d+):(%d+)$")
  return daysBetween("2026-01-01", today()) * 1440 + (tonumber(h) or 0) * 60 + (tonumber(m) or 0)
end

-- One sample per check (at most one per 10 minutes), the last 24 hours.
local function sample(g, n)
  local now = minuteNow()
  g.h = g.h or {}
  local last = g.h[#g.h]
  if last and now - last[1] < 10 and now >= last[1] then last[2] = n
  else g.h[#g.h + 1] = { now, n } end
  local keep = {}
  for _, p in ipairs(g.h) do
    if now - p[1] <= 1440 and now >= p[1] then keep[#keep + 1] = p end
  end
  g.h = keep
end

local function card(game, g, name)
  local pts, hi, lo = {}, nil, nil
  for _, p in ipairs(g.h or {}) do
    pts[#pts + 1] = p[2]
    hi = math.max(hi or p[2], p[2])
    lo = math.min(lo or p[2], p[2])
  end
  local span = #pts > 0 and (minuteNow() - g.h[1][1]) or 0
  local from = span >= 1380 and "24 h ago" or span >= 60 and (math.floor(span / 60) .. " h ago") or ""
  local caption = "playing now"
  if g.summary then caption = caption .. " · " .. math.floor(g.summary.pos * 100 / g.summary.total + 0.5) .. " % positive" end
  return { id = game.id, kind = "chart", title = name, value = g.players and fmt(g.players) or "?", caption = caption,
           points = pts, from = from, to = from ~= "" and "now" or "",
           foot = hi and ((span >= 1380 and "24 h" or "so far") .. ": " .. fmt(lo) .. " to " .. fmt(hi)) or "",
           icon = "video_game", color = "blue" }
end

-- New reviews of one game. Returns how many were pushed, or nil and why it failed.
local function checkReviews(game, g, name)
  local list, summary = fetchReviews(game.id)
  if not list then return nil, summary end
  g.summary = summary or g.summary
  local fresh, newest = {}, g.lastTs or 0
  for _, r in ipairs(list) do
    if g.lastTs and r.ts > g.lastTs and isNew("r" .. r.id) and wanted(r) then fresh[#fresh + 1] = r end
    if r.ts > newest then newest = r.ts end
  end
  local first = g.lastTs == nil
  g.lastTs = newest
  if first or #fresh == 0 then return 0 end   -- first look: what is there is old news

  table.sort(fresh, function(a, b) return a.ts < b.ts end)
  local now = g.summary and ("\nNow " .. score(g.summary)) or ""
  if #fresh <= cfg.maxPush then
    for _, r in ipairs(fresh) do
      local lang = (r.lang ~= "" and r.lang ~= "english") and (", in " .. (LANGS[r.lang] or r.lang)) or ""
      local body = r.text ~= "" and ("\n\"" .. excerpt(r.text, 280) .. "\"") or ""
      notify{ title = (r.up and "Positive" or "Negative") .. " review for " .. name,
              message = (r.up and "Recommended" or "Not recommended") .. " · " .. hours(r) .. lang .. body .. now,
              tag = r.up and "thumbsup" or "thumbsdown", buttons = buttons(game.id), card = game.id }
    end
  else
    local up = 0
    for _, r in ipairs(fresh) do up = up + (r.up and 1 or 0) end
    local latest = fresh[#fresh]
    local many = #fresh >= #list and (#fresh .. "+") or tostring(#fresh)
    notify{ title = many .. " new reviews for " .. name,
            message = up .. " recommended, " .. (#fresh - up) .. " not recommended" ..
                      (latest.text ~= "" and ("\nLatest: \"" .. excerpt(latest.text, 200) .. "\"") or "") .. now,
            tag = up >= #fresh - up and "thumbsup" or "thumbsdown", buttons = buttons(game.id), card = game.id }
  end
  return #fresh
end

local function report(fresh)
  local st = recall() or {}
  local all = st.g or {}
  local lines = {}
  for _, game in ipairs(games()) do
    local g = all[game.id] or {}
    local name = game.name or g.name or ("App " .. game.id)
    local n = fresh and players(game.id) or nil
    if n then g.players, g.at = n, nowText() end
    local line
    if g.players then
      line = name .. ": " .. fmt(g.players) .. " playing" .. (n and "" or (" (" .. (g.at or "?") .. ")"))
      local extra = {}
      if g.dayPeak and g.day == today() then extra[#extra + 1] = "today up to " .. fmt(g.dayPeak) end
      if g.peak then extra[#extra + 1] = "most " .. fmt(g.peak) .. " on " .. (g.peakAt or "?") end
      if #extra > 0 then line = line .. "\n  " .. table.concat(extra, ", ") end
    else
      line = name .. ": no player count yet"
    end
    if g.summary then line = line .. "\n  " .. score(g.summary) end
    lines[#lines + 1] = line
  end
  if #lines == 0 then return "No games set. Add Steam app IDs on the module's settings page." end
  return table.concat(lines, "\n")
end

M.commands = {
  { "steam", "spieler, players, reviews, bewertungen", "player counts and review scores of your games",
    function() return report(true) end },
}

function M.notReady()
  if #games() == 0 then return "no games set: enter Steam app IDs" end
end

function M.check()
  local list = games()
  local st = recall() or {}
  st.g = st.g or {}
  local counts, problems, newReviews = {}, {}, 0
  local listed, cards = {}, {}

  for _, game in ipairs(list) do
    listed[game.id] = true
    local g = st.g[game.id] or { since = today() }
    st.g[game.id] = g
    local name = gameName(game, g)

    local n, err = players(game.id)
    if n then
      g.players, g.at = n, nowText()
      if g.day ~= today() then g.day, g.dayPeak = today(), 0 end
      g.dayPeak = math.max(g.dayPeak or 0, n)
      sample(g, n)
      if g.peak and n > g.peak and cfg.record and n >= 100 and g.recordDay ~= today() and g.since ~= today() then
        notify{ title = name .. ": " .. fmt(n) .. " players, a new record",
                message = "The most since S3-PO started watching it (before: " .. fmt(g.peak) .. ", " .. (g.peakAt or "?") .. ").",
                tag = "chart_with_upwards_trend", buttons = buttons(game.id), card = game.id }
        g.recordDay = today()
      end
      if not g.peak or n > g.peak then g.peak, g.peakAt = n, nowText() end
      if game.above then
        if n > game.above and not g.aboveSent then
          notify{ title = name .. ": more than " .. fmt(game.above) .. " playing", message = fmt(n) .. " players right now.",
                  tag = "chart_with_upwards_trend", buttons = buttons(game.id), card = game.id }
          g.aboveSent = true
        elseif g.aboveSent and n < game.above * 0.9 then
          g.aboveSent = false   -- well below again: the next rise is told again
        end
      end
      counts[#counts + 1] = name .. " " .. fmt(n)
    else
      problems[#problems + 1] = name .. ": " .. err
    end

    if cfg.reviews then
      local pushed, why = checkReviews(game, g, name)
      if pushed then newReviews = newReviews + pushed
      else problems[#problems + 1] = name .. ": " .. why end
    end
    cards[#cards + 1] = card(game, g, name)
  end
  if screen then screen(#cards > 0 and cards or nil) end   -- the round display (firmware 0.5+)

  for id in pairs(st.g) do
    if not listed[id] then st.g[id] = nil end   -- no longer followed
  end
  remember(st)
  if newReviews > 0 then blink(2) end

  local line = #counts > 0 and table.concat(counts, " · ") or "no player counts"
  if newReviews > 0 then line = line .. ", " .. newReviews .. " new review" .. (newReviews == 1 and "" or "s") end
  if #problems > 0 then line = line .. " (" .. problems[1] .. ")" end
  status(line)
  if #counts == 0 and #problems > 0 then return false, problems[1] end
end

return M
