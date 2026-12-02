// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import MaximaKit
import Testing
import WorksheetKit
@testable import MacsimaUI

/// What the worksheet scrolls to while Maxima works, without a session.
@MainActor
struct EvaluationFollowingTests {
    let statement = Statement(text: "x;", terminator: .show)
    let question = "<math><st>Is x positive, negative or zero?</st></math>"
    let controller: WorksheetController
    let ids: [UUID]

    init() {
        let document = WorksheetDocument()
        document.worksheet.cells = [Cell(kind: .code, input: "a;"), Cell(kind: .section, input: "S"),
                                    Cell(kind: .code, input: "b;"), Cell(kind: .code, input: "c;")]
        ids = document.worksheet.cells.map(\.id)
        controller = WorksheetController(document: document)
        controller.focusedCell = ids[0]
    }

    @Test func evaluateAllFollowsTheRunningCell() {
        controller.beginFollowing(runningCells: true)
        controller.receive(.started(index: 0, statement), for: ids[2])
        controller.flush()
        #expect(controller.evaluationScroll?.cell == ids[2])
        #expect(controller.evaluationScroll?.output == nil)
        controller.receive(.text("hello"), for: ids[2])
        controller.flush()
        #expect(controller.evaluationScroll?.output != nil)
        #expect(controller.evaluationScroll?.isNewCell == false)
    }

    @Test func oneCellScrollsOnlyForItsQuestion() {
        controller.beginFollowing(runningCells: false)
        controller.receive(.started(index: 0, statement), for: ids[2])
        controller.flush()
        #expect(controller.evaluationScroll == nil)
        controller.receive(.question(question), for: ids[2])
        #expect(controller.evaluationScroll?.cell == ids[2])
        // The question is in the model already: the request names its output.
        #expect(controller.evaluationScroll?.output != nil)
    }

    @Test func theUserGoingElsewhereStopsIt() {
        let ways: [(WorksheetController) -> Void] = [
            { $0.userScrolled() },
            { $0.focusedCell = self.ids[3] },
            { $0.selectedCells = [self.ids[3]] },
            { $0.editor(for: self.ids[0]).insertText("1", replacementRange: NSRange(location: 0, length: 0)) },
        ]
        for goElsewhere in ways {
            controller.focusedCell = ids[0]
            controller.beginFollowing(runningCells: true)
            goElsewhere(controller)
            #expect(!controller.followsEvaluation)
            controller.receive(.started(index: 0, statement), for: ids[2])
            controller.receive(.question(question), for: ids[2])
            #expect(controller.evaluationScroll == nil)
            controller.receive(.finished(.completed), for: ids[2])
        }
    }

    @Test func aQuestionUnfoldsItsSectionOnlyWhenFollowed() {
        controller.toggleFold(ids[1])
        controller.beginFollowing(runningCells: true)
        // A running cell in a folded section: its heading.
        controller.receive(.started(index: 0, statement), for: ids[2])
        controller.flush()
        #expect(controller.evaluationScroll?.cell == ids[1])
        controller.userScrolled()
        controller.receive(.question(question), for: ids[2])
        #expect(!controller.isVisible(ids[2]))
        controller.receive(.finished(.completed), for: ids[2])

        controller.beginFollowing(runningCells: true)
        controller.receive(.question(question), for: ids[2])
        #expect(controller.isVisible(ids[2]))
        #expect(controller.evaluationScroll?.cell == ids[2])
    }
}
