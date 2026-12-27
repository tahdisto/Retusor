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

    /// Shift-Command-Z in the middle of a drag, or Command-Z before it has moved.
    @Test func aStepThatLeadsNowhereDoesNotBreakUpTheDrag() {
        var history = EditHistory(EditSettings())
        history.begin()
        let back = history.undo()
        for step in 1...5 { history.update(exposed(Double(step) / 10)) }
        #expect(!history.canRedo)
        let forth = history.redo()
        #expect(!back && !forth)
        for step in 6...20 { history.update(exposed(Double(step) / 10)) }
        history.end()
        #expect(history.current.light.exposure == 2)
        history.undo()
        #expect(history.current.isIdentity && !history.canUndo)
    }

    @Test func whatADragWillForgetIsNotOffered() {
        var history = EditHistory(EditSettings())
        history.update(exposed(1))
        history.undo()
        history.begin()
        #expect(history.canRedo)
        history.update(exposed(3))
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

    /// Settings that were reached elsewhere: a step back or forward if that leads there, and otherwise a new one.
    @Test func goingSomewhereTakesTheShortWay() {
        var a = EditSettings(), b = EditSettings(), c = EditSettings()
        (a.light.exposure, b.light.exposure, c.light.exposure) = (1, 2, 3)
        var history = EditHistory(a)
        history.update(b)
        history.go(to: a)
        #expect(history.current == a && !history.canUndo && history.canRedo)
        history.go(to: b)
        #expect(history.current == b && history.canUndo && !history.canRedo)
        history.go(to: c)
        #expect(history.current == c)
        history.undo()
        #expect(history.current == b)
    }
}
