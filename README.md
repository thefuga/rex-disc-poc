# Rex to Discord proof of concept

Can a program running in a Rex terminal report that it finished, failed, or needs
attention to Discord without exposing Rex to the internet?

The experiment uses a standalone listener for Rex's
[`terminal.program_status_changed` events](https://www.superlogical.com/rex/docs/reference/events#terminal-events).
The listener turns a selected status (`done`, `error`, or `blocked`) into a short
message and sends it to one Discord channel as a dedicated bot via the
[Discord HTTP API](https://docs.discord.com/developers/resources/message#create-message).

```text
Program status → Rex terminal event → listener → Discord bot message
```

The proof is a known status change in a Rex pane appearing as a matching bot
message in Discord, without anyone relaying it by hand. The flow is one-way:
Discord does not send commands back to Rex.

## OpenCode summaries

By default, the listener sends the structured status as before and doesn't
capture terminal output. To opt in, make sure OpenCode v2 is on `PATH` and the
selected model is available to the account running the listener. From this
directory in a Rex pane, run:

```sh
REX_DISCORD_OPENCODE=1 rex do ./listener.lua
```

You can also set `REX_DISCORD_OPENCODE=1` in `.env`. The default is GPT-6 Luna
with reasoning off (`openai/gpt-6-luna#none`). Override it with
`REX_DISCORD_OPENCODE_MODEL=provider/model` in the environment or `.env`.

For each `done`, `error`, or `blocked` report, the listener sends allowlisted
event metadata and up to 3 KiB of recent plain text from the reporting pane to
the [summary agent](.opencode/agents/rex-discord-summary.md). It runs a fresh
`opencode run` with tool permissions denied. Only the validated Markdown
description goes into Discord; the title, color, and fields still come from Rex.
If capture is unavailable, OpenCode gets event metadata alone. If OpenCode
fails, times out, or returns invalid output, the original embed is sent instead.

**Enable this only for trusted panes.** Captured text can contain secrets or
unrelated output, and can be stored in OpenCode's local sessions or sent to the
model provider. Only add `--all` if every session on that Rex server is safe to
summarize. Each summary can delay the next event while the CLI runs (15s timeout).

## Smoke tests

With the listener running, pick one of these commands in a fresh Rex pane in
the same session. Keep stdout attached to the pane.

```sh
# Failed run: 160 checks, with a recap of the three failures at the end.
./emit-status.sh --state=error --app=mock-ci --title='Mock integration tests' \
  --msg='Synthetic integration suite failed.' < samples/tests-failed.txt

# Passing run: eight checks, all successful.
./emit-status.sh --state=done --app=mock-ci --title='Mock integration tests' \
  --msg='Synthetic integration suite finished.' < samples/tests-passed.txt

# Agent question: blocked on a choice about which reports to export.
./emit-status.sh --state=blocked --app=mock-agent --title='Mock report export' \
  --msg='The agent is waiting for an answer.' < samples/agent-question.txt
```

These scenarios are synthetic. The redirected file is printed before the status
event so OpenCode can use it as capture context. `--msg` is still a short,
single-line Rex status message. Omit `< SAMPLE.txt` to send just the status from
a Rex pane.

Check that the dedicated bot posts an embed with a short summary, not a terminal
transcript. With OpenCode enabled, look for details that are only in the capture,
such as the test counts or the choice between active-only and archived reports.
`lua listener_test.lua` (Lua 5.1 or LuaJIT) exercises the mocked relay without
making a model request or posting to Discord.

## Debug logs

The listener flushes one key=value log line at a time to stderr in its Rex pane.
Debug lines and warnings use the same format, with UTC timestamps:

```text
time="2026-12-04T18:30:00Z" level=debug msg="Rex status received" event=terminal.program_status_changed state=error
time="2026-12-04T18:30:00Z" level=debug msg="Running OpenCode summary" agent=rex-discord-summary
time="2026-12-04T18:30:02Z" level=debug msg="Discord POST succeeded" http_status=200
```

Debug logs are on by default. To see the full path with OpenCode enabled, stop
any existing listener and restart it:

```sh
REX_DISCORD_OPENCODE=1 rex do ./listener.lua
```

Run one of the [smoke tests](#smoke-tests) above. The listener should show the
status it received, the capture outcome, when it calls OpenCode, and whether
Discord accepted the POST. The trace omits credentials, pane contents, prompts,
and model output. Set `REX_DISCORD_DEBUG=0` in the environment or `.env` to hide
progress lines without suppressing warnings.
