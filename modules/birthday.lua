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
--
-- CSV for editing on a PC: the module page has the list as birthdays.csv (Download), with
-- the columns Name;Day;Month;Year (year optional; 0 or a year before 1900 also means
-- unknown), kept in step with every change. Lines starting with # are ignored. Edit
-- it in Excel, LibreOffice or a text editor and upload it again: the uploaded file
-- replaces the list. Semicolons and commas both work as separators, and a column
-- "Date" with 24.03.1990 instead of Day/Month/Year too. If a line is wrong, nothing is
-- imported and S3-PO tells you which line. The download needs firmware 0.3.1; older
-- firmware can still import an uploaded CSV.

local M = {
  key = "birthday",
  name = "Birthdays",
  version = "1.1.1",
  about = "Keeps a list of birthdays you add from your phone (\"birthday Anna 24.03.\") and reminds you a week before and on the day.",
  order = 8,          -- asked before the other modules, so a name in the message can't trigger them
  every = 30,
  minEvery = 5,
  settings = {
    { "hour", "Remind from (hour)", 9, range = { 0, 23 } },
    { "before", "Early reminder (days before)", 7, range = { 0, 60 }, hint = "0 = no early reminder" },
    { "onday", "Remind on the day", true },
    { "loud", "Loud on the day (priority 4)", false },
    { "csv", "Birthday list (CSV)", "", file = "birthdays.csv",
      hint = "Download it, edit it on your PC (Name;Day;Month;Year) and upload it again: it replaces the list" },
  },
}

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local MONTH_DAYS = { 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

-- The list: { { name = "Anna", d = 24, m = 3, y = 1990 }, ... } (y is optional)
local function loadList()
  local s = recall()
  return type(s) == "table" and type(s.list) == "table" and s.list or {}
end

local function leap(y) return y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0) end

-- ---------------------------------------------------------------------------
-- CSV: Name;Day;Month;Year, with a BOM so Excel reads umlauts, sorted by date.
-- Lines whose name starts with # are ignored, like the example line under the header.
local EXAMPLE = "# Example (lines starting with # are ignored);24;3;1990"
local function csvField(s)
  s = tostring(s)
  if s:find('[;,"\r\n]') then return '"' .. s:gsub('"', '""') .. '"' end
  return s
end

