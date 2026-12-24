import Testing
@testable import Edits

@Suite struct EditHistoryTests {
    private func exposed(_ value: Double) -> EditSettings {
        var settings = EditSettings()
        settings.light.exposure = value
        return settings
    }

    @Test func dragIsOneUndoStep() {
        var history = EditHistory(EditSettings())
        history.begin()
        for step in 1...20 { history.update(exposed(Double(step) / 10)) }
        history.end()
        #expect(history.current.light.exposure == 2)
        let step1 = history.undo()
        #expect(step1)
        #expect(history.current.isIdentity)
        let step2 = history.undo()
        #expect(!step2)
        let step3 = history.redo()
        #expect(step3)
        #expect(history.current.light.exposure == 2)
    }

    @Test func aChangeOutsideADragIsItsOwnStep() {
        var history = EditHistory(EditSettings())
        history.update(exposed(1))
        history.update(exposed(2))
        let step4 = history.undo()
        #expect(step4)
        #expect(history.current.light.exposure == 1)
    }

    @Test func aDragThatChangesNothingLeavesNoStep() {
        var history = EditHistory(exposed(1))
        history.begin()
        history.update(exposed(3))
        history.update(exposed(1))
        history.end()
        #expect(!history.canUndo)
    }

    @Test func aNewChangeForgetsRedo() {
        var history = EditHistory(EditSettings())
        history.update(exposed(1))
        _ = history.undo()
        history.update(exposed(-1))
        #expect(!history.canRedo)
    }

    @Test func undoDuringADragReturnsToItsStart() {
        var history = EditHistory(exposed(1))
        history.begin()
        history.update(exposed(4))
        let step5 = history.undo()
        #expect(step5)
        #expect(history.current.light.exposure == 1)
    }
}
