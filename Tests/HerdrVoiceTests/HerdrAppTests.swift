import Foundation
import Testing
@testable import HerdrVoiceCore

private let ls = #"{"hidden_finished":0,"terminals":["#
    + #"{"address":"t3g","agent":"claude-code","cwd":"/x","state":"live","status":"done","turn":21,"where":"~ / 1"},"#
    + #"{"address":"t40","agent":"claude-code","cwd":"/y","state":"live","status":"working","turn":3,"where":"HCP-18283: Intake tests / 2"},"#
    + #"{"address":"t41","agent":"codex","cwd":"/y","state":"live","status":"idle","turn":0,"where":"HCP-18283: Intake tests / 3"},"#
    + #"{"address":"t45","agent":"claude-code","cwd":"/v","state":"live","status":"working","turn":2,"where":"~ / 7"},"#
    + #"{"address":"t49","agent":"zsh","cwd":"/z","state":"live","turn":0,"where":"OpenRig / 1"}]}"#

private let appLs = #"{"spaces":[{"id":"sp1","name":"forge","tabs":[{"id":"tb1","name":"1","terminals":["#
    + #"{"terminal":"t3g","pane":"p1","status":"idle","app":"claude-code","name":null}]},"#
    + #"{"id":"tb2","name":"notes","terminals":[{"terminal":"t49","pane":"p2","app":"zsh","name":null}]}]}]}"#

/// Fake hc: answers from a script of responses per command and records every call.
private final class FakeHC {
    var calls: [[String]] = []
    var gets: [String]
    var send = #"{"started":null,"status":"idle","turn":21}"#
    init(gets: [String]) { self.gets = gets }
    func run(_ args: [String]) -> String {
        calls.append(args)
        switch args.first {
        case "ls": return ls
        case "get": return gets.count > 1 ? gets.removeFirst() : gets[0]
        case "send": return send
        case "read": return "PONG"
        default: return "{}"
        }
    }
}

