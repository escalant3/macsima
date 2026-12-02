// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing
import WorksheetKit
@testable import MacsimaUI

@MainActor
struct MathActionTests {
    /// Every template selects its own first placeholder, whatever the expression's length.
    @Test(arguments: MathAction.allCases.filter(\.isTemplate), ["x", "a*x^2+b"])
    func templatesSelectTheirPlaceholder(_ action: MathAction, _ expression: String) throws {
        let document = WorksheetDocument()
        let controller = WorksheetController(document: document)
        let first = document.worksheet.cells[0].id
        controller.perform(action, on: expression, below: first)
        let cell = document.worksheet.cells[1]
        #expect(cell.input == action.command(expression))
        #expect(controller.focusedCell == cell.id)
        guard case .range(let range)? = controller.caretRequest?.place else { Issue.record("no placeholder selected"); return }
        #expect((cell.input as NSString).substring(with: range) == (action == .substitute ? "<new>" : "<x>"))
        #expect(controller.running.isEmpty, "not run yet")
    }

    @Test func onlyASingleNameCanBeWatched() {
        #expect(WorksheetController.variableName("alpha") == "alpha")
        #expect(WorksheetController.variableName("x+1") == nil)
        #expect(WorksheetController.variableName("42") == nil)
    }
}
