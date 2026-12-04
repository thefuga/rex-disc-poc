# AGENTS.md

This is an isolated proof of concept for sending Rex program status to Discord.
See [README.md](README.md) for the flow and what counts as proof.

- Keep the listener and helper scripts runnable from this directory without
  changing Rex, Rexx, or host configuration.
- Use structured Rex status events, not terminal scraping. Send short status
  messages only; do not add Discord-to-Rex control or relay terminal output.
- Treat the repository and its history as publishable. Use placeholders in
  examples and keep bot tokens, private channel IDs, internal hostnames, and
  real terminal or agent output out of commits.
- When testing, distinguish seeing the Rex event from seeing the Discord
  message. The bridge is only proven once a real test message arrives from the
  dedicated bot.