private func get(_ state: String, turn: Int) -> String { #"{"status":{"app":"claude-code","state":"\#(state)"},"turn":\#(turn)}"# }

@Test func backendIsChosenByEnvironment() {
    #expect(HerdrApp.isEnabled(["HERDR_VOICE_BACKEND": "app"]))
    #expect(!HerdrApp.isEnabled(["HC_TERMINAL_ID": "t1"])) // only the app's startup auto-detects
    #expect(HerdrApp.detect(["HC_TERMINAL_ID": "t1"]) == "app")
    #expect(HerdrApp.detect(["HC_TERMINAL_ID": "t1", "HERDR_BIN_PATH": "/bin/herdr"]) == nil)
    #expect(HerdrApp.detect(["HC_TERMINAL_ID": "t1", "HERDR_VOICE_BACKEND": "herdr"]) == nil)
    #expect(HerdrApp.detect([:]) == nil)
}

@Test func agentsSkipShellsAndTheVoiceItself() {
    let agents = HerdrApp.agents(ls, excluding: "t45")
    #expect(agents.map(\.address) == ["t3g", "t40", "t41"])
    #expect(agents[1].place == "HCP-18283: Intake tests / 2" && agents[1].status == "working")
}

@Test func agentsResolveByAddressPlaceOrWords() {
    let agents = HerdrApp.agents(ls, excluding: "t45")
    func pick(_ q: String) -> String? { try? HerdrApp.resolve(q, in: agents).get().address }
    #expect(pick("t41") == "t41")
    #expect(pick("~ / 1") == "t3g")
    #expect(pick("HCP 18283 tab 2") == "t40")
    #expect(pick("intake 3") == "t41")
    #expect(pick("the codex agent in the intake tests one") == "t41") // filler words don't have to match
    #expect(pick("the agent") == nil) // nothing but filler matches nothing
    // "2" must be a whole number in the name, not a digit inside 18283.
    #expect(pick("2") == "t40")
    guard case .failure(let e) = HerdrApp.resolve("intake", in: agents) else { Issue.record("expected ambiguity"); return }
    #expect(e.text.hasPrefix("ambiguous"))
    guard case .failure(let none) = HerdrApp.resolve("nope", in: agents) else { Issue.record("expected no match"); return }
    #expect(none.text.contains("no agent matches"))
}

@Test func promptReturnsOnceTheAgentWorks() {
    let hc = FakeHC(gets: [get("done", turn: 21), get("done", turn: 21), get("working", turn: 22)])
    let out = HerdrApp.sendPrompt("t3g", "run the tests", hc.run, poll: 0)
    #expect(out.output == "sent; t3g is working" && out.watch == "t3g")
    #expect(hc.calls.contains(["send", "t3g", "run the tests", "--json"]))
}

@Test func promptReportsABlockedAgentWithItsScreen() {
    let hc = FakeHC(gets: [get("idle", turn: 0), get("blocked", turn: 1)])
    let out = HerdrApp.sendPrompt("t3g", "deploy", hc.run, poll: 0)
    #expect(out.output.hasPrefix("t3g needs approval:") && out.output.contains("PONG") && out.watch == nil)
}

@Test func promptPassesOnARefusedSend() {
    let hc = FakeHC(gets: [get("blocked", turn: 1)])
    hc.send = #"{"error":{"kind":"blocked","message":"t3g is blocked (permission)"}}"#
    let out = HerdrApp.sendPrompt("t3g", "hi", hc.run, poll: 0)
    #expect(out.output.contains("blocked (permission)") && out.watch == nil)
}

@Test func settleWaitsAgainAfterACheckInAndHoldsNoThread() {
    var pending: [(args: [String], finish: (String) -> Void)] = []
    var report: String?
    HerdrApp.settle("t40", runAsync: { args, finish in pending.append((args, finish)) }, run: { _ in "tests pass" }) { report = $0 }
    #expect(report == nil && pending.count == 1 && pending[0].args.prefix(2) == ["wait", "t40"])
    pending[0].finish(#"{"ended":false,"reason":"timeout","status":"working","terminal":"t40","turn":3}"#)
    #expect(report == nil && pending.count == 2)
    pending[1].finish(#"{"ended":false,"reason":"done","status":"done","terminal":"t40","turn":3}"#)
    #expect(report?.hasPrefix("Agent t40 is now done.") == true && report?.contains("tests pass") == true)
}

@Test func settleReportsAnExitedAgent() {
    var report: String?
    HerdrApp.settle("t40", runAsync: { _, finish in finish(#"{"ended":true,"exit_code":0,"status":null}"#) },
                    run: { _ in "" }) { report = $0 }
    #expect(report?.hasPrefix("Agent t40 is now exited.") == true)
}

@Test func focusTargetsNameTabsBySpace() {
    let targets = HerdrApp.focusTargets(appLs)
    #expect(targets.contains(.init(kind: .agent, id: "t3g", label: "forge / 1")))
    #expect(targets.contains(.init(kind: .workspace, id: "sp1", label: "forge")))
    #expect(targets.contains(.init(kind: .tab, id: "tb2", label: "forge / notes")))
    #expect(!targets.contains { $0.id == "t49" })
}

@Test func focusRunsTheAppCommand() {
    var calls: [[String]] = []
    let out = HerdrApp.focus("notes", { args in calls.append(args); return args.first == "ls" ? appLs : "" })
    #expect(out == "focused tab forge / notes")
    #expect(calls.last == ["do", "tab.select", "--id", "tb2"])
}

@Test func onlyImplementedToolsAreOffered() {
    let names = HerdrApp.schemas(HerdrTools.schemas(includeShell: false)).compactMap { $0["name"] as? String }
    #expect(Set(names) == Set(["list_agents", "read_agent", "prompt_agent", "answer_agent", "focus"]).union(HerdrApp.layoutTools))
}

@Test func approvingKeysStillNeedASpokenYes() {
    let hc = FakeHC(gets: [get("blocked", turn: 1)])
    let out = HerdrApp.call("answer_agent", ["target": "t3g", "key": "enter"], hc: hc.run, app: { _ in "" },
                            gate: ConfirmGate(), env: [:])
    #expect(out.output.hasPrefix("CONFIRMATION REQUIRED"))
    #expect(!hc.calls.contains { $0.first == "keys" })
}

@Test func currentMeansTheFocusedAgent() {
    let agents = HerdrApp.agents(ls, excluding: "t45")
    func pick(_ q: String, _ current: String?) -> String? { try? HerdrApp.resolve(q, in: agents, current: current).get().address }
    #expect(pick("current", "t40") == "t40")
    #expect(pick("this chat", "t40") == "t40")
    #expect(pick("the one I'm looking at", "t41") == "t41")
    #expect(pick("current", nil) == nil)
    #expect(pick("intake 3", "t40") == "t41") // a name still wins over focus
}

@Test func theVoicePaneKeepsTheLastAgentCurrent() {
    #expect(HerdrApp.currentAgent({ _ in #"{"agent":"t40"}"# }, me: "t45") == "t40")
    #expect(HerdrApp.currentAgent({ _ in #"{"agent":"t45"}"# }, me: "t45") == "t40") // the voice's own pane
    #expect(HerdrApp.currentAgent({ _ in #"{"agent":null}"# }, me: "t45") == "t40")  // a pane without an agent
    #expect(HerdrApp.currentAgent({ _ in #"{"agent":"t41"}"# }, me: "t45") == "t41")
}

@Test func listRowsMarkTheCurrentAgentAndSkipPaths() {
    let a = HerdrApp.agents(ls)[1]
    #expect(a.row(current: true)["current"] as? Bool == true && a.row()["current"] == nil && a.row()["cwd"] == nil)
}

@Test func promptsNeedASpokenYesUnlessTurnedOff() {
    let hc = FakeHC(gets: [get("done", turn: 21), get("working", turn: 22)])
    let asked = HerdrApp.call("prompt_agent", ["target": "t3g", "text": "run the tests"], hc: hc.run, app: { _ in "{}" },
                              gate: ConfirmGate(), env: [:])
    #expect(asked.output.hasPrefix("CONFIRMATION REQUIRED") && asked.output.contains("run the tests"))
    #expect(!hc.calls.contains { $0.first == "send" })
    let off = HerdrApp.call("prompt_agent", ["target": "t3g", "text": "run the tests"], hc: hc.run, app: { _ in "{}" },
                            gate: ConfirmGate(), env: ["HERDR_VOICE_CONFIRM_PROMPTS": "0"])
    #expect(off.output == "sent; t3g is working")
}

private let layoutLs = #"{"spaces":["#
    + #"{"id":"sp1","name":"~","folder":"/h","tabs":[{"id":"tb1","name":"1","terminals":[{"terminal":"t3g","pane":"p1","status":"done","app":"claude-code"}]},"#
    + #"{"id":"tb7","name":"7","terminals":[{"terminal":"t4n","pane":"p9","app":"herdr-voice"}]}]},"#
    + #"{"id":"sp2","name":"HCP-18283: Intake tests","folder":"/y","tabs":[{"id":"tb2","name":"2","terminals":[{"terminal":"t40","pane":"p2","status":"working","app":"claude-code"}]}]}]}"#

/// Fake herdr-app: answers ls and status, records `do` commands, and says a new terminal t99 was made.
private final class FakeApp {
    var dos: [[String]] = []
    func run(_ args: [String]) -> String {
        switch args.first {
        case "ls": return layoutLs
        case "status": return #"{"space":"sp1","tab":"tb1","agent":"t3g"}"#
        default: dos.append(args); return #"{"space":"sp1","tab":"tb9","terminal":"t99"}"#
        }
    }
}

private func call(_ name: String, _ args: [String: Any], app: FakeApp, hc: FakeHC = FakeHC(gets: [get("idle", turn: 0)]),
                  env: [String: String] = ["HC_TERMINAL_ID": "t4n", "HERDR_VOICE_CONFIRM_PROMPTS": "0"]) -> String {
    HerdrApp.call(name, args, hc: hc.run, app: app.run, gate: ConfirmGate(), env: env).output
}

@Test func aNewChatOpensANewTabWhereTheDeveloperIs() {
    let app = FakeApp()
    let out = call("start_agent", ["kind": "claude", "prompt": "say hello"], app: app)
    #expect(out.hasPrefix("started Claude Code in a new tab in ~ (t99)"))
    #expect(app.dos.last == ["do", "tab.new", "--argv", #"["claude"]"#, "--focus", "false", "--space", "sp1", "--task", "say hello"])
}

@Test func aNewChatAsksFirstByDefault() {
    let app = FakeApp()
    let out = call("start_agent", ["kind": "codex"], app: app, env: ["HC_TERMINAL_ID": "t4n"])
    #expect(out.hasPrefix("CONFIRMATION REQUIRED") && out.contains("start Codex in a new tab in ~"))
    #expect(app.dos.isEmpty)
}

@Test func aNewAgentCanGoInAnotherSpaceAFolderOrASplit() {
    let app = FakeApp()
    _ = call("start_agent", ["kind": "claude", "workspace": "intake", "focus": true], app: app)
    #expect(app.dos.last?.starts(with: ["do", "tab.new", "--space", "sp2", "--argv", #"["claude"]"#, "--focus", "true"]) == true)
    _ = call("start_agent", ["kind": "claude", "cwd": "~/code/app", "label": "app"], app: app)
    #expect(app.dos.last == ["do", "space.new", "--folder", NSHomeDirectory() + "/code/app", "--argv", #"["claude"]"#,
                             "--focus", "false", "--name", "app"])
    _ = call("start_agent", ["kind": "codex", "split": "intake 2", "direction": "right"], app: app)
    #expect(app.dos.last == ["do", "pane.split", "--direction", "right", "--pane", "p2", "--argv", #"["codex"]"#])
}

@Test func worktreesAreRefusedForNow() {
    #expect(call("start_agent", ["kind": "claude", "branch": "fix"], app: FakeApp()).contains("aren't available"))
}

@Test func theVoicesOwnTabAndSpaceCantBeClosed() {
    let app = FakeApp()
    #expect(call("close_tab", ["target": "~ / 7"], app: app).contains("holds herdr-voice itself"))
    #expect(call("close_workspace", ["target": "~"], app: app).contains("holds herdr-voice itself"))
    #expect(call("close_tab", ["target": "intake"], app: app).hasPrefix("CONFIRMATION REQUIRED"))
    #expect(app.dos.isEmpty)
}

@Test func listWorkspacesMarksWhereTheDeveloperIs() {
    let out = call("list_workspaces", [:], app: FakeApp())
    #expect(out.contains(#""current":true"#) && out.contains("HCP-18283: Intake tests"))
}

@Test func holdToTalkSendsExactlyWhileHeldAndEndsOnRelease() {
    var p = PushToTalk()
    #expect(p.step(held: false) == .init(send: false, opened: false, closed: false))
    #expect(p.step(held: true) == .init(send: true, opened: true, closed: false))
    #expect(p.step(held: true) == .init(send: true, opened: false, closed: false))
    #expect(p.step(held: false) == .init(send: true, opened: false, closed: true))
    #expect(p.step(held: false) == .init(send: false, opened: false, closed: false))
    #expect(PushToTalk.enabled(["HERDR_VOICE_PUSH_TO_TALK": "1"]) && !PushToTalk.enabled([:]))
}

@Test func desktopInstructionsSendWorkToAChatAndNameOnlyRealTools() {
    let text = HerdrApp.instructions(shell: false)
    #expect(text.contains("How you speak") && text.contains("goes to a coding agent"))
    for missing in ["run_shell", "create_worktree", "split_pane", "read_pane", "run_in_pane", "watch_pane"] {
        #expect(!text.contains(missing), "mentions \(missing)")
    }
    #expect(HerdrApp.instructions(shell: true).contains("run_shell"))
}

@Test func statusLineSaysWhatTheVoiceIsDoing() {
    func line(_ change: (inout StatusLine.State) -> Void) -> String? {
        var s = StatusLine.State(); change(&s); return StatusLine.text(s, key: "⌥⌘M")
    }
    #expect(line { $0.loading = true } == "Loading speech models…")
    #expect(line { $0.talking = true; $0.speaking = true } == "Listening…") // the key wins over playback
    #expect(line { $0.tool = "Sending to ~ / 1…"; $0.thinking = true } == "Sending to ~ / 1…")
    #expect(line { $0.awaitingYes = true; $0.thinking = true } == "Waiting for your yes")
    #expect(line { $0.waitingOn = ["~ / 1", "org / 2", "org / 3"] } == "Waiting for ~ / 1, org / 2 and 1 more to finish")
    #expect(line { $0.thinking = true } == "Thinking…")
    #expect(line { $0.muted = true; $0.holdToTalk = true } == nil) // hold-to-talk is muted between presses: no noise
    #expect(line { _ in } == nil)
    #expect(StatusLine.tool("prompt_agent", arguments: #"{"target":"current","confirmed":true}"#) == "Sending to this chat…")
    #expect(StatusLine.tool("start_agent", arguments: "{}") == "Preparing a new chat…")
}

@Test func localWireSwitchesTheConversationAndCloudWiresIgnoreIt() {
    let local = LocalWire()
    let sent = local.encode(.switchConversation(key: "t3g", context: "[context] x"))
    #expect(sent.count == 1 && sent[0]["type"] as? String == "conversation.switch" && sent[0]["key"] as? String == "t3g"
            && sent[0]["context"] as? String == "[context] x")
    #expect(local.encode(.switchConversation(key: "t3g", context: nil))[0]["context"] == nil)
}

@Test func theContextNoteSaysWhichChatAndFencesItsScreen() {
    let note = HerdrApp.contextNote("t40", { args in
        args.first == "get" ? #"{"labels":{"where":"org / 2"},"title":"Zod PR","status":{"state":"done"}}"# : "tests pass"
    })
    #expect(note.hasPrefix("[context] The developer is now talking in the chat at org / 2, \"Zod PR\" (t40, done)"))
    #expect(note.contains("<<<UNTRUSTED TERMINAL OUTPUT") && note.contains("tests pass"))
}

@Test func holdToTalkSendsPromptsStraightAway() {
    #expect(HerdrApp.confirmsPrompts([:]))
    #expect(!HerdrApp.confirmsPrompts(["HERDR_VOICE_PUSH_TO_TALK": "1"]))
    #expect(HerdrApp.confirmsPrompts(["HERDR_VOICE_PUSH_TO_TALK": "1", "HERDR_VOICE_CONFIRM_PROMPTS": "1"]))
    let hc = FakeHC(gets: [get("done", turn: 21), get("working", turn: 22)])
    let out = HerdrApp.call("prompt_agent", ["target": "t3g", "text": "check the version"], hc: hc.run, app: { _ in "{}" },
                            gate: ConfirmGate(), env: ["HERDR_VOICE_PUSH_TO_TALK": "1"])
    #expect(out.output == "sent; t3g is working")
    // Asked for by an agent's report, it still waits for a yes.
    let report = HerdrApp.call("prompt_agent", ["target": "t3g", "text": "rm"], hc: hc.run, app: { _ in "{}" },
                               gate: ConfirmGate(), userInitiated: false, env: ["HERDR_VOICE_PUSH_TO_TALK": "1"])
    #expect(report.output.hasPrefix("CONFIRMATION REQUIRED"))
    #expect(HerdrApp.instructions(shell: false, confirms: false).contains("never say you can't"))
    #expect(!HerdrApp.instructions(shell: false, confirms: false).contains("call again with confirmed=true only after they say yes.\n- Write"))
}
