// SPDX-License-Identifier: GPL-2.0-or-later
//
// When the view follows the evaluation, and what stops it, is modelled on
// wxMaxima's FollowEvaluation and ScrolledAwayFromEvaluation (Worksheet.cpp).

import AppKit
import SwiftUI
import WorksheetKit

/// Where the worksheet scrolls to show what Maxima is doing.
struct EvaluationScroll: Equatable {
    var cell: UUID
    /// The output to bring into view; nil for the cell itself.
    var output: Int?
    /// The cell changed since the last request: the lazy stack may not have
    /// made it yet, so it has to come into view before its outputs.
    var isNewCell: Bool
    var serial: Int
}

/// Following the evaluation: Evaluate All scrolls along with the cells as
/// they run, and a question comes into view however its cell was started.
/// Scrolling, typing, or moving to another cell stops it, until the next
/// evaluation, an answer, or Follow Evaluation.
extension WorksheetController {
    /// The view moves with the evaluation right now.
    var scrollsWithEvaluation: Bool { followsEvaluation && (followsRunningCells || asking != nil) }

    /// Evaluation starts; call before the cells are sent. Cells added to a
    /// run the user scrolled away from don't bring the view back.
    func beginFollowing(runningCells: Bool) {
        guard running.isEmpty || runningCells else { return }
        settleTask?.cancel()
        settleTask = nil
        followsEvaluation = true
        followsRunningCells = runningCells
        evaluatingCell = nil
        evaluationScroll = nil
    }

    /// The user works somewhere else.
    func stopFollowing() {
        if followsEvaluation { followsEvaluation = false }
    }

    /// Moves the focus for the app, not the user: the following goes on.
    func keepingFollowing(_ body: () -> Void) {
        let follows = followsEvaluation
        body()
        followsEvaluation = follows
    }

    /// Go to Question and Follow Evaluation (wxMaxima's Follow button).
    public func followEvaluation() {
        guard !running.isEmpty else { return }
        followsEvaluation = true
        followsRunningCells = true
        evaluationScroll = nil
        if let asking {
            reveal(asking)
            answerFocusRequest += 1
        }
        scrollToEvaluation()
    }

    /// Scrolls to the running cell's latest output, or to its question.
    func scrollToEvaluation() {
        guard scrollsWithEvaluation, let id = asking ?? evaluatingCell,
              let index = document.worksheet.index(of: id) else { return }
        var target = id
        var output: Int?
        if let heading = document.worksheet.foldedAncestors(of: index).first {
            target = document.worksheet.cells[heading].id
        } else if !document.worksheet.cells[index].isHidden {
            output = document.worksheet.cells[index].outputs.lastIndex { $0 != .text("") }
        }
        evaluationScroll = EvaluationScroll(cell: target, output: output, isNewCell: evaluationScroll?.cell != target,
                                            serial: (evaluationScroll?.serial ?? 0) + 1)
    }

    /// A cell changed its height: math and plots are drawn after their
    /// output arrived, which moves what is below them.
    func cellResized() {
        guard scrollsWithEvaluation, evaluationScroll != nil else { return }
        DispatchQueue.main.async { self.scrollToEvaluation() }
    }

    /// An editor got the keyboard. While the view scrolls with the
    /// evaluation, the focused cell's editor leaves the window and the
    /// keyboard falls to any editor in sight; that one gives it up again, or
    /// the next keystrokes would land in a cell the user never went to.
    func editorTookFocus(_ id: UUID) {
        guard scrollsWithEvaluation, id != focusedCell, !Self.userMovesFocus else { return noteFocus(id) }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusedCell != id, let editor = self.existingEditor(for: id),
                  let window = editor.window, window.firstResponder === editor else { return }
            window.makeFirstResponder(nil)
        }
    }

    /// A click or Tab is being handled (`currentEvent` can be an old event).
    private static var userMovesFocus: Bool {
        guard let event = NSApp?.currentEvent, ProcessInfo.processInfo.systemUptime - event.timestamp < 0.5 else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown: return true
        case .keyDown: return event.keyCode == 48
        default: return false
        }
    }

    /// The answer field is gone. The focus goes back to the current cell,
    /// but not when that would scroll away from a run being followed.
    func answerFieldClosed() {
        if followsEvaluation, followsRunningCells, !isOnScreen(focusedCell) { return }
        requestFocus()
    }

    /// Nothing runs any more. The last outputs are still being drawn, so the
    /// following ends a moment later. If it left the focused cell behind,
    /// the cursor goes to the last cell that ran, as in wxMaxima.
    func evaluationEnded() {
        if !runStopped { tell(runFailed ? .failed : .finished) }
        runFailed = false
        runStopped = false
        guard followsEvaluation, followsRunningCells else { return stopFollowing() }
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, self.followsEvaluation else { return }
            self.stopFollowing()
            guard let last = self.evaluatingCell, last != self.focusedCell, self.isVisible(last),
                  !self.isOnScreen(self.focusedCell), let window = self.window,
                  // Not while a panel's field has the keyboard.
                  window.firstResponder === window || window.firstResponder is CellTextView else { return }
            self.noteFocus(last)
            if let editor = self.existingEditor(for: last), editor.window === window { window.makeFirstResponder(editor) }
            // Its output may have pushed its input out of view: stay at the output.
            self.followsFocus = false
        }
    }

    /// Where the cell is in the evaluation, for its bar.
    func runState(of id: UUID) -> CellRunState {
        guard running.contains(id) else { return .idle }
        return asking == id ? .asking : evaluatingCell == id ? .running : .queued
    }

    /// Tells a user who is in another app.
    func tell(_ notice: EvaluationNotice) {
        if isInBackground(), AppSettings.notifyInBackground { notify(notice, self) }
    }

    func isOnScreen(_ id: UUID?) -> Bool {
        guard let id, let editor = existingEditor(for: id), editor.window != nil else { return false }
        return !editor.visibleRect.isEmpty
    }
}
