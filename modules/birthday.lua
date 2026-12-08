-- Birthdays: a list of birthdays you keep from your phone, and reminders for them.
--
-- Add one by sending a command with the name and the date, in any order:
--   birthday Anna 24.03.          birthday add 24.3.1990 Anna Maier
--   geburtstag Opa 1952-11-02     bday 24/03 Anna
-- With a year S3-PO also says how old they turn. "birthday" alone lists the next ones,
-- "birthday remove Anna" takes one out again. Adding a name that's already there
-- changes its date.
--
-- Reminders: one push a week before (the number of days is a setting) and one on the
-- day, from the hour you set. Several birthdays on the same day come in one push.
-- Someone born on 29 February is remembered on 28 February in other years.
--
-- The list lives in S3-PO's flash (remember/recall), so it survives restarts and updates.

local M = {
  key = "birthday",
  name = "Birthdays",
  version = "1.0.0",
  about = "Keeps a list of birthdays you add from your phone (\"birthday Anna 24.03.\") and reminds you a week before and on the day.",
  order = 8,          -- asked before the other modules, so a name in the message can't trigger them
  every = 30,
  minEvery = 5,
  settings = {
    { "hour", "Remind from (hour)", 9, range = { 0, 23 } },
    { "before", "Early reminder (days before)", 7, range = { 0, 60 }, hint = "0 = no early reminder" },
    { "onday", "Remind on the day", true },
    { "loud", "Loud on the day (priority 4)", false },
  },
}

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local MONTH_DAYS = { 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

-- The list: { { name = "Anna", d = 24, m = 3, y = 1990 }, ... } (y is optional)
local function loadList()
  local s = recall()
  return type(s) == "table" and type(s.list) == "table" and s.list or {}
end

local function save(list)
  remember({ list = list })
end

local function leap(y) return y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0) end

-- The next date (today or later) of a birthday, as "YYYY-MM-DD", and the year it falls in.
local function nextDate(b, from)
  local year = tonumber(from:sub(1, 4))
  for y = year, year + 1 do
    local d = b.d
    if b.m == 2 and d == 29 and not leap(y) then d = 28 end
    local iso = string.format("%04d-%02d-%02d", y, b.m, d)
    if iso >= from then return iso, y end
  end
end

local function dayMonth(b)
  return b.d .. " " .. MONTHS[b.m] .. (b.y and (" " .. b.y) or "")
end

-- "Anna turns 36" or "Anna's birthday"
local function who(b, year)
  if b.y and year > b.y then return b.name .. " turns " .. (year - b.y) end
  return b.name .. "'s birthday"
end

-- Finds a date in the words of a message. Returns day, month, year (or nil) and the
-- message without the date.
local function parseDate(text)
  local patterns = {
    { "(%d%d%d%d)%-(%d%d?)%-(%d%d?)%f[%D]", function(a, b, c) return c, b, a end },   -- 1990-03-24
    { "(%d%d?)[%./](%d%d?)[%./](%d%d%d%d)%f[%D]", function(a, b, c) return a, b, c end }, -- 24.03.1990, 24/3/1990
    { "(%d%d?)[%./](%d%d?)%f[%D]%.?", function(a, b) return a, b, nil end },            -- 24.03. 24.3 24/03
  }
  for _, p in ipairs(patterns) do
    local s, e, a, b, c = text:find("%f[%d]" .. p[1])
    if s then
      local d, m, y = p[2](a, b, c)
      local name = (text:sub(1, s - 1) .. " " .. text:sub(e + 1)):gsub("%s+", " ")
      name = trim(name):gsub("^[,;:%-]+", ""):gsub("[,;:%-]+$", "")
      return tonumber(d), tonumber(m), tonumber(y), trim(name)
    end
  end
end

local function find(list, name)
  local low = name:lower()
  for i, b in ipairs(list) do
    if b.name:lower() == low then return i end
  end
end

