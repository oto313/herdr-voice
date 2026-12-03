# Herdr desktop app mod

`read-aloud/`: a bottom-bar chip showing whether auto-read is on for the chat in view; a click turns it on or off.

Install: copy `read-aloud/` to `~/.config/herdr-app/mods/`, then add a block to your layout's bottom row, e.g.
`{ "id": "read-aloud", "type": "block", "content": { "mod": "read-aloud" }, "size": { "px": 76 }, "resizable": false }`.

Keys: add to the `global` section of `~/.config/herdr-app/keys.json`:
`"cmd-alt-r": "read-aloud.read"` (explain the chat in view aloud, again to stop) and
`"cmd-alt-shift-r": "read-aloud.toggle"` (auto-read on or off for it) and `"cmd-alt-.": "read-aloud.stop"` (stop reading). Both are also in the command palette.
No helper process is needed for these; `herdr-voice read-key` (global hotkeys outside Herdr) is optional.
