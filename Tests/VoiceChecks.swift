import Foundation

/// Run with a synthetic clock. No speech permissions or audio devices are involved.
func voiceChecks() throws {
    var turn = VoiceTurn()
    turn.advance(at: 1)
    let first = turn.epoch
    precondition(!turn.update("  \n", at: 1.1))
    precondition(turn.update("  Open Calendar ", at: 1.2))
    precondition(turn.draft == "Open Calendar")
    precondition(turn.decision(at: 1.9, lastBuffer: 1.9, lastSound: 1.1) == .wait)
    precondition(turn.update("Open Calculator", at: 1.95))
    precondition(turn.decision(at: 2.3, lastBuffer: 2.3, lastSound: 1.7) == .wait)
    precondition(!turn.update("Open Calculator", at: 2.6))
    precondition(turn.decision(at: 2.8, lastBuffer: 2.8, lastSound: 2.7) == .wait)
    precondition(turn.decision(at: 2.8, lastBuffer: 2.8, lastSound: 1.7) == .submit)

    // A late final response for the first phrase no longer has a valid epoch.
    turn.advance(at: 2.8)
    precondition(turn.epoch != first && turn.draft.isEmpty)
    precondition(turn.decision(at: 4, lastBuffer: 4, lastSound: 1.7) == .wait)
    precondition(turn.decision(at: 10, lastBuffer: 4, lastSound: 1.7) == .lostInput)
    precondition(turn.decision(at: 55, lastBuffer: 55, lastSound: 1.7) == .renew)
    precondition(turn.update("Open Calculator", at: 55))
    precondition(turn.decision(at: 55.1, lastBuffer: 55.1, lastSound: 55) == .wait)
    precondition(turn.decision(at: 57.1, lastBuffer: 57.1, lastSound: 57) == .submit)
}
