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
local terminal = "com.superlogical.terminal"

local function load_settings()
  local config = {}
  local file = io.open(".env", "r")
  if file then
    for line in file:lines() do
      local key, value = line:match("^%s*([A-Z_]+)%s*=%s*(.-)%s*$")
      if key == "DISCORD_BOT_TOKEN" or key == "DISCORD_CHANNEL_ID"
        or key == "REX_DISCORD_OPENCODE" or key == "REX_DISCORD_OPENCODE_MODEL" or key == "REX_DISCORD_DEBUG" then
        local quote = value:sub(1, 1)
        if (quote == '"' or quote == "'") and value:sub(-1) == quote then
          value = value:sub(2, -2)
        end
        config[key] = value
      end
    end
    file:close()
  end

  return function(key)
    local value = os.getenv(key)
    if value and value ~= "" then return value end
    return config[key] or ""
  end
end

local setting = load_settings()
local debug_enabled = setting("REX_DISCORD_DEBUG") == "1"

local function debug_log(format, ...)
  if debug_enabled then
    -- rex do hides the debug level at normal verbosity.
    rex.log("info", "[rex-disc-poc debug] " .. string.format(format, ...))
  end
end

local function discord_config()
  local token = setting("DISCORD_BOT_TOKEN")
  local channel_id = setting("DISCORD_CHANNEL_ID")
  if not token:match("^[A-Za-z0-9_.%-]+$") or not channel_id:match("^[0-9]+$") or #channel_id > 20 then
    rex.log("warn", "Discord notifications disabled: check DISCORD_BOT_TOKEN and DISCORD_CHANNEL_ID in .env or the environment.")
    return
  end
  return token, channel_id
end

local token, channel_id = discord_config()
local model
if token and setting("REX_DISCORD_OPENCODE") == "1" then
  local configured = setting("REX_DISCORD_OPENCODE_MODEL")
  model = configured ~= "" and configured or "openai/gpt-6-luna#none"
end

local function clean_text(text, multiline)
  if type(text) ~= "string" then return end

  -- Drop controls and bidi overrides, preserving line breaks only where needed.
  local controls = multiline and "[%z\1-\9\11-\31\127]" or "%c"
  text = text:gsub(controls, " "):gsub("\194[\128-\159]", " ")
  text = text:gsub("\226\128[\142\143\170-\174]", ""):gsub("\226\129[\166-\169]", "")
  text = text:match("^%s*(.-)%s*$")
  if text ~= "" then return text end
end

