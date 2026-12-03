import Foundation

/// The Herdr desktop app backend (herdr-app + herdr-core). Agents and terminals go through `hc`; what the window
/// shows (spaces, tabs, focus) goes through `herdr-app do`. Agents are named by their `hc` address (t3g) and
/// described by where they sit ("HCP-123 / 2"), so the developer can say either.
///
/// Chosen with HERDR_VOICE_BACKEND=app. When it's unset, the herdr-voice app picks it at startup (`detect`).
public enum HerdrApp {
    public static var enabled: Bool { isEnabled(ProcessInfo.processInfo.environment) }

    public static func isEnabled(_ env: [String: String]) -> Bool { env["HERDR_VOICE_BACKEND"]?.lowercased() == "app" }

    /// The backend to use when HERDR_VOICE_BACKEND isn't set: "app" inside the desktop app (HC_TERMINAL_ID set)
    /// and not inside the Herdr TUI (HERDR_BIN_PATH unset); nil to leave the TUI default.
    public static func detect(_ env: [String: String]) -> String? {
        guard env["HERDR_VOICE_BACKEND"] == nil, env["HC_TERMINAL_ID"] != nil, env["HERDR_BIN_PATH"] == nil else { return nil }
        return "app"
    }

    /// Tools this backend implements so far; the rest aren't offered to the model.
    public static let tools: Set<String> = Set(["list_agents", "read_agent", "prompt_agent", "answer_agent", "focus", "run_shell"])
        .union(layoutTools)

    public static func schemas(_ all: [[String: Any]]) -> [[String: Any]] {
        all.compactMap { schema in
            guard let name = schema["name"] as? String, tools.contains(name) else { return nil }
            guard let text = descriptions[name] ?? layoutDescriptions[name] else { return schema }
            var s = schema
            s["description"] = text
            return s
        }
    }

    static let descriptions: [String: String] = [
        "list_agents": "List the coding agents running in Herdr: target (address like t3g), where (\"space / tab\"), "
            + "kind, status (working, blocked, done, idle) and title. The one marked current is the agent the developer "
            + "is looking at: \"this chat\", \"the current one\" or \"here\" mean that agent, and target \"current\" "
            + "picks it. Refer to agents by where they are or their title, not by address.",
    ]

    // MARK: running hc and herdr-app

