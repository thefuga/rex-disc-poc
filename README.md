# Rex to Discord proof of concept

This proof of concept relays Rex [program status events](https://www.superlogical.com/rex/docs/reference/events#terminal-events)
(`done`, `error`, `blocked`) to one Discord text channel. Programs or wrappers
must [report their status to Rex](https://www.superlogical.com/rex/docs/build/program-status);
ordinary shell exits don't trigger the listener. The flow is one-way: Rex
doesn't need a public endpoint, and Discord can't send commands back.

Example Discord notification with demo data:

![Discord embed showing that all 48 demo integration tests passed](samples/discord-embed.png)

Three components are wired together in [`listener.lua`](listener.lua):

- **Rex listener:** Subscribes to `terminal.program_status_changed`. For each
  matching report, it requests a local desktop notification and passes the
  report to the Discord bridge.
- **Discord bridge:** Builds an embed from the report and posts it to the
  configured channel as the bot via Discord's HTTP API. Failed posts are logged,
  not retried.
- **OpenCode bridge (optional):** Calls `opencode run` with event metadata and
  optional recent text from the reporting pane. A valid summary replaces only
  the embed description; otherwise the embed uses the original status.

```mermaid
sequenceDiagram
    participant P as Program
    participant R as Rex
    participant L as listener.lua
    participant O as OpenCode CLI
    participant D as Discord API

    P->>R: Report status (OSC 7501)
    R->>L: terminal.program_status_changed
    Note over L: Continue only for done, error, or blocked
    L->>R: Request local notification (OSC 777)
    opt OpenCode summaries enabled
        opt Pane capture enabled
            L->>R: Read recent text from the reporting pane
            R-->>L: Pane text if available
        end
        L->>O: Summarize event metadata and any pane text
        O-->>L: Summary output if available
    end
    L->>L: Use a valid summary or the original status
    L->>D: POST embed as the bot
    D-->>L: HTTP response if available
```

## 1. Set up the Discord bot

1. In Discord, click **+ (Add a Server) → Create My Own**. Name the server,
   click **Create**, then add a text channel such as `#rex-status`.
2. In the [Discord Developer Portal](https://discord.com/developers/applications),
   click **New Application**, name it, and click **Create**. Open **Bot → Reset Token**
   and copy the token. Leave privileged intents off.
3. Under **Installation**, enable **Guild Install** and select **Discord Provided Link**.
   Under **Default Install Settings → Guild Install**, add the `bot` scope and
   grant **View Channel**, **Send Messages**, and **Embed Links**. Save, open
   the install link, and authorize the bot for your server. Make sure the target
   channel allows those permissions for the bot.
4. In Discord, turn on **User Settings → Advanced → Developer Mode**. Right-click
   the text channel and choose **Copy Channel ID**.
5. If you don't already have a `.env`, copy [`.env.example`](.env.example) with
   `cp .env.example .env` from the repo root. Fill in `DISCORD_BOT_TOKEN` and
   `DISCORD_CHANNEL_ID`. Don't commit `.env`.

## 2. Run the listener

With [Rex](https://www.superlogical.com/rex/docs/installation) installed, `curl`
on `PATH`, and outbound HTTPS access to Discord, run from the repo root in a Rex pane:

```sh
rex do ./listener.lua
```

Leave it running while you test. By default, it watches the current Rex session
without capturing pane text. Add `--all` to watch every session on that Rex
server. Press `Ctrl+C` to stop.

## 3. Run with OpenCode (optional)

1. [Install OpenCode v2](https://opencode.ai/v2/docs/) and make sure `opencode` is on `PATH`.
2. As the user running the listener, open `opencode`, sign in with
   [`/connect`](https://opencode.ai/v2/docs/cli/providers), and check `/models`.
   If the default model isn't available, set `REX_DISCORD_OPENCODE_MODEL` to an
   available `provider/model` in `.env`.
3. Stop the plain listener, then start it again in the same pane:

   ```sh
   REX_DISCORD_OPENCODE_SUMMARIES=1 rex do ./listener.lua
   ```

The [summary agent](.opencode/agents/rex-discord-summary.md) uses event metadata
and recent pane text, with tools disabled. Only the embed description changes;
if the summary fails, the embed uses the original status.

**Only enable this for trusted panes.** Captured text can contain secrets and
may be stored locally by OpenCode or sent to your model provider. Only use
`--all` if every session on that server is safe to summarize.
Even without OpenCode, Discord embeds can include the working directory,
session and tab labels, and internal IDs.

## 4. Run the test script

With the listener running, open a second Rex pane in the same session. Run one
of these from the repo root without redirecting stdout:

```sh
./emit-status.sh --state=error --msg='Synthetic tests failed.' < samples/tests-failed.txt
./emit-status.sh --state=done --msg='Synthetic tests passed.' < samples/tests-passed.txt
./emit-status.sh --state=blocked --msg='Waiting for a choice.' < samples/agent-question.txt
```

The test passes when the bot posts a matching embed in your Discord channel,
not just when Rex sees the event. With summaries on, look for a detail from the
sample, such as the test count. If nothing arrives, check the listener pane for
`Rex status received` and `Discord POST succeeded` or a warning.

For mocked checks without Rex, Discord, or model calls, run `lua listener_test.lua`
with Lua 5.1, or run `luajit listener_test.lua`.

## Environment variables

Set these in `.env` or in the environment. Nonempty environment values override
`.env`. Restart the listener after changing settings.

| Variable | Default | Purpose |
| --- | --- | --- |
| `DISCORD_BOT_TOKEN` | Required | Raw bot token from the Developer Portal (no `Bot ` prefix). |
| `DISCORD_CHANNEL_ID` | Required | Numeric ID of the target text channel. |
| `REX_DISCORD_DEBUG` | On | Set `0` to hide progress logs but keep warnings and errors. |
| `REX_DISCORD_OPENCODE_SUMMARIES` | Off | Set `1` to enable OpenCode summaries. |
| `REX_DISCORD_OPENCODE_MODEL` | Unset | `provider/model` or `provider/model#variant`; overrides the next three settings. |
| `REX_DISCORD_OPENCODE_PROVIDER` | `openai` | OpenCode provider ID. |
| `REX_DISCORD_OPENCODE_MODEL_ID` | `gpt-6-luna` | Model ID within that provider. |
| `REX_DISCORD_OPENCODE_VARIANT` | `none` for `openai/gpt-6-luna`; otherwise unset | Optional model variant. |
| `REX_DISCORD_OPENCODE_TIMEOUT_SECONDS` | `15` | Summary timeout in whole seconds (1–120). |
| `REX_DISCORD_OPENCODE_CAPTURE_BYTES` | `3072` | Maximum recent pane text in bytes (0–3072); set `0` for event metadata only. |
