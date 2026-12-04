-- Run with Lua 5.1 or LuaJIT. Rex, curl, and credentials are mocked.
local ctx = { block_id = "block:example", session_id = "session:example" }
local event_name = "terminal.program_status_changed"
local now = 1000
local session_label, tab_label = "Demo project", "CI tab"
local channel = "12345678901234567890"
local token = "fixture-token"
local dotenv = {
  "# Synthetic Discord configuration",
  'DISCORD_BOT_TOKEN = "' .. token .. '"',
  "DISCORD_CHANNEL_ID='" .. channel .. "'\r",
}
local env = { HOME = "/home/example" }
local reported_pwd = "file://fixture.invalid/home/example/work/CI%20build%20%5Bdemo%5D"
local requests, notifications, warnings = {}, {}, {}
local handlers = {}
local reply = { ok = true, stdout = "200" }
local encoded_embed = [[{"title":"A \"quote\" and a \\ backslash","description":"A line\n"}]]
local captured_embed

os.getenv = function(key) return env[key] end
os.time = function() return now end
io.open = function(path, mode)
  assert(path == ".env" and mode == "r")
  if not dotenv then return nil end
  return {
    lines = function()
      local i = 0
      return function()
        i = i + 1
        return dotenv[i]
      end
    end,
    close = function() end,
  }