local function clean_line(text, limit)
  text = clean_text(text)
  if not text then return end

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
  local result = rex.block.call(terminal, "pwd", {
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

local function redact_discord_credentials(text)
  if not text then return end
  local token_pattern = token:gsub("(%W)", "%%%1")
  return (text:gsub(token_pattern, "(redacted)"):gsub(channel_id, "(redacted)"))
end

local capture_limit = 3072
local function pane_capture(ctx)
  if not ctx.session_id or not ctx.block_id then return end

  -- Use the same Rex server and event pane, never the listener's focused pane.
  local snapshot = rex.block.call(terminal, "format", {
    session_id = ctx.session_id,
    block_id = ctx.block_id,
    args = { format = "text", trim = true, unwrap = true, max_bytes = capture_limit },
  })
  if not snapshot then return end
  local text = snapshot.content
  if snapshot.id then
    if snapshot.id == 0 or type(snapshot.total) ~= "number" then return end
    -- A partial format reply contains the oldest output. Fetch the tail of
    -- that same snapshot instead of reading every page of scrollback.
    local tail = rex.block.call(terminal, "blob_read", {
      session_id = ctx.session_id,
      block_id = ctx.block_id,
      args = { id = snapshot.id, offset = math.max(0, snapshot.total - capture_limit), max_bytes = capture_limit * 6 },
    })
    if not tail or not tail.eof then return end
    text = tail.data
  end

  text = redact_discord_credentials(clean_text(text, true))
  if not text then return end
  local start = math.max(1, #text - capture_limit + 1)
  while text:sub(start, start):match("[\128-\191]") do start = start + 1 end
  return clean_text(text:sub(start), true)
end

local function summary_description(stdout)
  if type(stdout) ~= "string" or #stdout > 32768 then return end

  local parts = {}
  for line in stdout:gmatch("[^\r\n]+") do
    local event = rex.json.decode(line)
    if type(event) ~= "table" or type(event.type) ~= "string"
      or event.type == "error" or event.type == "tool_use" then return end
    if event.type == "text" then
      if type(event.part) ~= "table" or event.part.type ~= "text" or type(event.part.text) ~= "string" then return end
      parts[#parts + 1] = event.part.text
    end
  end

  local response = rex.json.decode(table.concat(parts))
  if type(response) ~= "table" or type(response.description) ~= "string" then return end
  for key in pairs(response) do
    if key ~= "description" then return end
  end

  local description = redact_discord_credentials(clean_text(response.description, true))
  if not description or #description > 768 or description:find("[@<>%[%]]")
    or description:find("```", 1, true) or description:find("~~~", 1, true)
    or description:find("://", 1, true) or description:lower():find("www.", 1, true) then return end
  local _, breaks = description:gsub("\n", "")
  if breaks <= 4 then return description end
end

local function summarize(ctx, metadata)
  for key, value in pairs(metadata) do
    if type(value) == "string" then metadata[key] = redact_discord_credentials(value) end
  end
  debug_log("Capturing recent Rex pane text.")
  local capture = pane_capture(ctx)
  if capture then
    debug_log("Rex capture ready (%d bytes).", #capture)
  else
    debug_log("Rex capture unavailable or empty; using event metadata only.")
  end
  local data = rex.json.encode({ event = metadata, capture = capture })
  local failure = "could not encode prompt context"
  if data then
    debug_log("Running OpenCode summary.")
    local result = rex.exec({
      "opencode", "run", "--standalone", "--format", "json",
      "--agent", "rex-discord-summary", "--model", model, "--title", "Rex Discord status",
    }, {
      -- Keep context off the command line and avoid @file-style prompt references.
      stdin = "Summarize this Rex report (JSON data):\n" .. data:gsub("@", "\\u0040"),
      env = { DISCORD_BOT_TOKEN = false, DISCORD_CHANNEL_ID = false },
      stderr = false,
      timeout = 15,
    })
    if not result then
      failure = "could not start OpenCode"
    elseif result.timed_out then
      failure = "timed out"
    elseif not result.ok then
      failure = type(result.code) == "number" and string.format("exit code %d", result.code) or "process failed"
    else
      local description = summary_description(result.stdout)
      if description then
        debug_log("OpenCode summary accepted (%d bytes).", #description)
        return description
      end
      failure = "invalid summary output"
    end
  end
  debug_log("OpenCode summary failed: %s.", failure)
  rex.log("warn", "OpenCode summary unavailable; using the reported Rex status.")
end

local function discord_embed(app, ctx, ev, elapsed)
  local record = ev.record
  local status = statuses[record.state]
  local title = clean_line(record.title, 192)
  local fields = {}
  local function add_field(name, value, inline)
    if value then fields[#fields + 1] = { name = name, value = value, inline = inline } end
  end

  local label, window_id = location(ctx)
  add_field("Location", label)
  add_field("Working directory", working_directory(ctx))
  add_field("Elapsed", elapsed and format_elapsed(elapsed), true)
  local wait, progress
  if record.state == "blocked" then
    wait = waiting_for[record.kind]
    add_field("Waiting for", wait, true)
    local reported = record.progress
    if type(reported) == "number" and reported % 1 == 0 and reported >= 0 and reported <= 100 then
      progress = reported
      add_field("Progress", string.format("%d%%", reported), true)
    end
  end

  local metadata = {
    app = app, state = record.state, title = title, message = clean_line(record.msg, 1024),
    waiting_for = wait, progress = progress, elapsed_seconds = elapsed,
  }
  local details = {}
  -- Budget for Markdown escapes as well as the raw IDs in one 1024-character field.
  local function add_detail(key, name, value, limit)
    if type(value) == "string" and #value <= (limit or 64) and value:match("^[A-Za-z0-9_./+:%-]+$") then
      details[#details + 1] = name .. ": " .. escape_label(value)
      metadata[key] = value
    end
  end
  add_detail("name", "Event", event_name)
  add_detail("reason", "Reason", ev.reason)
  add_detail("session_id", "Session ID", ctx.session_id)
  add_detail("window_id", "Tab ID", window_id)
  add_detail("block_id", "Block ID", ctx.block_id)
  add_detail("record_id", "Record ID", ev.id == "" and "root" or ev.id, 128)
  add_field("Details", table.concat(details, " · "))

  return {
    title = status.label .. " · " .. (title or app),
    color = status.color,
    description = (model and summarize(ctx, metadata)) or format_status_message(record.msg),
    fields = fields,
    footer = { text = "Rex · " .. app },
  }
end

local function notify_discord(app, ctx, ev, elapsed)
  if not token then
    debug_log("Discord POST skipped: no valid Discord configuration.")
    return
  end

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
  debug_log("Sending Discord POST.")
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
  else
    debug_log("Discord POST succeeded: HTTP %s.", result.stdout)
  end
end

rex.on(event_name, function(ctx, ev)
  local record = ev.record
  if type(record) ~= "table" then
    debug_log("Rex event ignored: missing status record.")
    return
  end
  local elapsed = observe_status(ctx, ev)
  if not statuses[record.state] then
    debug_log(record.state == "working" and "Rex status observed: working (no notification)."
      or "Rex event ignored: not a reportable status.")
    return
  end
  debug_log("Rex status received: %s.", record.state)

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

debug_log("Listening for %s (Discord %s; OpenCode %s).", event_name,
  token and "enabled" or "disabled", model and "enabled" or "disabled")
