-- Run with Lua 5.1 or LuaJIT. Rex, curl, OpenCode, and credentials are mocked.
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
local requests, notifications, warnings, errors = {}, {}, {}, {}
local debug_logs, pending_log = {}, nil
local logs_by_level = { debug = debug_logs, warn = warnings, error = errors }
local captures, runs, capture_replies, decoded = {}, {}, {}, {}
local opencode_reply, encoded_context, captured_context
local handlers = {}
local startup_exit_code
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
io.stderr = {
  write = function(_, line)
    assert(not pending_log and line:match("^[^\r\n]+\n$"), "write one log line at a time")
    pending_log = line
  end,
  flush = function()
    local line = assert(pending_log)
    local level = line:match('^time="[%dTZ:%-]+" level=(%l+) msg="')
    local logs = assert(logs_by_level[level], "write structured logs to stderr")
    logs[#logs + 1] = line
    pending_log = nil
  end,
}
rex = {
  on = function(event, callback)
    handlers[event] = callback
  end,
  stop = function(code)
    startup_exit_code = code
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
      assert(creator == "com.superlogical.terminal")
      if method == "format" or method == "blob_read" then
        captures[#captures + 1] = { method = method, args = args }
        return capture_replies[method]
      end
      assert(method == "pwd")
      if args.session_id ~= ctx.session_id or args.block_id ~= ctx.block_id then return nil end
      return { pwd = reported_pwd }
    end,
  },
  json = {
    encode = function(embed)
      if embed.event then
        captured_context = embed
        return encoded_context
      end
      captured_embed = embed
      return encoded_embed
    end,
    decode = function(text) return decoded[text] end,
  },
  exec = function(argv, opts)
    if argv[1] == "opencode" then
      runs[#runs + 1] = { argv = argv, opts = opts, last_log = debug_logs[#debug_logs] }
      return opencode_reply, "private OpenCode diagnostic"
    end
    assert(argv[1] == "curl")
    requests[#requests + 1] = { argv = argv, opts = opts, embed = captured_embed, last_log = debug_logs[#debug_logs] }
    return reply, "private diagnostic"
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
local startup_log = 'time="1970-01-01T00:16:40Z" level=debug msg="Rex listener started"'
  .. " discord=enabled event=terminal.program_status_changed opencode=disabled\n"
assert(debug_logs[1] == startup_log, "flush a timestamped startup line without a debug flag")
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
assert(#requests == 4 and #notifications == 4 and warnings[1]:find('msg="Discord notification failed" http_status=429', 1, true))
reply = nil
emit("error", "fixture-app")
assert(#requests == 5 and #notifications == 5 and #warnings == 2)
assert(not warnings[2]:find("private diagnostic", 1, true))

local function assert_config_rejected()
  handlers, startup_exit_code = {}, nil
  local error_count = #errors
  dofile("listener.lua")
  assert(startup_exit_code == 1, "missing or malformed Discord settings must stop the listener")
  assert(next(handlers) == nil, "do not subscribe to Rex events without valid Discord settings")
  assert(#errors == error_count + 1 and errors[#errors]:find("Missing or invalid Discord configuration", 1, true))
  assert(#requests == 5 and #notifications == 5 and #captures == 0 and #runs == 0,
    "invalid configuration must not post or start local-only notifications")
end

dotenv = nil
assert_config_rejected()
env.DISCORD_BOT_TOKEN, env.DISCORD_CHANNEL_ID = "env-token", "123/subpath"
assert_config_rejected()
env.DISCORD_BOT_TOKEN, env.DISCORD_CHANNEL_ID = 'malformed"token', channel
assert_config_rejected()

env.DISCORD_BOT_TOKEN = "env-token"
reply = { ok = true, stdout = "200" }
dofile("listener.lua")
emit("done", "fixture-app")
assert(#requests == 6 and #warnings == 2, "accept settings from the environment")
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

assert(#captures == 0 and #runs == 0, "capture and OpenCode are opt-in")
dotenv = { "REX_DISCORD_OPENCODE_SUMMARIES=1" }
reported_pwd = env.HOME
dofile("listener.lua")

local function model_stdout(text, response)
  decoded[text] = response
  local function text_event(fragment)
    local escaped = fragment:gsub('[\r\n\\"]', { ["\r"] = "\\r", ["\n"] = "\\n", ["\\"] = "\\\\", ['"'] = '\\"' })
    local line = '{"type":"text","part":{"type":"text","text":"' .. escaped .. '"}}'
    decoded[line] = { type = "text", part = { type = "text", text = fragment } }
    return line .. "\n"
  end
  local step = '{"type":"step_start"}'
  decoded[step] = { type = "step_start" }
  local split = math.floor(#text / 2)
  return step .. "\n" .. text_event(text:sub(1, split)) .. text_event(text:sub(split + 1))
end

local description = "**Status:** An answer is needed.\n- Check the Rex pane."
local good_output = model_stdout([[{"description":"**Status:** An answer is needed.\n- Check the Rex pane."}]],
  { description = description })
opencode_reply = { ok = true, stdout = good_output }
encoded_context = [[{"event":{},"capture":"@fixture.txt"}]]
capture_replies.format = { content = "Old unrelated output", id = 8, total = 10000 }
capture_replies.blob_read = {
  eof = true,
  data = "Fixture question appeared.\n@fixture.txt\t" .. env.DISCORD_BOT_TOKEN .. " " .. channel .. "\027",
}

emit("working", "fixture-app")
assert(#captures == 0 and #runs == 0, "do not summarize working events")
now = now + 5
emit("blocked", "fixture-app", "Waiting for input", "Synthetic task")
assert(#requests == 16 and #runs == 1 and #captures == 2)
local format, tail = captures[1], captures[2]
assert(format.method == "format" and format.args.args.format == "text" and format.args.args.max_bytes == 3072)
assert(tail.method == "blob_read" and tail.args.args.id == 8 and tail.args.args.offset == 10000 - 3072,
  "use the latest bytes of the same snapshot, not its prefix")
for _, capture in ipairs(captures) do
  assert(capture.args.session_id == ctx.session_id and capture.args.block_id == ctx.block_id,
    "capture the event's pane, not the focused pane")
end
local event = captured_context.event
assert(event.name == event_name and event.reason == "report" and event.state == "blocked")
assert(event.app == "fixture-app" and event.title == "Synthetic task" and event.message == "Waiting for input")
assert(event.session_id == ctx.session_id and event.block_id == ctx.block_id and event.window_id == "window:example")
assert(event.record_id == "fixture/job" and event.waiting_for == "An answer" and event.progress == 25 and event.elapsed_seconds == 5)
assert(captured_context.capture == "Fixture question appeared.\n@fixture.txt (redacted) (redacted)")
local argv, opts = runs[1].argv, runs[1].opts
assert(argv[2] == "run" and argv[3] == "--standalone")
assert(arg_value(argv, "--agent") == "rex-discord-summary" and arg_value(argv, "--format") == "json")
assert(arg_value(argv, "--model") == "openai/gpt-6-luna#none")
assert(opts.timeout == 15 and opts.stderr == false and opts.env.DISCORD_BOT_TOKEN == false and opts.env.DISCORD_CHANNEL_ID == false)
assert(opts.stdin:find([["capture":"\u0040fixture.txt"]], 1, true))
for _, arg in ipairs(argv) do assert(not arg:find("fixture.txt", 1, true), "keep the prompt off argv") end
local embed = requests[16].embed
assert(embed.description == description and embed.title == "Blocked · Synthetic task")
assert(field(embed, "Elapsed") == "5s" and field(embed, "Waiting for") == "An answer")
assert(#warnings == 2, "successful summaries do not warn")

local default_dotenv = dotenv
dotenv = {
  "REX_DISCORD_OPENCODE_SUMMARIES=1",
  "REX_DISCORD_OPENCODE_PROVIDER='fixture-provider'",
  "REX_DISCORD_OPENCODE_MODEL_ID=file-model",
  "REX_DISCORD_OPENCODE_VARIANT=tuned",
  "REX_DISCORD_OPENCODE_TIMEOUT_SECONDS=20",
  "REX_DISCORD_OPENCODE_CAPTURE_BYTES=0",
}
env.REX_DISCORD_OPENCODE_MODEL_ID = "namespace/small"
env.REX_DISCORD_OPENCODE_TIMEOUT_SECONDS = "45"
dofile("listener.lua")
local captures_before = #captures
emit("done", "fixture-app")
local configured_run = runs[#runs]
assert(arg_value(configured_run.argv, "--model") == "fixture-provider/namespace/small#tuned",
  "compose provider, model ID, and variant, preferring environment values to .env")
assert(configured_run.opts.timeout == 45, "pass the configured timeout to Rex")
assert(#captures == captures_before and captured_context.capture == nil, "zero bytes disables pane capture, not summaries")
assert(requests[#requests].embed.description == description)

env.REX_DISCORD_OPENCODE_MODEL = "fixture/small#fast"
env.REX_DISCORD_OPENCODE_CAPTURE_BYTES = "16"
dofile("listener.lua")
capture_replies.blob_read = { eof = true, data = string.rep("x", 21) .. "tail" }
emit("done", "fixture-app")
assert(arg_value(runs[#runs].argv, "--model") == "fixture/small#fast", "the full selector overrides split settings")
assert(captures[#captures - 1].args.args.max_bytes == 16 and captures[#captures].args.args.offset == 10000 - 16)
assert(captured_context.capture == string.rep("x", 12) .. "tail", "use the configured capture budget")

dotenv = default_dotenv
env.REX_DISCORD_OPENCODE_MODEL_ID = nil
env.REX_DISCORD_OPENCODE_TIMEOUT_SECONDS = nil
env.REX_DISCORD_OPENCODE_CAPTURE_BYTES = nil
dofile("listener.lua")
capture_replies.blob_read = { eof = true, data = "🎉" .. string.rep("x", 3070) }
emit("done", "fixture-app")
assert(captured_context.capture == string.rep("x", 3070), "cap the capture without splitting UTF-8")
capture_replies.blob_read = nil
emit("done", "fixture-app")
assert(arg_value(runs[#runs].argv, "--model") == "fixture/small#fast")
assert(captured_context.capture == nil and requests[#requests].embed.description == description,
  "a failed capture still allows a summary from metadata alone")

local error_event = '{"type":"error"}'
decoded[error_event] = { type = "error" }
local function assert_fallback(response)
  opencode_reply = response
  local count, warning_count = #requests, #warnings
  emit("error", "fixture-app", "Fixture failure")
  assert(#requests == count + 1 and requests[#requests].embed.description == "```\nFixture failure\n```",
    "an unavailable or invalid summary must not prevent the fallback POST")
  assert(#warnings == warning_count + 1 and not warnings[#warnings]:find("private", 1, true))
end
assert_fallback(nil) -- Executable missing.
assert_fallback({ ok = false, timed_out = true })
assert_fallback({ ok = false, stdout = good_output })
assert_fallback({ ok = true, stdout = "not NDJSON" })
assert_fallback({ ok = true, stdout = good_output .. error_event .. "\n" })
assert_fallback({ ok = true, stdout = model_stdout("not a JSON response") })
assert_fallback({ ok = true, stdout = model_stdout([[{"description":" "}]], { description = " " }) })
assert_fallback({ ok = true, stdout = model_stdout([[{"description":"<@123>"}]], { description = "<@123>" }) })
local too_long = string.rep("x", 769)
assert_fallback({ ok = true, stdout = model_stdout('{"description":"' .. too_long .. '"}', { description = too_long }) })

for _, invalid in ipairs({
  { "REX_DISCORD_OPENCODE_MODEL", "--not-a-selector" },
  { "REX_DISCORD_OPENCODE_TIMEOUT_SECONDS", "0" },
  { "REX_DISCORD_OPENCODE_CAPTURE_BYTES", "3073" },
}) do
  local key, value = invalid[1], invalid[2]
  local previous = env[key]
  local before_capture, before_run, before_warn, before_post = #captures, #runs, #warnings, #requests
  env[key] = value
  dofile("listener.lua")
  emit("done", "fixture-app", "Fixture status")
  assert(#captures == before_capture and #runs == before_run, "invalid configuration must not send context to OpenCode")
  assert(#warnings == before_warn + 1 and warnings[#warnings]:find(key, 1, true), "identify the invalid setting")
  assert(#requests == before_post + 1 and requests[#requests].embed.description == "```\nFixture status\n```",
    "invalid OpenCode settings must not prevent Discord delivery")
  env[key] = previous
end

env.REX_DISCORD_OPENCODE_SUMMARIES = "0"
dofile("listener.lua")
local capture_count, run_count = #captures, #runs
local debug_start = #debug_logs
emit("done", "fixture-app", "Done without a model")
assert(#captures == capture_count and #runs == run_count, "environment settings override .env")
assert(requests[#requests].embed.description == "```\nDone without a model\n```")
assert(table.concat(debug_logs, "", debug_start + 1):find('msg="OpenCode skipped; using the reported Rex status" reason=disabled', 1, true),
  "explain why there was no agent call")

debug_start = #debug_logs
env.REX_DISCORD_OPENCODE_SUMMARIES = "1"
capture_replies.format = { content = "private-capture " .. env.DISCORD_BOT_TOKEN .. " " .. channel }
opencode_reply = { ok = true, stdout = good_output }
dofile("listener.lua")
handlers[event_name](ctx, {})
emit("working", "fixture-app")
emit("done", "fixture-app", "private-status", "private-title")

local function expect_debug(fragment, after)
  for i = (after or 0) + 1, #debug_logs do
    if debug_logs[i]:find(fragment, 1, true) then return i end
  end
  error("missing debug line: " .. fragment)
end

local last_log = debug_start
for _, fragment in ipairs({
  'msg="Rex listener started" discord=enabled event=terminal.program_status_changed opencode=enabled',
  'msg="Rex event ignored" reason="missing status record"',
  'msg="Rex status observed (no notification)" state=working',
  'msg="Rex status received" event=terminal.program_status_changed state=done',
  'msg="Capturing recent Rex pane text"',
  'msg="Rex capture ready" bytes=' .. #captured_context.capture,
  'msg="Running OpenCode summary" agent=rex-discord-summary',
  'msg="OpenCode summary accepted" bytes=' .. #description,
  'msg="Sending Discord POST"',
  'msg="Discord POST succeeded" http_status=200',
}) do
  last_log = expect_debug(fragment, last_log)
end
assert(runs[#runs].last_log:find("Running OpenCode summary", 1, true), "flush the agent log before starting OpenCode")
assert(requests[#requests].last_log:find("Sending Discord POST", 1, true), "flush the sending log before starting curl")

capture_replies.format = nil
opencode_reply = { ok = false, timed_out = true }
reply = { ok = true, stdout = "429" }
emit("error", "fixture-app", "private-status")
last_log = expect_debug("Rex capture unavailable or empty", last_log)
last_log = expect_debug('msg="OpenCode summary failed" reason="timed out"', last_log)
expect_debug("Sending Discord POST", last_log)
assert(warnings[#warnings]:find("http_status=429", 1, true), "HTTP failures still warn")
local trace = table.concat(debug_logs) .. table.concat(warnings) .. table.concat(errors)
for _, sensitive in ipairs({
  token, env.DISCORD_BOT_TOKEN, channel, ctx.session_id, ctx.block_id,
  'malformed"token', "123/subpath",
  "private-capture", "private-status", "private-title", description, "private OpenCode diagnostic",
}) do
  assert(not trace:find(sensitive, 1, true), "logs must not disclose event or request content")
end

dotenv[#dotenv + 1] = "REX_DISCORD_DEBUG=1"
env.REX_DISCORD_DEBUG = "0"
last_log = #debug_logs
local warning_count = #warnings
dofile("listener.lua")
emit("done", "fixture-app")
assert(#debug_logs == last_log and not pending_log, "the environment can turn off debug logs configured in .env")
assert(#warnings > warning_count, "turning off debug logs does not suppress warnings")

print("listener tests passed")
