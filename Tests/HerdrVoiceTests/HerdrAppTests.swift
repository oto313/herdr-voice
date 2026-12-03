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
    #expect(Set(names) == ["list_agents", "read_agent", "prompt_agent", "answer_agent", "focus"])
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