end
io.write = function(text) notifications[#notifications + 1] = text end
io.flush = function() end
rex = {
  on = function(event, callback)
    handlers[event] = callback
  end,
  session = {
    view = function(args)
      if args.session_id ~= ctx.session_id then return nil, "session closed" end
      return {
        label = session_label,
        active_window_id = "window:other",
        windows = {
          { window_id = "window:other", label = "Unrelated tab", layers = {} },
          { window_id = "window:example", label = tab_label, layers = {
            { blocks = { { block_id = "block:other" } } },
            { blocks = { { block_id = ctx.block_id, label = "/local/path" } } },
          } },
        },
      }
    end,
  },
  block = {
    call = function(creator, method, args)
      assert(creator == "com.superlogical.terminal" and method == "pwd")
      if args.session_id ~= ctx.session_id or args.block_id ~= ctx.block_id then return nil end
      return { pwd = reported_pwd }
    end,
  },
  json = {
    encode = function(embed)
      captured_embed = embed
      return encoded_embed
    end,
  },
  exec = function(argv, opts)
    requests[#requests + 1] = { argv = argv, opts = opts, embed = captured_embed }
    return reply, "private diagnostic"
  end,
  log = function(level, message)
    assert(level == "warn")
    warnings[#warnings + 1] = message
  end,
}

local function emit(state, app, msg, title, context, id)
  handlers[event_name](context or ctx, {
    id = id or "fixture/job",
    reason = "report",
    record = { state = state, app = app, msg = msg, kind = "question", progress = 25, title = title },
  })
end

local function arg_value(argv, flag)
  for i, arg in ipairs(argv) do
    if arg == flag then return argv[i + 1] end
  end
end

local function field(embed, name)
  for _, entry in ipairs(embed.fields) do
    if entry.name == name then return entry.value end
  end
end

dofile("listener.lua")
handlers[event_name](ctx, {})
for _, state in ipairs({ "idle", "working", "clear", "unknown" }) do
  emit(state, "fixture-app")
end
assert(#requests == 0 and #notifications == 0, "ignore non-reportable events")

local sample = 'Build "demo" \\ @everyone ```test\t' .. "\226\128\174" .. "ready"
local prefix = string.rep("a", 508)
local long_sample = prefix .. "🎉 done"
local expected_config = 'header = "Authorization: Bot ' .. token .. '"\n'
  .. 'header = "Content-Type: application/json"\n'
  .. [[data-raw = "{\"embeds\":[{\"title\":\"A \\\"quote\\\" and a \\\\ backslash\",\"description\":\"A line\\n\"}],\"allowed_mentions\":{\"parse\":[]}}"]] .. "\n"

emit("working", "fixture-app")
now = now + 60
emit("working", "fixture-app")
now = now + 192
assert(#requests == 0 and #notifications == 0, "tracking does not notify on working")

local status = { done = "Done", error = "Failed", blocked = "Blocked" }
for _, state in ipairs({ "done", "error", "blocked" }) do
  local app = state == "error" and 'bad"name' or "fixture-app"
  local summary = (state == "error" and "program" or app) .. " reported " .. state
  local count = #requests
  local title = state == "done" and " Run integration tests\t" or nil
  emit(state, app, state == "done" and sample or state == "blocked" and long_sample or nil, title)
  assert(#requests == count + 1, "expected one Discord POST for " .. state)
  assert(notifications[count + 1] == "\027]777;notify;Rex program status;" .. summary .. " (block:example)\007")
  local request = requests[count + 1]
  local embed = assert(request.embed, "expected a Discord embed for " .. state)
  local heading = title and "Run integration tests" or (state == "error" and "program" or app)
  assert(embed.title == status[state] .. " · " .. heading and type(embed.color) == "number", "show task and status in the heading")
  assert(embed.footer.text == "Rex · " .. (state == "error" and "program" or app))
  assert(field(embed, "Location") == "Demo project › CI tab", "show the event tab, not the active tab")
  local details = assert(field(embed, "Details"), "keep the same metadata in a visible Details field")
  assert(not details:find("||", 1, true), "do not wrap details in a spoiler")
  local directory = embed.fields[2]
  assert(embed.fields[1].name == "Location" and directory.name == "Working directory" and not directory.inline,
    "show the working directory on its own row directly below Location")
  assert(directory.value == "\\~/work/CI build \\[demo\\]", "decode the path, shorten HOME, and omit the hostname")
  for _, value in ipairs({ "terminal.program\\_status\\_changed", "report", ctx.session_id, ctx.block_id, "window:example", "fixture/job" }) do
    assert(details:find(value, 1, true), "keep technical metadata in Details")
    for _, entry in ipairs(embed.fields) do
      if entry.value ~= details then assert(not entry.value:find(value, 1, true)) end
    end
  end
  if state == "done" then
    assert(embed.description == '```\nBuild "demo" \\ @everyone ``\226\128\139`\226\128\139test ready\n```')
    assert(field(embed, "Elapsed") == "4m 12s", "measure from the first working report")
  elseif state == "error" then
    assert(embed.description == nil, "omit an absent status message")
    assert(not field(embed, "Elapsed"), "omit elapsed after the run ends")
  else
    assert(embed.description == "```\n" .. prefix .. "…\n```", "shorten text at a UTF-8 boundary")
    assert(field(embed, "Waiting for") == "An answer" and field(embed, "Progress") == "25%")
  end
  assert(#embed.fields == ({ done = 4, error = 3, blocked = 5 })[state], "only send allowlisted metadata")
  local argv, opts = request.argv, request.opts
  assert(argv[1] == "curl" and argv[2] == "--disable")
  assert(arg_value(argv, "--request") == "POST")
  assert(argv[#argv] == "https://discord.com/api/v10/channels/" .. channel .. "/messages")
  assert(arg_value(argv, "--config") == "-")
  assert(opts.stdin == expected_config, "encode the embed and disable mentions in the curl config")
  assert(opts.env.DISCORD_BOT_TOKEN == false, "do not pass the token in the curl environment")
  for _, arg in ipairs(argv) do
    assert(not arg:find(token, 1, true), "do not pass the token in curl arguments")
    assert(not arg:find('"embeds"', 1, true), "do not pass the message in curl arguments")
  end
end
assert(#warnings == 0, "successful POSTs do not warn")

reply = { ok = true, stdout = "429" }
emit("done", "fixture-app")
assert(#requests == 4 and #notifications == 4 and warnings[1]:find("HTTP 429", 1, true))
reply = nil
emit("error", "fixture-app")
assert(#requests == 5 and #notifications == 5 and #warnings == 2)
assert(not warnings[2]:find("private diagnostic", 1, true))

dotenv = nil
dofile("listener.lua")
emit("done", "fixture-app")
assert(#requests == 5 and #notifications == 6 and #warnings == 3, "missing settings leave local notifications enabled")

env.DISCORD_BOT_TOKEN, env.DISCORD_CHANNEL_ID = "env-token", "123/subpath"
dofile("listener.lua")
emit("done", "fixture-app")
assert(#requests == 5 and #notifications == 7 and #warnings == 4, "reject a non-numeric channel ID")

env.DISCORD_CHANNEL_ID = channel
reply = { ok = true, stdout = "200" }
dofile("listener.lua")
emit("done", "fixture-app")
assert(#requests == 6 and #warnings == 4, "accept settings from the environment")
assert(requests[6].opts.stdin:find('header = "Authorization: Bot env-token"\n', 1, true) == 1)

handlers[event_name]({ block_id = ctx.block_id }, {
  id = string.rep("x", 129),
  reason = "unexpected `markup`",
  record = { state = "done", app = "fixture-app", msg = " \t " },
})
assert(#requests == 7 and #requests[7].embed.fields == 1 and requests[7].embed.description == nil,
  "omit absent or malformed metadata and still deliver the event")

emit("working", "fixture-app")
now = now + 10
emit("blocked", "fixture-app", nil, nil, { block_id = ctx.block_id, session_id = "session:other" })
assert(not field(requests[8].embed, "Elapsed") and not field(requests[8].embed, "Location"),
  "do not borrow a run or location from another session")
assert(not field(requests[8].embed, "Working directory"), "omit a working directory if the lookup fails")
emit("blocked", "fixture-app", nil, nil, nil, "fixture/other-job")
assert(not field(requests[9].embed, "Elapsed"), "do not borrow the start from another record")
emit("blocked", "fixture-app")
assert(field(requests[10].embed, "Elapsed") == "10s", "a blocked notification can show the time so far")
handlers["terminal.program_status_removed"](ctx, { ids = { "fixture/job" } })
emit("done", "fixture-app")
assert(not field(requests[11].embed, "Elapsed"), "do not reuse the start of a removed record")

session_label, tab_label = "Demo *project*\t", "Window 89abcdef"
emit("done", "fixture-app")
assert(field(requests[12].embed, "Location") == "Demo \\*project\\* › Tab 2",
  "escape Markdown in labels and keep ID-based default tab names out of the visible location")

reported_pwd = "/home/example-other/work"
emit("done", "fixture-app")
assert(field(requests[13].embed, "Working directory") == reported_pwd, "keep a plain path outside HOME unchanged")
reported_pwd = env.HOME
emit("done", "fixture-app")
assert(field(requests[14].embed, "Working directory") == "\\~", "shorten the home directory itself")
reported_pwd = nil
emit("done", "fixture-app")
assert(not field(requests[15].embed, "Working directory"), "omit the field when the pane has not reported a path")

print("listener tests passed")
