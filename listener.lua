-- Run from this directory in a Rex pane: rex do ./listener.lua --all
-- --all follows every session on that Rex server, not other hosts.
-- Keep stdout attached to the Rex pane so it handles the OSC notification.
-- Discord needs curl and the credentials named in .env.example (environment or .env).
local event_name = "terminal.program_status_changed"
local statuses = {
  done = { label = "Done", color = 0x57F287 },
  error = { label = "Failed", color = 0xED4245 },
  blocked = { label = "Blocked", color = 0xF0B232 },
}
local waiting_for = { permission = "Approval", question = "An answer", auth = "Authentication" }

local function discord_config()
  local config = {}
  local file = io.open(".env", "r")
  if file then
    for line in file:lines() do
      local key, value = line:match("^%s*([A-Z_]+)%s*=%s*(.-)%s*$")
      if key == "DISCORD_BOT_TOKEN" or key == "DISCORD_CHANNEL_ID" then
        local quote = value:sub(1, 1)
        if (quote == '"' or quote == "'") and value:sub(-1) == quote then
          value = value:sub(2, -2)
        end
        config[key] = value
      end
    end
    file:close()
  end

  local function setting(key)
    local value = os.getenv(key)
    if value and value ~= "" then return value end
    return config[key] or ""
  end

  local token = setting("DISCORD_BOT_TOKEN")
  local channel_id = setting("DISCORD_CHANNEL_ID")
  if not token:match("^[A-Za-z0-9_.%-]+$") or not channel_id:match("^[0-9]+$") or #channel_id > 20 then
    rex.log("warn", "Discord notifications disabled: check DISCORD_BOT_TOKEN and DISCORD_CHANNEL_ID in .env or the environment.")
    return
  end
  return token, channel_id
end

local token, channel_id = discord_config()

local function clean_line(text, limit)
  if type(text) ~= "string" then return end

  -- Keep user-supplied text on one line, without controls or bidi overrides.
  text = text:gsub("%c", " "):gsub("\194[\128-\159]", " ")
  text = text:gsub("\226\128[\142\143\170-\174]", ""):gsub("\226\129[\166-\169]", "")
  text = text:match("^%s*(.-)%s*$")
  if text == "" then return end

  if #text > limit then
    local cutoff = limit - 3 -- Leave room for the ellipsis, backing up to a UTF-8 boundary.
    while cutoff > 0 and text:sub(cutoff + 1, cutoff + 1):match("[\128-\191]") do
      cutoff = cutoff - 1
    end
    text = text:sub(1, cutoff) .. "…"
  end
  return text
end

local function format_status_message(text)
  text = clean_line(text, 512)
  if not text then return end
  -- Break any backtick fence in the report with zero-width spaces.
  return "```\n" .. text:gsub("```", "``\226\128\139`\226\128\139") .. "\n```"
end

local function escape_label(text)
  return (text:gsub("([\\`*_~|%[%]<>])", "\\%1"))
end

local function location(ctx)
  if not ctx.session_id then return end
  local view = rex.session.view { session_id = ctx.session_id }
  if not view then return end

  local session = clean_line(view.label, 64)
  for position, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      for _, block in ipairs(layer.blocks or {}) do
        if block.block_id == ctx.block_id then
          local tab = clean_line(window.label, 64)
          if not tab or tab:match("^Window [0-9a-fA-F]+$") then tab = "Tab " .. position end
          return escape_label(session and (session .. " › " .. tab) or tab), window.window_id
        end
      end
    end
  end
  return session and escape_label(session)
end