local function toCsv(list)
  local sorted = {}
  for _, b in ipairs(list) do sorted[#sorted + 1] = b end
  table.sort(sorted, function(x, y)
    if x.m ~= y.m then return x.m < y.m end
    if x.d ~= y.d then return x.d < y.d end
    return x.name:lower() < y.name:lower()
  end)
  local lines = { "\239\187\191Name;Day;Month;Year", EXAMPLE }
  for _, b in ipairs(sorted) do
    lines[#lines + 1] = csvField(b.name) .. ";" .. b.d .. ";" .. b.m .. ";" .. (b.y or "")
  end
  return table.concat(lines, "\r\n") .. "\r\n"
end

-- One CSV line into its fields ("a;\"b;c\";d" -> a, b;c, d).
local function csvLine(line, sep)
  local out, i, n = {}, 1, #line
  while i <= n + 1 do
    if line:sub(i, i) == '"' then
      local s, j = "", i + 1
      while j <= n do
        local c = line:sub(j, j)
        if c == '"' and line:sub(j + 1, j + 1) == '"' then s, j = s .. '"', j + 2
        elseif c == '"' then j = j + 1 break
        else s, j = s .. c, j + 1 end
      end
      out[#out + 1] = trim(s)
      local k = line:find(sep, j, true)
      i = k and k + 1 or n + 2
    else
      local k = line:find(sep, i, true)
      out[#out + 1] = trim(line:sub(i, k and k - 1 or n))
      i = k and k + 1 or n + 2
    end
  end
  return out
end

local function save(list)
  remember({ list = list })
  if saveFile then saveFile("csv", toCsv(list)) end   -- firmware 0.3.1+: the CSV to download
end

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

-- What's wrong with a birthday, or nil.
local function problem(name, d, m, y)
  if #name > 40 then return "That name is too long (40 letters at most)." end
  if not (d and m) or m < 1 or m > 12 or d < 1 or d > MONTH_DAYS[m] then
    return "That's not a date I know. Try \"24.03.\", \"24.03.1990\" or \"1990-03-24\"."
  end
  if y and (y < 1900 or y > tonumber(today():sub(1, 4))) then
    return "The year " .. y .. " doesn't look right. Leave it out if you don't know it."
  end
  if y and m == 2 and d == 29 and not leap(y) then return y .. " had no 29 February." end
end

local function add(name, d, m, y)
  if name == "" then return "Whose birthday is it? E.g. \"birthday Anna 24.03.\"" end
  local why = problem(name, d, m, y)
  if why then return why end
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

-- An uploaded CSV: the whole new list, or nil and what's wrong (with the line).
local function parseCsv(text)
  text = text:gsub("^\239\187\191", "")
  local first = text:match("^[^\r\n]*") or ""
  local sep = first:find(";", 1, true) and ";" or (first:find("\t", 1, true) and "\t" or ",")
  local list, seen, errors, n = {}, {}, {}, 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    line = line:gsub("\r$", "")
    local f = csvLine(line, sep)
    local name = f[1] or ""
    local rest = trim(table.concat(f, " ", 2))
    if (name ~= "" or rest ~= "") and name:sub(1, 1) ~= "#" then
      local d, m, y
      if tonumber(f[2]) and tonumber(f[3]) then                   -- Name;Day;Month;Year
        d, m = math.tointeger(tonumber(f[2])), math.tointeger(tonumber(f[3]))
        y = math.tointeger(tonumber(f[4] or ""))
      else                                                       -- Name;24.03.1990
        d, m, y = parseDate(f[2] or "")
      end
      -- No year, or a placeholder like 0, 1000 or 1604 (as phone contacts use): unknown
      if y and y < 1900 then y = nil end
      local why
      if n == 1 and not d then why = nil                         -- the header
      elseif name == "" then why = "no name"
      elseif not d then why = "no date"
      elseif seen[name:lower()] then why = name .. " is in the list twice"
      else why = problem(name, d, m, y) end
      if why then
        errors[#errors + 1] = "line " .. n .. (name ~= "" and (" (" .. name .. ")") or "") .. ": " .. why
      elseif d then
        seen[name:lower()] = true
        list[#list + 1] = { name = name, d = d, m = m, y = y }
      end
    end
  end
  if #list > 300 then errors[#errors + 1] = "more than 300 birthdays" end
  if #errors > 0 then return nil, table.concat(errors, "\n", 1, math.min(#errors, 5)) end
  return list
end

local imported = nil   -- what the last upload did, pushed by the next check

-- After an upload (or a settings save): take the CSV if it says something new.
function M.settingsChanged()
  local text = fileText("csv")
  if not text then return end
  local current = loadList()
  if text == toCsv(current) then return end
  local list, err = parseCsv(text)
  if not list then
    imported = { ok = false, text = err }
    return
  end
  if toCsv(list) == toCsv(current) then
    if saveFile then saveFile("csv", toCsv(list)) end   -- same birthdays, tidier file
    return
  end
  save(list)
  imported = { ok = true, count = #list }
end

function M.check()
  if imported then
    local i = imported
    imported = nil
    if i.ok then
      notify("Birthday list imported", i.count .. (i.count == 1 and " birthday" or " birthdays") ..
             " from the CSV.", "birthday", { { "All birthdays", cmd = "birthday" } })
    else
      notify("Birthday list not imported", "The CSV has a problem, so the list stays as it was:\n" .. i.text,
             "warning")
    end
  end
  local list = loadList()
  if saveFile and not fileText("csv") then saveFile("csv", toCsv(list)) end   -- so there is one to download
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
