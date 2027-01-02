# ClaudeCode

What the app knows about the Claude Code CLI: how to start it, recognise it and find its files.

Design notes and gotchas for this package. Project-wide conventions are in the root `CLAUDE.md`.

## Notes

- The package depends on nothing, so TerminalFeature and SimulatorFeature can use it. It holds facts about the CLI only. What a feature does with Claude stays in that feature: the row's button (ActionButtons), Fix with Claude (PullRequestMenu), diff notes (StagingFeature), the prompts' wording (whoever asks; Fix with Claude's is in AppSettings, and Settings is where the user can change it), the MCP server's registration (SimulatorFeature), reading a pty's foreground processes (TerminalFeature)
- `ClaudeCommand.make(prompt:)`: `claude`, or `claude '<prompt>'` single-quoted for the shell it is typed into. The text reaches the shell as key presses, which quotes do not hold back, so each run of control characters becomes a space: a line break would submit the line early, a tab complete, and a Ctrl-C in a ticket's or PR's title drop the line and run what follows it. A prompt starting with `-` gets a space before it, because `claude` reads it as an option even when quoted: a list is refused as an unknown one, and a flag's name sets that flag (checked on Claude Code 2.1.358, 2027-01-01)
- `ClaudeWakeUpHook`: a `Stop` hook that keeps an empty file while the session has a wake-up scheduled, going by `session_crons` in the hook's input; Claude's status says only that it is done. It looks for the text `"session_crons":[{`, so it depends on the input being JSON without spaces, which it is in Claude Code 2.1.358 (checked with a wake-up and without, 2027-01-02). Hooks given with `--settings` run beside the user's own. The settings are in the environment (`BC_CLAUDE_SETTINGS`) and the command names the variable, which costs 33 bytes of the 1024 a typed command may have; the JSON itself would take several hundred. A hook cannot tell the pane directly: its `terminalSequence` output allows titles and notifications, not OSC 7501
- `ClaudeCommand.resume(sessionId:)`: `claude --resume <id>`, for a UUID only
- `ClaudeConfig`: the sessions directory and `.claude.json`, both moved by `CLAUDE_CONFIG_DIR`. A `~` in it is not expanded, because Claude Code does not expand it: it makes a folder called `~` in its working directory (checked on Claude Code 2.1.358, 2026-12-31). `URL(fileURLWithPath:)` does expand a leading one (macOS 27.3.1, 2026-12-31), so a path that is not absolute is first put after the current directory
- `ClaudeSessionRecord` reads `sessions/<pid>.json`, which is undocumented: any surprise in it reads as "no session"
- `ClaudeProcess.isClaude(arguments:)` goes by the argument vector, since the native install's executable is named after its version
- `ClaudeQuoteGutter` strips the bar Claude draws beside a blockquote from copied text (TerminalFeature README)