local function working_directory(ctx)
  if not ctx.session_id or not ctx.block_id then return end
  local result = rex.block.call("com.superlogical.terminal", "pwd", {
    session_id = ctx.session_id,
    block_id = ctx.block_id,
  })
  local path = result and result.pwd
  if type(path) ~= "string" then return end

  -- OSC 7 reports a file URL. Show the path without its host or URL encoding.
  if path:sub(1, 7) == "file://" then
    path = path:match("^file://[^/?#]*(/[^?#]*)$")
    if not path then return end
    path = path:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
  end
  if path:sub(1, 1) ~= "/" then return end

  local home = (os.getenv("HOME") or ""):gsub("/+$", "")
  if home ~= "" then
    if path == home then
      path = "~"
    elseif path:sub(1, #home + 1) == home .. "/" then
      path = "~" .. path:sub(#home + 1)
    end
  end
  path = clean_line(path, 256)
  return path and escape_label(path)
end

-- Observe runs without posting working reports. Keep memory bounded if a start
-- never gets a matching end (for example when a pane closes).
local starts = {}
local function find_start(ctx, id)
  for i, start in ipairs(starts) do
    if start.session == ctx.session_id and start.block == ctx.block_id and start.record == id then
      return i
    end
  end
end

local function observe_status(ctx, ev)
  if not token or not ctx.session_id or not ctx.block_id or type(ev.id) ~= "string" then return end
  local state = ev.record.state
  local index = find_start(ctx, ev.id)
  if state == "working" then
    if not index then
      if #starts >= 256 then table.remove(starts, 1) end
      starts[#starts + 1] = { session = ctx.session_id, block = ctx.block_id, record = ev.id, time = os.time() }
    end
  elseif index then
    local start = starts[index]
    if state ~= "blocked" then table.remove(starts, index) end
    local elapsed = os.difftime(os.time(), start.time)
    if elapsed >= 0 then return elapsed end
  end
end

local function format_elapsed(seconds)
  local hours = math.floor(seconds / 3600)
  local minutes = math.floor(seconds / 60) % 60
  local remainder = seconds % 60
  if hours > 0 then return string.format("%dh %dm", hours, minutes) end
  if minutes > 0 then return string.format("%dm %ds", minutes, remainder) end
  return string.format("%ds", remainder)
end

local function discord_embed(app, ctx, ev, elapsed)
  local record = ev.record
  local status = statuses[record.state]
  local fields = {}
  local function add_field(name, value, inline)
    if value then fields[#fields + 1] = { name = name, value = value, inline = inline } end
  end

  local label, window_id = location(ctx)
  add_field("Location", label)
  add_field("Working directory", working_directory(ctx))
  add_field("Elapsed", elapsed and format_elapsed(elapsed), true)
  if record.state == "blocked" then
    add_field("Waiting for", waiting_for[record.kind], true)
    local progress = record.progress
    if type(progress) == "number" and progress % 1 == 0 and progress >= 0 and progress <= 100 then
      add_field("Progress", string.format("%d%%", progress), true)
    end
  end

  local details = {}
  -- Budget for Markdown escapes as well as the raw IDs in one 1024-character field.
  local function add_detail(name, value, limit)
    if type(value) == "string" and #value <= (limit or 64) and value:match("^[A-Za-z0-9_./+:%-]+$") then
      details[#details + 1] = name .. ": " .. escape_label(value)
    end
  end
  add_detail("Event", event_name)
  add_detail("Reason", ev.reason)
  add_detail("Session ID", ctx.session_id)
  add_detail("Tab ID", window_id)
  add_detail("Block ID", ctx.block_id)
  add_detail("Record ID", ev.id == "" and "root" or ev.id, 128)
  add_field("Details", table.concat(details, " · "))

  return {
    title = status.label .. " · " .. (clean_line(record.title, 192) or app),
    color = status.color,
    description = format_status_message(record.msg),
    fields = fields,
    footer = { text = "Rex · " .. app },
  }
end

local function notify_discord(app, ctx, ev, elapsed)
  if not token then return end

  local embed = rex.json.encode(discord_embed(app, ctx, ev, elapsed))
  if not embed then
    rex.log("warn", "Discord notification failed: could not encode event metadata.")
    return
  end
  -- Rex encodes empty Lua tables as objects; Discord needs an empty array here.
  local payload = '{"embeds":[' .. embed .. '],"allowed_mentions":{"parse":[]}}'
  local curl_data = payload:gsub('[\r\n\\"]', {
    ["\r"] = "\\r", ["\n"] = "\\n", ["\\"] = "\\\\", ['"'] = '\\"',
  })
  local result = rex.exec({
    "curl", "--disable", "--silent", "--output", "/dev/null",
    "--write-out", "%{http_code}", "--connect-timeout", "3", "--max-time", "5",
    "--request", "POST", "--user-agent", "DiscordBot (https://github.com/thefuga/rex-disc-poc, 0.1)",
    "--config", "-",
    "https://discord.com/api/v10/channels/" .. channel_id .. "/messages",
  }, {
    -- Keep the token and the report text out of the command line.
    stdin = 'header = "Authorization: Bot ' .. token .. '"\n'
      .. 'header = "Content-Type: application/json"\ndata-raw = "' .. curl_data .. '"\n',
    env = { DISCORD_BOT_TOKEN = false },
    stderr = false,
    timeout = 6,
  })

  if not result then
    rex.log("warn", "Discord notification failed: could not start curl.")
  elseif not result.ok then
    local detail = result.timed_out and "timed out" or string.format("curl exited with code %d", result.code)
    rex.log("warn", "Discord notification failed: " .. detail .. ".")
  elseif not result.stdout:match("^2%d%d$") then
    local code = result.stdout:match("^%d%d%d$")
    rex.log("warn", "Discord notification failed: " .. (code and "HTTP " .. code or "missing HTTP status") .. ".")
  end
end

rex.on(event_name, function(ctx, ev)
  local record = ev.record
  if type(record) ~= "table" then return end
  local elapsed = observe_status(ctx, ev)
  if not statuses[record.state] then return end

  local app = record.app
  if type(app) ~= "string" or #app > 32 or not app:match("^[A-Za-z0-9_.+%-]+$") then
    app = "program"
  end

  local summary = string.format("%s reported %s", app, record.state)
  local body = string.format("%s (%s)", summary, ctx.block_id)
  io.write("\027]777;notify;Rex program status;" .. body .. "\007")
  io.flush()
  notify_discord(app, ctx, ev, elapsed)
end)

rex.on("terminal.program_status_removed", function(ctx, ev)
  for _, id in ipairs(ev.ids or {}) do
    local index = find_start(ctx, id)
    if index then table.remove(starts, index) end
  end
end)
