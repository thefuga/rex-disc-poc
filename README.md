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
Discord does not send commands back to Rex, and terminal output stays local.
