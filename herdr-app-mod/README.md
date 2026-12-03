# Herdr desktop app mod

`read-aloud/`: a bottom-bar chip showing whether auto-read is on for the chat in view; a click turns it on or off.

Install: copy `read-aloud/` to `~/.config/herdr-app/mods/`, then add a block to your layout's bottom row, e.g.
`{ "id": "read-aloud", "type": "block", "content": { "mod": "read-aloud" }, "size": { "px": 76 }, "resizable": false }`.