    /// `hc` or `herdr-app` from PATH, else from ~/.local/bin, where Herdr installs them.
    static func command(_ name: String, _ env: [String: String] = ProcessInfo.processInfo.environment) -> (String, [String]) {
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init) + [NSHomeDirectory() + "/.local/bin"]
        for dir in dirs where FileManager.default.isExecutableFile(atPath: dir + "/" + name) {
            return (dir + "/" + name, [])
        }
        return ("/usr/bin/env", [name])
    }

    public typealias Runner = HerdrTools.Runner
    public typealias AsyncRunner = HerdrTools.AsyncRunner

    public static let hcAsync: AsyncRunner = { args, done in
        let (exe, lead) = command("hc")
        HerdrTools.spawn(exe, lead + args, done: done)
    }

    public static let hc: Runner = blocking(hcAsync)

    public static let app: Runner = blocking { args, done in
        let (exe, lead) = command("herdr-app")
        HerdrTools.spawn(exe, lead + args, done: done)
    }

    static func blocking(_ run: @escaping AsyncRunner) -> Runner {
        { args in
            let finished = DispatchSemaphore(value: 0)
            var out = ""
            run(args) { out = $0; finished.signal() }
            finished.wait()
            return out
        }
    }

    // MARK: tools

    /// The voice's entry point for a tool call: this backend when it's enabled, else the Herdr TUI's. `run_shell` runs
    /// no Herdr command, so it stays where it is.
    public static func dispatch(_ name: String, arguments: String, userInitiated: Bool = true) -> HerdrTools.Outcome {
        guard enabled, name != "run_shell" else { return HerdrTools.call(name, arguments: arguments, userInitiated: userInitiated) }
        let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any]) ?? [:]
        return call(name, args, userInitiated: userInitiated)
    }

    /// Waits for an agent to settle, through whichever backend is enabled.
    public static func dispatchSettle(_ target: String, done: @escaping (String) -> Void) {
        enabled ? settle(target, done: done) : HerdrTools.settle(target, done: done)
    }

    public static func call(_ name: String, _ args: [String: Any], hc: Runner = hc, app: Runner = app,
                            gate: ConfirmGate = .shared, userInitiated: Bool = true,
                            env: [String: String] = ProcessInfo.processInfo.environment) -> HerdrTools.Outcome {
        let target = args["target"] as? String ?? ""
        let confirmed = args["confirmed"] as? Bool ?? false
        func say(_ text: String) -> HerdrTools.Outcome { HerdrTools.Outcome(output: text, watch: nil) }

        switch name {
        case "list_agents":
            let current = currentAgent(app, me: env["HC_TERMINAL_ID"])
            let all = loadAgents(hc, excluding: env["HC_TERMINAL_ID"])
            // The current agent first, so a model that guesses takes the right one.
            let ordered = all.filter { $0.address == current } + all.filter { $0.address != current }
            return say(json(ordered.map { $0.row(current: $0.address == current) }))
        case "focus":
            return say(focus(target, app))
        case _ where layoutTools.contains(name):
            return layoutCall(name, args, hc: hc, app: app, gate: gate, userInitiated: userInitiated, env: env)
        case "read_agent", "prompt_agent", "answer_agent":
            break
        default:
            return say("error: \(name) isn't available with the Herdr desktop app yet")
        }

        let address: String
        switch resolve(target, in: loadAgents(hc, excluding: env["HC_TERMINAL_ID"]), current: currentAgent(app, me: env["HC_TERMINAL_ID"])) {
        case .success(let a): address = a.address
        case .failure(let e): return say(e.text)
        }

        switch name {
        case "read_agent":
            return say(read(address, args["lines"] as? Int ?? HerdrTools.reportLines, hc))
        case "prompt_agent":
            let text = args["text"] as? String ?? ""
            // Local speech recognition turns noise and the voice's own echo into words, and a small model can make an
            // instruction out of them, so every prompt is read back for a spoken yes unless that's turned off.
            if !userInitiated || confirmsPrompts(env), let stop = HerdrTools.confirmStep(
                name, action: "\(name):\(address):\(text)",
                question: "send \(agentLabel(address, hc)) this instruction: \(text)", confirmed: confirmed, gate) {
                return say(stop)
            }
            return sendPrompt(address, text, hc)
        default: // answer_agent
            let key = args["key"] as? String ?? ""
            guard HerdrTools.allowedKeys.contains(key) else { return say("error: key \(key) not allowed") }
            if HerdrTools.approvalKeys.contains(key), let stop = HerdrTools.confirmStep(
                name, action: "\(name):\(address):\(key)", question: "press \(key) to answer \(target)'s prompt",
                confirmed: confirmed, gate) {
                return say(stop)
            }
            let out = hc(["keys", address, key])
            return HerdrTools.Outcome(output: failed(out) ? out : "pressed \(key)", watch: address)
        }
    }

    /// Whether the developer's own prompts and new chats wait for a spoken yes. With an open mic, noise and echo can
    /// become words the model acts on, so yes; with hold-to-talk only what they said on purpose is heard, so they go
    /// straight through. HERDR_VOICE_CONFIRM_PROMPTS=1 or 0 decides either way. Prompts an agent's report asked for
    /// always wait for a yes.
    public static func confirmsPrompts(_ env: [String: String]) -> Bool {
        switch env["HERDR_VOICE_CONFIRM_PROMPTS"] {
        case "0": return false
        case "1": return true
        default: return !PushToTalk.enabled(env)
        }
    }

    /// What the voice is told when the developer starts talking in a chat: where it is, what it's about, and its
    /// recent screen (fenced as untrusted, like every terminal read).
    public static func contextNote(_ address: String, _ hc: Runner = hc) -> String {
        let o = object(hc(["get", address, "--json"]))
        let place = (o?["labels"] as? [String: Any])?["where"] as? String ?? address
        let title = o?["title"] as? String ?? ""
        let status = statusText(o?["status"]) ?? "unknown"
        return "[context] The developer is now talking in the chat at \(place)" + (title.isEmpty ? "" : ", \"\(title)\"")
            + " (\(address), \(status)). This conversation is that chat's own: \"this chat\" and \"here\" mean it. Don't "
            + "answer this note. Its recent screen:\n" + read(address, 15, hc)
    }

    /// "~ / 1": where an agent sits, for the orb's caption.
    public static func agentPlace(_ address: String, _ hc: Runner = hc) -> String {
        (object(hc(["get", address, "--json"]))?["labels"] as? [String: Any])?["where"] as? String ?? address
    }

    /// "~ / 1, CNC technical improvements": how the confirmation question names an agent.
    static func agentLabel(_ address: String, _ hc: Runner) -> String {
        let o = object(hc(["get", address, "--json"]))
        let place = (o?["labels"] as? [String: Any])?["where"] as? String ?? address
        let title = o?["title"] as? String ?? ""
        return title.isEmpty ? place : "\(place), \(title)"
    }

    /// Pastes the instruction and waits only until the agent reacts, so the conversation isn't held for the whole turn.
    /// `hc send` refuses to type into a blocked agent, so an open approval dialog can't be answered by accident.
    static func sendPrompt(_ address: String, _ text: String, _ hc: Runner, poll: TimeInterval = 0.5, limit: TimeInterval = 10) -> HerdrTools.Outcome {
        let before = info(hc(["get", address, "--json"]))
        let out = hc(["send", address, text, "--json"])
        if failed(out) { return HerdrTools.Outcome(output: out, watch: nil) }
        let deadline = Date().addingTimeInterval(limit)
        repeat {
            let now = info(hc(["get", address, "--json"]))
            if now.status == "blocked" {
                return HerdrTools.Outcome(output: "\(address) needs approval:\n" + read(address, 30, hc), watch: nil)
            }
            if now.status == "working" || now.turn > before.turn {
                return HerdrTools.Outcome(output: "sent; \(address) is working", watch: address)
            }
            Thread.sleep(forTimeInterval: poll)
        } while Date() < deadline
        return HerdrTools.Outcome(output: "sent; \(address) hasn't started yet", watch: address)
    }

    /// Waits until the agent stops working (done, idle or blocked), then reports it. `hc wait` checks in every
    /// few minutes, so this waits again while the agent is still working, holding no thread in between.
    public static func settle(_ address: String, runAsync: @escaping AsyncRunner = hcAsync, run: @escaping Runner = hc,
                              done: @escaping (String) -> Void) {
        runAsync(["wait", address, "--json", "--timeout", "600"]) { out in
            let obj = object(out)
            let status = statusText(obj?["status"]) ?? info(run(["get", address, "--json"])).status ?? "unknown"
            let ended = obj?["ended"] as? Bool ?? false
            if !ended, obj?["reason"] as? String == "timeout", status == "working" || status == "unknown" {
                return settle(address, runAsync: runAsync, run: run, done: done)
            }
            let state = ended ? "exited" : status
            done("Agent \(address) is now \(state). Recent output:\n" + read(address, HerdrTools.reportLines, run))
        }
    }

    static func read(_ address: String, _ lines: Int, _ hc: Runner) -> String {
        let keep = min(max(lines, 1), 200)
        let raw = hc(["read", address, "--lines", String(min(keep * 3, 300))])
        return HerdrTools.untrusted(HerdrTools.condense(raw, maxLines: keep))
    }

    // MARK: agents

    public struct Agent: Equatable {
        public let address: String
        public let kind: String
        public let status: String
        public let place: String
        public let title: String
        public let cwd: String

        func with(title: String) -> Agent {
            Agent(address: address, kind: kind, status: status, place: place, title: title.isEmpty ? self.title : title, cwd: cwd)
        }

        /// What the model sees: no folder paths, which cost tokens on every turn and rarely pick an agent.
        func row(current: Bool = false) -> [String: Any] {
            var r: [String: Any] = ["target": address, "where": place, "kind": kind, "status": status, "title": title]
            if current { r["current"] = true }
            return r
        }
    }

    /// The agents with their titles (the agent's own name for its work, e.g. "Fix login redirect"). `hc ls` has none,
    /// so each comes from `hc get`, in parallel: about 0.2 s for 15 agents.
    static func loadAgents(_ hc: Runner, excluding me: String?) -> [Agent] {
        let found = agents(hc(["ls", "--json"]), excluding: me)
        var titles = [String](repeating: "", count: found.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: found.count) { i in
            let t = object(hc(["get", found[i].address, "--json"]))?["title"] as? String ?? ""
            lock.withLock { titles[i] = t }
        }
        return zip(found, titles).map { a, t in a.with(title: t) }
    }

    /// Agents from `hc ls --json`: terminals that report a status. Plain shells don't, and the voice's own
    /// terminal is left out.
    public static func agents(_ json: String, excluding me: String? = nil) -> [Agent] {
        let rows = object(json)?["terminals"] as? [[String: Any]] ?? []
        return rows.compactMap { r in
            guard let address = r["address"] as? String, address != me,
                  let status = statusText(r["status"]), r["state"] as? String ?? "live" == "live" else { return nil }
            return Agent(address: address, kind: r["agent"] as? String ?? "", status: status,
                         place: r["where"] as? String ?? "", title: r["title"] as? String ?? "", cwd: r["cwd"] as? String ?? "")
        }
    }

    /// An address or name matches exactly; otherwise the words said must all appear in where the agent sits or its
    /// title, so "HCP 18283 tab 3" finds "HCP-18283: … / 3". More than one match is handed back to ask.
    public static func resolve(_ query: String, in agents: [Agent], current: String? = nil) -> Result<Agent, HerdrTools.FocusError> {
        let q = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .failure(.init(text: "error: say which agent")) }
        // "current", "this chat", "the one I'm looking at": the focused agent.
        let said = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { !fillers.contains($0) }
        if !said.isEmpty, said.allSatisfy(currentWords.contains) {
            guard let current, let a = agents.first(where: { $0.address == current }) else {
                return .failure(.init(text: "error: no agent is in view in Herdr; ask which one"))
            }
            return .success(a)
        }
        if let exact = agents.first(where: { $0.address.lowercased() == q || $0.place.lowercased() == q }) { return .success(exact) }
        let words = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { !fillers.contains($0) }
        let hits = agents.filter { a in
            let hay = (a.place + " " + a.title + " " + a.kind).lowercased()
            let tokens = Set(hay.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            // Numbers must match a whole token ("2" isn't in "HCP-18283"); words may be part of one.
            return !words.isEmpty && words.allSatisfy { w in w.allSatisfy(\.isNumber) ? tokens.contains(w) : hay.contains(w) }
        }
        if hits.count == 1 { return .success(hits[0]) }
        let list = (hits.isEmpty ? agents : hits).map { "\($0.place.isEmpty ? $0.address : $0.place) (\($0.address))" }
            .joined(separator: ", ")
        return .failure(.init(text: hits.isEmpty ? "error: no agent matches \(query); agents: \(list)"
                                                 : "ambiguous agent: \(list); ask which one"))
    }

    /// Words people and models add around an agent's name ("the zod PR agent", "the one in tab 2").
    static let currentWords: Set<String> = ["current", "currently", "this", "here", "focused", "active", "open", "now", "chat",
                                            "session", "conversation", "i", "m", "am", "looking", "at", "see", "my", "selected"]

    static let fillers: Set<String> = ["the", "a", "an", "agent", "agents", "one", "tab", "space", "pane", "in", "on", "of",
                                       "that", "this", "for", "with", "s"]

    // MARK: what the developer is looking at

    private static let focusLock = NSLock()
    private static var lastAgent: String?

    /// The agent shown in Herdr's focused pane (`herdr-app status`). While the developer is in the voice's own pane,
    /// or in a pane with no agent, it's the last agent they looked at.
    public static func currentAgent(_ app: Runner = app, me: String?) -> String? {
        let agent = object(app(["status"]))?["agent"] as? String
        return focusLock.withLock {
            if let agent, agent != me { lastAgent = agent }
            return lastAgent
        }
    }

    /// Notes the focused agent every 2 s, so "this chat" still means the last one looked at after clicking into the
    /// voice pane to talk.
    public static func trackFocus(me: String?) {
        DispatchQueue.global(qos: .utility).async {
            while true {
                _ = currentAgent(me: me)
                Thread.sleep(forTimeInterval: 2)
            }
        }
    }

    // MARK: focus

    /// Spaces, tabs ("space / tab") and agents from `herdr-app ls`, resolved by the same rules as the Herdr TUI.
    public static func focusTargets(_ json: String) -> [HerdrTools.FocusTarget] {
        var agents: [HerdrTools.FocusTarget] = [], spaces: [HerdrTools.FocusTarget] = [], tabs: [HerdrTools.FocusTarget] = []
        for s in object(json)?["spaces"] as? [[String: Any]] ?? [] {
            guard let sid = s["id"] as? String else { continue }
            let sname = s["name"] as? String ?? sid
            spaces.append(.init(kind: .workspace, id: sid, label: sname))
            for t in s["tabs"] as? [[String: Any]] ?? [] {
                guard let tid = t["id"] as? String else { continue }
                let place = "\(sname) / \(t["name"] as? String ?? tid)"
                tabs.append(.init(kind: .tab, id: tid, label: place))
                for term in t["terminals"] as? [[String: Any]] ?? [] where term["status"] != nil {
                    if let addr = term["terminal"] as? String {
                        agents.append(.init(kind: .agent, id: addr, label: (term["name"] as? String) ?? place))
                    }
                }
            }
        }
        return agents + spaces + tabs
    }

    static func focus(_ query: String, _ app: Runner) -> String {
        switch HerdrTools.resolveFocus(query, in: focusTargets(app(["ls"]))) {
        case .success(let t):
            let args: [String]
            switch t.kind {
            case .agent: args = ["do", "agent.focus", "--terminal", t.id]
            case .workspace: args = ["do", "space.select", "--id", t.id]
            case .tab: args = ["do", "tab.select", "--id", t.id]
            }
            let out = app(args)
            return failed(out) ? out : "focused \(t.kind == .workspace ? "space" : t.kind.rawValue) \(t.label)"
        case .failure(let e):
            return e.text
        }
    }

    // MARK: JSON

    struct Info { var status: String?; var turn: Int }

    static func info(_ json: String) -> Info {
        let o = object(json)
        return Info(status: statusText(o?["status"]), turn: o?["turn"] as? Int ?? 0)
    }

    /// `hc ls` gives the status as a string, `hc get` as {app, state}.
    static func statusText(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        return (value as? [String: Any])?["state"] as? String
    }

    static func object(_ json: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    }

    static func failed(_ out: String) -> Bool {
        let o = object(out)
        return o?["error"] != nil || out.lowercased().hasPrefix("error") || out.hasPrefix("hc: ") || out.hasPrefix("herdr-app: ")
    }

    static func json(_ value: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }
}
