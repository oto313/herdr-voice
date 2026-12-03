import Foundation

/// Hold-to-talk framing for the mic (HERDR_VOICE_PUSH_TO_TALK=1). While the key is held every chunk is sent, from
/// the first one, with no level gate: a soft voice isn't clipped and nothing else is ever sent. Releasing the key
/// ends the utterance at once, with no wait for silence, so echo, background talk and noise can't start, extend or
/// interrupt a turn.
public struct PushToTalk: Equatable {
    public private(set) var isOpen = false

    public init() {}

    public static func enabled(_ env: [String: String]) -> Bool {
        ["1", "true", "on", "yes"].contains(env["HERDR_VOICE_PUSH_TO_TALK"]?.lowercased() ?? "")
    }

    public struct Step: Equatable {
        /// Send this chunk.
        public let send: Bool
        /// It starts an utterance.
        public let opened: Bool
        /// It ends one: send it, then mark the input paused.
        public let closed: Bool
    }

    /// One 20 ms mic chunk, with whether the key is held right now.
    public mutating func step(held: Bool) -> Step {
        defer { isOpen = held }
        switch (isOpen, held) {
        case (false, true): return Step(send: true, opened: true, closed: false)
        case (true, true): return Step(send: true, opened: false, closed: false)
        case (true, false): return Step(send: true, opened: false, closed: true)
        case (false, false): return Step(send: false, opened: false, closed: false)
        }
    }
}
