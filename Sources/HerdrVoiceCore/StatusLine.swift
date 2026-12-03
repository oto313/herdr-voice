import Foundation

/// The orb caption's top line: what the voice is doing right now, in a few words. Nil when it's idle and listening
/// is the normal state, so the caption can go away.
public enum StatusLine {
    public struct State: Equatable {
        public var loading = false
        public var connecting = false
        public var offline = false
        public var dormant = false
        public var muted = false
        public var holdToTalk = false
        public var talking = false
        public var speaking = false
        public var awaitingYes = false
        /// A tool call running, already described (see `tool`).
        public var tool: String?
        public var thinking = false
        /// Agents the voice is waiting on, by how the developer knows them ("~ / 1").
        public var waitingOn: [String] = []
        public init() {}
    }

    public static func text(_ s: State, key: String) -> String? {
        if s.loading { return "Loading speech models…" }
        if s.connecting { return "Connecting…" }
        if s.talking { return "Listening…" }
        if s.muted { return s.holdToTalk ? nil : "Muted" }
        if s.offline { return s.dormant ? nil : "Offline, \(s.holdToTalk ? "hold" : "press") \(key) to reconnect" }
        if s.speaking { return "Speaking" }
        if let tool = s.tool { return tool }
        if s.awaitingYes { return "Waiting for your yes" }
        if !s.waitingOn.isEmpty {
            let names = s.waitingOn.prefix(2).joined(separator: ", ") + (s.waitingOn.count > 2 ? " and \(s.waitingOn.count - 2) more" : "")
            return "Waiting for \(names) to finish"
        }
        if s.thinking { return "Thinking…" }
        return nil
    }

    /// "Sending to ~ / 1…" for a running tool call, from its name and JSON arguments.
    public static func tool(_ name: String, arguments: String) -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any]) ?? [:]
        let target = (args["target"] as? String).map { $0 == "current" ? "this chat" : $0 }
        let confirmed = args["confirmed"] as? Bool == true
        switch name {
        case "list_agents": return "Checking your agents…"
        case "read_agent": return "Reading \(target ?? "an agent")…"
        case "prompt_agent": return confirmed ? "Sending to \(target ?? "an agent")…" : "Preparing a message for \(target ?? "an agent")…"
        case "answer_agent": return "Answering \(target ?? "an agent")…"
        case "start_agent": return confirmed ? "Starting a new chat…" : "Preparing a new chat…"
        case "focus": return "Switching to \(target ?? "it")…"
        case "list_workspaces": return "Checking your spaces…"
        case "create_workspace", "create_tab": return "Creating…"
        case "rename_workspace", "rename_tab": return "Renaming…"
        case "close_workspace", "close_tab": return confirmed ? "Closing…" : "Checking what to close…"
        case "run_shell": return "Running a command…"
        default: return "Working…"
        }
    }
}
