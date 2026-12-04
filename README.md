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

To smoke-test with synthetic data, run this in another pane of the same session:

```sh
printf 'All 42 tests passed.\n'
./emit-status.sh --state=done --title='Integration tests' --msg='The suite finished.'
```

Check that the dedicated bot posts an embed with a short summary, not a terminal
transcript. `lua listener_test.lua` (Lua 5.1 or LuaJIT) exercises the mocked relay
without making a model request or posting to Discord.

## Debug logs

Restart the listener with `REX_DISCORD_DEBUG=1`, or set it in `.env`:

```sh
REX_DISCORD_DEBUG=1 rex do ./listener.lua
```

Look for `[rex-disc-poc debug]` in the listener pane. The trace shows startup,
which Rex statuses are handled or skipped, capture and OpenCode outcomes, and
whether Discord accepted the POST. It does not log credentials, pane contents,
prompts, or model output. Warnings are still shown when debug logging is off.
