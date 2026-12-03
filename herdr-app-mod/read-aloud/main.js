// read-aloud: a bottom-bar chip that says whether auto-read is on for the chat in view, and switches it.
//
// Auto-read (herdr-voice's claude-read-aloud) speaks a one-line summary of a chat each time it finishes, but only
// for chats it's turned on for, and only while that chat is in view. The chip shows it for the focused chat: a
// speaker in accent with "Auto" when on, a dimmed muted speaker when off, nothing when no chat is in view. A click
// turns it on or off (the script says which aloud). Keys (keys.json, global): ⌥⌘R "read-aloud.read" reads the chat in
// view once (again to stop), ⌥⇧⌘R "read-aloud.toggle" switches its auto-read, ⌥⌘. "read-aloud.stop" stops any
// reading. While something is read, the chip is a Stop button. Also in the command palette.

import { View, div, svg } from "gpui-kit";
import { h_flex } from "gpui-base";
import { focused, readTextFile, exec, home, theme, nextCommand } from "herdr";

const SCRIPT = () => home() + "/repos/personal/herdr-voice/bin/claude-read-aloud";
const SPEAKING = () => home() + "/.cache/herdr-voice/read-aloud.pid";
const marker = (terminal) => home() + "/.cache/herdr-voice/auto/" + terminal.replace(/[^\w.-]/g, "_");

export default class ReadAloud extends View {
  init(_props, cx) {
    this.terminal = null;
    this.on = false;
    this.busy = false;
    this.speaking = false;
    this.check(cx);
    cx.timer.every(1000, (cx) => this.check(cx));
    // Keys and palette entries: "read" speaks the chat in view once (a second press stops it), "toggle" switches its
    // auto-read. Every shown copy gets them; the bottom bar holds one.
    cx.spawn(async (cx) => {
      for (;;) {
        const command = await nextCommand();
        const terminal = focused()?.terminal ?? null;
        if (command === "read" && terminal) {
          exec(SCRIPT(), ["--read", terminal], { timeout: 180000 }).catch(() => {});
        } else if (command === "stop") {
          this.stop(cx);
        } else if (command === "toggle") {
          await this.check(cx);
          await this.toggle(cx);
        }
      }
    });
  }

  /** The chat in view, whether its marker exists, and whether anything is being read; redraws only on a change. */
  async check(cx) {
    const terminal = focused()?.terminal ?? null;
    const on = terminal ? (await readTextFile(marker(terminal))) !== null : false;
    const speaking = (await readTextFile(SPEAKING())) !== null;
    if (terminal !== this.terminal || on !== this.on || speaking !== this.speaking) {
      this.terminal = terminal;
      this.on = on;
      this.speaking = speaking;
      cx.notify();
    }
  }

  async stop(cx) {
    this.speaking = false;
    cx.notify();
    try { await exec(SCRIPT(), ["--stop"], { timeout: 10000 }); } catch { /* nothing was reading */ }
    this.check(cx);
  }

  async toggle(cx) {
    if (!this.terminal || this.busy) return;
    this.busy = true;
    this.on = !this.on; // show it at once; the script also says it aloud
    cx.notify();
    try { await exec(SCRIPT(), ["--toggle-auto", this.terminal], { timeout: 30000 }); } catch { /* shown by check */ }
    this.busy = false;
    this.check(cx);
  }

  render(cx) {
    const t = theme();
    if (this.speaking) {
      const tip = "Reading aloud: click to stop (⌥⌘.)";
      return h_flex().id("read-aloud-root").size_full().items_center().justify_center()
        .child(h_flex().id("read-aloud-stop").tooltip(tip).accessibility_label(tip).h(20).px(7).gap(5).items_center()
          .rounded(6).text_size(11.5).cursor_pointer().text_color(t.accent).bg(t.accent + "22")
          .hover((s) => s.bg(t.hover))
          .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
          .on_click((_e, cx) => this.stop(cx))
          .child(div().size(9).rounded(2).bg(t.accent))
          .child(div().child("Stop")));
    }
    if (!this.terminal) return div().size_full();
    const tip = this.on ? "Auto-read is on for this chat: click to turn it off (⌥⇧⌘R)"
                        : "Auto-read is off for this chat: click to turn it on (⌥⇧⌘R); ⌥⌘R reads it once";
    const color = this.on ? t.accent : t.dim;
    return h_flex().id("read-aloud-root").size_full().items_center().justify_center()
      .child(h_flex().id("read-aloud-chip").tooltip(tip).accessibility_label(tip).h(20).px(7).gap(5).items_center()
        .rounded(6).text_size(11.5).cursor_pointer().text_color(color)
        .when(this.on, (e) => e.bg(t.accent + "22"))
        .hover((s) => s.bg(t.hover))
        .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
        .on_click((_e, cx) => this.toggle(cx))
        .child(svg(this.on ? "mods/read-aloud/speaker.svg" : "mods/read-aloud/speaker-off.svg").size(13).text_color(color))
        .child(div().child(this.on ? "Auto" : "Read")));
  }
}
