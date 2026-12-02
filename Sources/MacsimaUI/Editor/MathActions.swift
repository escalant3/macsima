// SPDX-License-Identifier: GPL-2.0-or-later
//
// The actions and the commands they run follow wxMaxima's context menu
// (WorksheetContextMenu.cpp, MaximaCommandMenus::PopupMenu).

import Foundation
import MaximaKit
import WorksheetKit
import WXMLKit

/// What the context menu of a math output does with the selected part, or
/// with all of it. Where wxMaxima opens a wizard (Solve…), a cell with the
/// command is inserted, its first `<placeholder>` selected, not run yet.
enum MathAction: String, CaseIterable {
    case float, simplify, factor, expand, solve, substitute, integrate, differentiate, plot2D, plot3D

    var title: String {
        switch self {
        case .float: String(localized: "To Float", comment: "Math output menu")
        case .simplify: String(localized: "Simplify", comment: "Math output menu")
        case .factor: String(localized: "Factor", comment: "Math output menu")
        case .expand: String(localized: "Expand", comment: "Math output menu")
        case .solve: String(localized: "Solve…", comment: "Math output menu")
        case .substitute: String(localized: "Substitute…", comment: "Math output menu")
        case .integrate: String(localized: "Integrate…", comment: "Math output menu")
        case .differentiate: String(localized: "Differentiate…", comment: "Math output menu")
        case .plot2D: String(localized: "Plot 2D…", comment: "Math output menu")
        case .plot3D: String(localized: "Plot 3D…", comment: "Math output menu")
        }
    }

    func command(_ e: String) -> String {
        switch self {
        case .float: "float(\(e)), numer;"
        case .simplify: "ratsimp(\(e));"
        case .factor: "factor(\(e));"
        case .expand: "expand(\(e));"
        case .solve: "solve([\(e)], [<x>]);"
        case .substitute: "subst(<new>, <old>, \(e));"
        case .integrate: "integrate(\(e), <x>);"
        case .differentiate: "diff(\(e), <x>);"
        case .plot2D: "wxplot2d([\(e)], [<x>, -5, 5])$"
        case .plot3D: "wxplot3d(\(e), [<x>, -5, 5], [<y>, -5, 5])$"
        }
    }

    /// Needs something filled in before it can run.
    var isTemplate: Bool {
        switch self {
        case .float, .simplify, .factor, .expand: false
        case .solve, .substitute, .integrate, .differentiate, .plot2D, .plot3D: true
        }
    }
}

extension WorksheetController {
    /// The Maxima input of `part` of a math output, or of all of it.
    static func maximaInput(_ xml: String, part: MathSelection?) -> String {
        let out = TranslationCache.shared.translate(xml)
        guard let part, let tree = out.tree else { return out.plainText.trimmingCharacters(in: .whitespacesAndNewlines) }
        return MaximaInputText.of(tree.node(of: part), quoteStrings: out.label != nil).trimmingCharacters(in: .whitespaces)
    }

    /// Runs `action` on `expression` in a new cell below the cell `id`.
    func perform(_ action: MathAction, on expression: String, below id: UUID) {
        guard !expression.isEmpty, let index = document.worksheet.index(of: id) else { return }
        let cell = Cell(kind: .code, input: action.command(expression))
        document.insertCells([cell], at: index + 1, undo: undoManager, name: action.title)
        clearMathSelection()
        if action.isTemplate {
            // The expression itself may hold a `<...>`: the placeholder is the command's own.
            let own = (action.command("") as NSString).range(of: "<")
            let shift = action == .substitute ? 0 : (expression as NSString).length
            let place = MaximaCompletion.placeholders(in: cell.input).first { $0.location == own.location + shift }
            focus(cell.id, caret: place.map { .range($0) } ?? .end)
        } else {
            focus(cell.id, caret: .end)
            beginFollowing(runningCells: false)
            evaluate(cell.id)
        }
    }

    /// The single name `expression` is, for Add to Variables.
    static func variableName(_ expression: String) -> String? {
        let tokens = MaximaTokenizer.tokenize(expression)
        return tokens.count == 1 && tokens[0].kind == .identifier ? expression : nil
    }

    func watch(_ name: String) {
        variables.add([name])
        showSidebar(.variables)
    }
}