local function upcoming(list)
  local t = today()
  local out = {}
  for _, b in ipairs(list) do
    local iso, year = nextDate(b, t)
    out[#out + 1] = { b = b, iso = iso, year = year, days = daysBetween(t, iso) }
  end
  table.sort(out, function(x, y)
    if x.iso ~= y.iso then return x.iso < y.iso end
    return x.b.name:lower() < y.b.name:lower()
  end)
  return out
end

local function inDays(n)
  if n == 0 then return "today" end
  if n == 1 then return "tomorrow" end
  return "in " .. n .. " days"
end

local function listText()
  local list = loadList()
  if #list == 0 then
    return "No birthdays yet. Add one with \"birthday <name> <date>\", e.g. \"birthday Anna 24.03.1990\"."
  end
  local lines = {}
  for _, u in ipairs(upcoming(list)) do
    lines[#lines + 1] = dateLabel(u.iso) .. ": " .. who(u.b, u.year) .. " (" .. inDays(u.days) .. ")"
  end
  return table.concat(lines, "\n")
end

local function add(name, d, m, y)
  if name == "" then return "Whose birthday is it? E.g. \"birthday Anna 24.03.\"" end
  if #name > 40 then return "That name is too long (40 letters at most)." end
  if not m or m < 1 or m > 12 or d < 1 or d > MONTH_DAYS[m] then
    return "That's not a date I know. Try \"24.03.\", \"24.03.1990\" or \"1990-03-24\"."
  end
  if y and (y < 1900 or y > tonumber(today():sub(1, 4))) then
    return "The year " .. y .. " doesn't look right. Leave it out if you don't know it."
  end
  if y and m == 2 and d == 29 and not leap(y) then return y .. " had no 29 February." end
  local list = loadList()
  local i = find(list, name)
  local b = { name = name, d = d, m = m, y = y }
  local changed = i ~= nil
  if i then list[i] = b else
    if #list >= 300 then return "The list is full (300 birthdays)." end
    list[#list + 1] = b
  end
  save(list)
  local iso, year = nextDate(b, today())
  local n = daysBetween(today(), iso)
  return (changed and "Changed: " or "Added: ") .. b.name .. ", " .. dayMonth(b) .. ". " ..
         (b.y and (b.name .. " turns " .. (year - b.y) .. " ") or "Next birthday ") .. inDays(n) .. "."
end

local function remove(name)
  if name == "" then return "Whose birthday should I remove? E.g. \"birthday remove Anna\"." end
  local list = loadList()
  local i = find(list, name)
  if not i then return "There's no birthday for \"" .. name .. "\". Send \"birthday\" for the list." end
  local b = table.remove(list, i)
  save(list)
  return "Removed " .. b.name .. " (" .. dayMonth(b) .. ")."
end

-- "birthday ...": list, add or remove, from the words after the command word.
local function command(text)
  local rest = trim(text:gsub("^%s*%S+", "", 1))               -- drop the command word
  local first = (rest:match("^(%S+)") or ""):lower()
  if first == "add" or first == "new" or first == "neu" then
    rest = trim(rest:gsub("^%S+", "", 1))
  elseif first == "remove" or first == "delete" or first == "del" or first == "rm" or
         first == "lösche" or first == "lösch" or first == "entferne" or first == "loesche" then
    return remove(trim(rest:gsub("^%S+", "", 1)))
  elseif first == "list" or first == "liste" or first == "all" or first == "alle" then
    rest = ""
  end
  if rest == "" then return listText() end
  local d, m, y, name = parseDate(rest)
  if not d then
    return "I need a name and a date, e.g. \"birthday Anna 24.03.\" or \"birthday Anna 24.03.1990\"."
  end
  return add(name, d, m, y)
end

M.commands = {
  { "birthday", "birthdays, geburtstag, bday, cumple",
    "birthdays: \"birthday\" lists them, \"birthday Anna 24.03.1990\" adds one, \"birthday remove Anna\"",
    command },
}

-- "Anna (36), Ben and Carla (5)"
local function names(items)
  local out = {}
  for _, u in ipairs(items) do
    local b = u.b
    out[#out + 1] = b.name .. ((b.y and u.year > b.y) and (" (" .. (u.year - b.y) .. ")") or "")
  end
  if #out == 1 then return out[1] end
  return table.concat(out, ", ", 1, #out - 1) .. " and " .. out[#out]
end

function M.check()
  local list = loadList()
  if #list == 0 then
    status("no birthdays yet")
    return
  end
  local t = today()
  local up = upcoming(list)
  if hour() >= cfg.hour then
    local onDay, early = {}, {}
    for _, u in ipairs(up) do
      if u.days == 0 and cfg.onday and isNew("day " .. u.iso .. " " .. u.b.name:lower()) then
        onDay[#onDay + 1] = u
      elseif cfg.before > 0 and u.days == cfg.before and isNew("before " .. u.iso .. " " .. u.b.name:lower()) then
        early[#early + 1] = u
      end
    end
    if #onDay > 0 then
      local title = #onDay == 1 and ("Today: " .. who(onDay[1].b, onDay[1].year) .. "!") or "Birthdays today"
      notify{
        title = title,
        message = (#onDay == 1 and "" or names(onDay) .. ".\n") .. "Don't forget to congratulate!",
        tag = "birthday",
        priority = cfg.loud and 4 or 3,
      }
    end
    if #early > 0 then
      local when = dateLabel(early[1].iso)
      local span = cfg.before == 7 and "in a week" or ("in " .. cfg.before .. " days")
      notify{
        title = (#early == 1 and who(early[1].b, early[1].year) or "Birthdays") .. " " .. span,
        message = (#early == 1 and "" or names(early) .. ".\n") .. "On " .. when .. ". Time to think of a present.",
        tag = "gift",
        buttons = { { "All birthdays", cmd = "birthday" } },
      }
    end
  end
  local n = up[1]
  status(#list .. (#list == 1 and " birthday" or " birthdays") .. ", next: " .. n.b.name .. " " .. inDays(n.days))
end

return M
