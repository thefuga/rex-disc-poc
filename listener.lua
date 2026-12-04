-- Run from a local Rex pane: rex do ./listener.lua --all
-- --all follows every session on that Rex server, not other hosts.
-- Keep stdout attached to the Rex pane so it handles the OSC notification.
local reportable = { done = true, error = true, blocked = true }

rex.on("terminal.program_status_changed", function(ctx, ev)
  local record = ev.record
  if type(record) ~= "table" or not reportable[record.state] then
    return
  end

  local app = record.app
  if type(app) ~= "string" or #app > 32 or not app:match("^[A-Za-z0-9_.+%-]+$") then
    app = "program"
  end

  local body = string.format("%s reported %s (%s)", app, record.state, ctx.block_id)
  io.write("\027]777;notify;Rex program status;" .. body .. "\007")
  io.flush()
end)
