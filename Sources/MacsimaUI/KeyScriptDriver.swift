// SPDX-License-Identifier: GPL-2.0-or-later

#if DEBUG
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WorksheetKit
import WXMLKit

/// Drives the app from a script of key events, for checking the editor
/// without Accessibility permission: synthesized NSEvents are posted to the
/// app's own event queue, the same path as typing (text views, onKeyPress,
/// menu key equivalents, undo grouping). `key` events with a key code are
/// made from CGEvents, as the keyboard makes them; XCUITest (Tests/UITests)
/// covers real keystrokes. Launch with `-MacsimaKeyScript <file>`. Debug builds only.
///
/// Lines: `type <text>` (`{repo}` stands for the repository's path), `key <name> [cmd] [shift] [option] [control]` (names: return,
/// delete, escape, tab, up, down, left, right, or one character), `menu <item title>`,
/// `wait <seconds>`, `appearance dark|light|system`, `sheet <button>`, `procs <path>`, `find-replacement <text>`, `find-replace-all`, `resize <width> <height>`, `click-bar <cell> [shift]`, `scroll-to <cell>`, `toggle-fold <cell>`, `help <topic>`, `help-back`, `sidebar <tab>`, `watch <names>`, `watch-all`, `setting <key> <value>`, `export <kind> <path>`, `save-copy <type> <path>`, `open-copy <fixture> <path>`, `debug <command>`, `debug-on-error on|off`, `to-maxima`, `interrupt`, `unwatch <name>`, `contents-click <n>`, `insert-image <path>`, `copy-output <cell> <output> <kind>`, `pasteboard <path>`, `dump <path>` (cells as JSON), `shot <path>` (the key
/// window), `shot-key <path>` (whatever window is key, such as Settings), `undo-state <tag>` (logs what Cmd+Z would do), `quit`
/// (discarding changes). `#` starts a comment. It refuses to run when a
/// document outside `.build/keyscripts` is open (a restored window, say).
@MainActor
enum KeyScriptDriver {
    private static var started = false

    static func startIfRequested() {
        guard !started else { return }
        started = true
        guard let path = UserDefaults.standard.string(forKey: "MacsimaKeyScript"),
              let script = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            // Never type into the user's own documents (a restored window, say):
            // only untitled worksheets and files under .build/keyscripts.
            if TestGuard.refuseIfForeign(allowed: "/.build/keyscripts/", log: log) { return }
            CellClipboard.pasteboard = TestGuard.pasteboard
            NSApp.activate()
            documentWindow?.makeKeyAndOrderFront(nil)
            // Synthesized keys only reach an active app: say when another app
            // takes over (someone using the Mac while a script runs).
            NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                   object: nil, queue: .main) { _ in
                let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
                FileHandle.standardError.write(Data("KeyScriptDriver: app lost focus to \(front)\n".utf8))
            }
            log("app active: \(NSApp.isActive), key window: \(NSApp.keyWindow != nil)")
            for raw in script.split(separator: "\n").map(String.init) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                await run(line)
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    static func run(_ line: String) async {
        let (word, rest) = split(line)
        switch word {
        case "type":
            // Paced like typing, so SwiftUI can push each edit through the binding.
            // `{repo}`: Maxima works in the worksheet's folder, not where run.sh was started.
            for ch in rest.replacingOccurrences(of: "{repo}", with: FileManager.default.currentDirectoryPath) {
                send(String(ch), ignoring: String(ch), keyCode: 0, flags: [])
                try? await Task.sleep(for: .milliseconds(25))
            }
        case "key":
            let parts = rest.split(separator: " ").map(String.init)
            guard let name = parts.first else { return }
            var flags: NSEvent.ModifierFlags = []
            if parts.contains("cmd") { flags.insert(.command) }
            if parts.contains("shift") { flags.insert(.shift) }
            if parts.contains("option") { flags.insert(.option) }
            if parts.contains("control") { flags.insert(.control) }
            var (chars, code) = keys[name] ?? (name, keyCodes[name] ?? 0)
            var ignoring = chars
            // As a keyboard sends a shifted letter (seen with XCUITest's real
            // Cmd+Shift+G): charactersIgnoringModifiers keeps Shift ("G"),
            // while characters is lowercase when Command is down.
            if flags.contains(.shift), name.count == 1 {
                ignoring = chars.uppercased()
                chars = flags.contains(.command) ? chars.lowercased() : chars.uppercased()
            }
            if !flags.intersection([.command, .control]).isEmpty {
                refreshMenus(NSApp.mainMenu)
                try? await Task.sleep(for: .milliseconds(100))
            }
            send(chars, ignoring: ignoring, keyCode: code, flags: flags)
        case "menu":
            refreshMenus(NSApp.mainMenu)
            try? await Task.sleep(for: .milliseconds(100))
            if let item = findMenuItem(rest, in: NSApp.mainMenu), let menu = item.menu {
                menu.performActionForItem(at: menu.index(of: item))
            } else {
                log("no menu item \(rest)")
            }
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int((Double(rest) ?? 1) * 1000)))
        case "responder":
            // Debugging aid: who has the keyboard focus.
            let responder = NSApp.keyWindow?.firstResponder
            let text = (responder as? NSTextView)?.string ?? ""
            log("responder \(rest): \(responder.map { String(describing: type(of: $0)) } ?? "nil") \(text.prefix(20).debugDescription)")
        case "menu-info":
            // Debugging aid: a menu item's key equivalent.
            refreshMenus(NSApp.mainMenu)
            if let item = findMenuItem(rest, in: NSApp.mainMenu) {
                log("menu-info \(rest): \(item.keyEquivalent.debugDescription) mask \(item.keyEquivalentModifierMask.rawValue) enabled \(item.isEnabled)")
            }
        case "sheet":
            // Presses a button of the sheet on the document window (the
            // save sheet when closing an edited worksheet).
            guard let sheet = NSApp.orderedWindows.compactMap(\.attachedSheet).first ?? NSApp.keyWindow?.attachedSheet else {
                log("no sheet"); return
            }
            let buttons = allButtons(in: sheet.contentView)
            if let button = buttons.first(where: { $0.title == rest }) {
                button.performClick(nil)
            } else {
                log("no button \(rest) in the sheet: \(buttons.map(\.title))")
            }
        case "procs":
            // The app's child processes (one Maxima per window), one per line.
            let p = Process()
            p.executableURL = URL(filePath: "/bin/ps")
            p.arguments = ["-A", "-o", "ppid=,pid=,command="]
            let pipe = Pipe()
            p.standardOutput = pipe
            try? p.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let own = String(getpid())
            let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").filter {
                $0.split(separator: " ", omittingEmptySubsequences: true).first.map(String.init) == own
                    && !$0.contains("/bin/ps")
            }
            try? lines.joined(separator: "\n").write(toFile: rest, atomically: true, encoding: .utf8)
        case "appearance":
            // dark, light, or system (the user's setting).
            NSApp.appearance = rest == "dark" ? NSAppearance(named: .darkAqua)
                : rest == "light" ? NSAppearance(named: .aqua) : nil
        case "find-replacement":
            // The replacement field's text (typing goes to the query field).
            WorksheetController.keyController?.find.replacement = rest
        case "find-replace-all":
            WorksheetController.keyController?.find.replaceAll()
        case "click-bar":
            // `click-bar <cell> [shift]` (0-based): a click on the cell's bar.
            let parts = rest.split(separator: " ").map(String.init)
            if let c = Int(parts.first ?? ""), let controller = WorksheetController.keyController,
               c < controller.document.worksheet.cells.count {
                controller.clickBar(controller.document.worksheet.cells[c].id, extend: parts.contains("shift"))
            }
        case "scroll-to":
            // `scroll-to <cell>` (0-based): focuses the cell, scrolling it into view.
            if let c = Int(rest), let controller = WorksheetController.keyController,
               c < controller.document.worksheet.cells.count {
                controller.focusedCell = controller.document.worksheet.cells[c].id
            }
        case "insert-image":
            // `insert-image <path>`: Cell › Insert Image… without the open panel.
            WorksheetController.keyController?.insertImage(from: URL(filePath: rest))
        case "help":
            // `help <topic>`: what clicking a link in the manual panel does.
            WorksheetController.keyController?.help.lookUp(rest)
        case "sidebar":
            // `sidebar contents|variables|manual|symbols|hide`.
            if let c = WorksheetController.keyController {
                if let tab = SidebarTab(rawValue: rest) { c.showSidebar(tab) } else { c.showsSidebar = false }
            }
        case "symbol-click":
            // `symbol-click <glyph>`: what clicking it in the Symbols panel does.
            WorksheetController.keyController?.insertSymbol(rest)
        case "watch":
            // `watch <name> ...`: typed into the variables panel.
            WorksheetController.keyController?.variables.add(rest.split(separator: " ").map(String.init))
        case "setting":
            // `setting <key> <value>`: as the Settings window does, in the
            // scripts' own settings store (never the user's).
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, AppSettings.store !== UserDefaults.standard else { log("setting refused"); return }
            if let number = Double(parts[1]) { AppSettings.store.set(number, forKey: parts[0]) }
            else if parts[1] == "true" || parts[1] == "false" { AppSettings.store.set(parts[1] == "true", forKey: parts[0]) }
            else { AppSettings.store.set(parts[1], forKey: parts[0]) }
        case "export":
            // `export html|latex|mac <path>`: File › Export without the panel.
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, let kind = ExportKind(rawValue: parts[0]), let url = scriptFile(parts[1]) {
                WorksheetController.keyController?.write(kind, to: url)
            }
        case "save-copy":
            // `save-copy wxm|wxmx <path>`: Save To in that format.
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, let url = scriptFile(parts[1]),
               let document = documentWindow?.windowController?.document as? NSDocument {
                let type = parts[0] == "wxm" ? UTType.wxm.identifier : UTType.wxmx.identifier
                await withCheckedContinuation { c in
                    document.save(to: url, ofType: type, for: .saveToOperation) { error in
                        if let error { log("save-copy: \(error)") }
                        c.resume()
                    }
                }
            }
        case "open-copy":
            // `open-copy <fixture> <path>`: copies a fixture under .build/keyscripts and opens it.
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, let url = scriptFile(parts[1]) {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.copyItem(at: URL(filePath: parts[0]), to: url)
                _ = try? await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
            }
        case "debug":
            // `debug <command>`: a debugger button (:next, :bt) or the field.
            WorksheetController.keyController?.debugCommand(rest)
        case "debug-on-error":
            WorksheetController.keyController?.setDebugOnError(rest != "off")
        case "to-maxima":
            WorksheetController.keyController?.returnToMaxima()
        case "interrupt":
            WorksheetController.keyController?.interrupt()
        case "watch-all":
            WorksheetController.keyController?.variables.addAll()
        case "unwatch":
            WorksheetController.keyController?.variables.remove(rest)
        case "contents-click":
            // `contents-click <n>`: the n-th heading (0-based) in the contents panel.
            if let n = Int(rest), let c = WorksheetController.keyController {
                let headings = c.document.worksheet.cells.filter { $0.kind.isHeading }
                if n < headings.count { c.goToHeading(headings[n].id) }
            }
        case "help-back":
            WorksheetController.keyController?.help.back()
        case "toggle-fold":
            // `toggle-fold <cell>` (0-based): the triangle in a cell's gutter.
            if let c = Int(rest), let controller = WorksheetController.keyController,
               c < controller.document.worksheet.cells.count {
                let cell = controller.document.worksheet.cells[c]
                if cell.kind.isHeading { controller.toggleFold(cell.id) } else { controller.toggleHidden(cell.id) }
            }
        case "copy-output":
            // `copy-output <cell> <output> input|latex|mathml|image` (0-based), as the output's menu does.
            let parts = rest.split(separator: " ").map(String.init)
            if parts.count == 3, let c = Int(parts[0]), let o = Int(parts[1]), let kind = OutputCopy.Kind(rawValue: parts[2]),
               let cells = WorksheetController.keyController?.document.worksheet.cells, c < cells.count, o < cells[c].outputs.count,
               case .math(let xml) = cells[c].outputs[o] {
                OutputCopy.copy(xml, as: kind, scale: WorksheetController.keyController?.scale ?? 1)
            } else {
                log("copy-output: no math output \(rest)")
            }
        case "math-action":
            // `math-action <cell> <output> <action>` (0-based): an output's menu, on all of it.
            let parts = rest.split(separator: " ").map(String.init)
            if parts.count == 3, let c = Int(parts[0]), let o = Int(parts[1]), let action = MathAction(rawValue: parts[2]),
               let controller = WorksheetController.keyController, c < controller.document.worksheet.cells.count,
               o < controller.document.worksheet.cells[c].outputs.count,
               case .math(let xml) = controller.document.worksheet.cells[c].outputs[o] {
                controller.perform(action, on: WorksheetController.maximaInput(xml, part: nil), below: controller.document.worksheet.cells[c].id)
            } else {
                log("math-action: no math output \(rest)")
            }
        case "pasteboard":
            // The pasteboard's types, text and picture size, as JSON.
            let pb = OutputCopy.pasteboard
            var info: [String: Any] = ["types": pb.types?.map(\.rawValue) ?? [], "string": pb.string(forType: .string) ?? NSNull()]
            if let png = pb.data(forType: .png), let image = NSImage(data: png) {
                info["image"] = [Int(image.size.width), Int(image.size.height)]
            }
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(filePath: rest))
            }
        case "resize":
            // The key window's content size in points: `resize <width> <height>`.
            let size = rest.split(separator: " ").compactMap { Double($0) }
            if size.count == 2, let window = documentWindow {
                window.setContentSize(CGSize(width: size[0], height: size[1]))
            }
        case "dump":
            dump(to: rest)
        case "shot":
            if let window = documentWindow {
                let p = Process()
                p.executableURL = URL(filePath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l", String(window.windowNumber), rest]
                try? p.run()
                p.waitUntilExit()
            }
        case "shot-key":
            // `shot-key <path>`: the key window, such as Settings.
            if let window = NSApp.keyWindow {
                let p = Process()
                p.executableURL = URL(filePath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l", String(window.windowNumber), rest]
                try? p.run()
                p.waitUntilExit()
            }
        case "undo-state":
            // Debugging aid: what Cmd+Z would do right now.
            let undo = NSApp.keyWindow?.undoManager
            log("undo-state \(rest): level \(undo?.groupingLevel ?? -1), canUndo \(undo?.canUndo ?? false), action \"\(undo?.undoActionName ?? "")\", groupsByEvent \(undo?.groupsByEvent ?? false), same as controller's \(undo === WorksheetController.keyController?.undoManager)")
        case "quit":
            // Discard changes, so no "save changes?" sheet stops the quit.
            NSDocumentController.shared.documents.forEach { $0.updateChangeCount(.changeCleared) }
            // From the run loop, as a real quit arrives: terminating inside this
            // main-actor task would block the delegate's shutdown task.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        default:
            log("unknown line: \(line)")
        }
    }

    private static let keys: [String: (String, UInt16)] = [
        "return": ("\r", 36), "delete": ("\u{7F}", 51), "backspace": ("\u{8}", 51), "escape": ("\u{1B}", 53), "tab": ("\t", 48),
        "up": (String(UnicodeScalar(NSUpArrowFunctionKey)!), 126),
        "down": (String(UnicodeScalar(NSDownArrowFunctionKey)!), 125),
        "left": (String(UnicodeScalar(NSLeftArrowFunctionKey)!), 123),
        "right": (String(UnicodeScalar(NSRightArrowFunctionKey)!), 124),
    ]
    private static let keyCodes: [String: UInt16] = [
        "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "r": 15, "z": 6, ".": 47, "n": 45, "s": 1, "f": 3, "g": 5, "e": 14, "/": 44, "=": 24, "-": 27, "w": 13,
        "c": 8, "x": 7, "v": 9, "a": 0, "[": 33, "]": 30, "b": 11, "i": 34, "u": 32,
    ]

    /// The key window, or else the frontmost document window (the app may
    /// not be active when launched from a terminal).
    static var documentWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeKey }
    }

    /// Delivers like NSApplication.sendEvent does for an active app: menu key
    /// equivalents first, then the window's first responder.
    private static func send(_ characters: String, ignoring: String, keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        guard let window = documentWindow else { log("no window"); return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = keyCode != 0 && keyCode != 51
                    ? hardwareLikeEvent(keyCode: keyCode, down: type == .keyDown, flags: flags)
                    : NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: keyCode) else { continue }
            if NSApp.isActive {
                // Through the app's event queue, so every event completes a real
                // event-loop cycle (AppKit closes undo groups at the end of one;
                // calling sendEvent directly left typing groups open).
                NSApp.postEvent(event, atStart: false)
            } else if type == .keyDown, !flags.intersection([.command, .control]).isEmpty,
                      NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
                continue
            } else {
                window.sendEvent(event)
            }
        }
    }

    /// A key event made from a CGEvent, as the keyboard makes them: AppKit
    /// translates the key code through the keyboard layout, which menu
    /// matching needs for shifted keys (Cmd+Shift+G matched nothing when the
    /// event was made from characters alone).
    private static func hardwareLikeEvent(keyCode: UInt16, down: Bool, flags: NSEvent.ModifierFlags) -> NSEvent? {
        guard let cg = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down) else { return nil }
        var cgFlags: CGEventFlags = []
        if flags.contains(.command) { cgFlags.insert(.maskCommand) }
        if flags.contains(.shift) { cgFlags.insert(.maskShift) }
        if flags.contains(.option) { cgFlags.insert(.maskAlternate) }
        if flags.contains(.control) { cgFlags.insert(.maskControl) }
        cg.flags = cgFlags
        return NSEvent(cgEvent: cg)
    }

    /// What AppKit does before showing a menu or matching a key equivalent:
    /// lets each menu's delegate (SwiftUI) rebuild its items, then validates.
    private static func refreshMenus(_ menu: NSMenu?) {
        guard let menu else { return }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        for item in menu.items { refreshMenus(item.submenu) }
    }

    private static func allButtons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        if let button = view as? NSButton { return [button] }
        return view.subviews.flatMap { allButtons(in: $0) }
    }

    private static func findMenuItem(_ title: String, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.title == title { return item }
            if let found = findMenuItem(title, in: item.submenu) { return found }
        }
        return nil
    }

    /// A path the scripts may write: under .build/keyscripts only.
    private static func scriptFile(_ path: String) -> URL? {
        let url = URL(filePath: path, relativeTo: URL(filePath: FileManager.default.currentDirectoryPath + "/")).standardizedFileURL
        guard url.path.contains("/.build/keyscripts/") else { log("refusing to write \(path)"); return nil }
        return url
    }

    private static func dump(to path: String) {
        guard let controller = WorksheetController.keyController else { log("no controller"); return }
        let cells = controller.document.worksheet.cells.map { cell -> [String: Any] in
            ["kind": cell.kind.rawValue, "input": cell.input, "outputs": cell.outputs.map(describe),
             "label": cell.inputLabel ?? -1, "stale": controller.staleCells.contains(cell.id),
             "runState": controller.runState(of: cell.id).rawValue,
             "focused": cell.id == controller.focusedCell,
             "folded": cell.isFolded, "hidden": cell.isHidden,
             "formats": TextFormatting.attributes(cell.textFormats).map { "\($0.0)=\($0.1)" },
             "editorText": controller.existingEditor(for: cell.id)?.string ?? NSNull(),
             "images": cell.outputs.compactMap { output -> [String: Any]? in
                 switch output {
                 case .image(let data, _, _, let a):
                     return ["ppi": a["ppi"] ?? "", "pixels": NSBitmapImageRep(data: data)?.pixelsWide ?? -1]
                 case .animation(let frames, _, _, let a):
                     return ["ppi": a["ppi"] ?? "", "pixels": frames.first.flatMap { NSBitmapImageRep(data: $0)?.pixelsWide } ?? -1]
                 default: return nil
                 }
             },
             "inWindow": controller.existingEditor(for: cell.id)?.window != nil,
             "backgrounds": controller.existingEditor(for: cell.id).map { describe($0)["backgrounds"] ?? [] } ?? [],
             "errorMarks": controller.errorMarks[cell.id].map { marks -> [String: Any] in
                 ["statements": marks.statements.map { [$0.location, $0.length] },
                  "spots": marks.spots.map { [$0.location, $0.length] }, "current": marks.text == cell.input]
             } ?? NSNull()]
        }
        var info: [String: Any] = ["cells": cells, "state": controller.sessionState.rawValue,
                                   "status": controller.statusMessage ?? "", "running": controller.running.count,
                                   "appearance": NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"]
        // Following the evaluation: the cells in view, the one asking, and the answer field.
        info["onScreen"] = controller.document.worksheet.cells.indices.filter { controller.isOnScreen(controller.document.worksheet.cells[$0].id) }
        info["asking"] = controller.asking.flatMap { controller.document.worksheet.index(of: $0) } ?? -1
        info["follows"] = controller.followsEvaluation
        let field = (NSApp.keyWindow?.firstResponder as? NSTextView).flatMap { $0 is CellTextView ? nil : $0 }
        info["answerField"] = field.map { !$0.visibleRect.isEmpty } ?? false
        info["zoom"] = controller.document.worksheet.zoom
        let ids = controller.document.worksheet.cells.map(\.id)
        info["visible"] = controller.document.worksheet.visibleIndices
        info["selectedCells"] = controller.selectedCells.compactMap { ids.firstIndex(of: $0) }
        info["firstResponder"] = NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? ""
        info["renders"] = MathSnapshotRenderer.shared.recent.map { r -> [String: Any] in
            ["label": r.label.map { MathOutput.parseLabel(altCopy: nil, text: $0).name } ?? "",
             "annotation": r.label.flatMap { MathOutput.parseLabel(altCopy: nil, text: $0).annotation } ?? "", "wrap": r.wrap.map { Int($0) } ?? -1,
             "width": Int(r.size.width), "height": Int(r.size.height), "natural": Int(r.natural)]
        }
        info["renderTimeouts"] = MathSnapshotRenderer.shared.timeouts
        info["windowWidth"] = Int(documentWindow?.contentLayoutRect.width ?? 0)
        // The focused editor's caret against the worksheet's visible area, in window points.
        if let editor = (NSApp.keyWindow?.firstResponder as? CellTextView) ?? controller.focusedCell.flatMap(controller.existingEditor(for:)),
           let scroll = editor.enclosingScrollView,
           let caret = editor.caretRect(at: editor.selectedRange().location) {
            let c = editor.convert(caret, to: nil)
            var v = scroll.convert(scroll.bounds, to: nil)
            let insets = scroll.contentInsets
            v.origin.y += insets.bottom
            v.size.height -= insets.top + insets.bottom
            info["caret"] = ["visible": v.minY <= c.minY && c.maxY <= v.maxY,
                             "caretTop": Int(c.maxY), "caretBottom": Int(c.minY),
                             "visibleTop": Int(v.maxY), "visibleBottom": Int(v.minY)]
        }
        let find = controller.find
        info["find"] = ["visible": find.isVisible, "query": find.query, "status": find.status,
                        "current": find.current ?? -1, "count": find.matches.count] as [String: Any]
        if let current = find.current, current < find.matches.count,
           let editor = controller.existingEditor(for: find.matches[current].cell) {
            info["findSelection"] = [editor.selectedRange().location, editor.selectedRange().length]
        }
        let help = controller.help
        info["help"] = ["visible": controller.showsSidebar && controller.sidebarTab == .manual, "pending": help.pending ?? NSNull(), "topic": help.page?.topic ?? NSNull(),
                        "entries": help.page?.entries.map(\.name) ?? [], "related": help.page?.related.count ?? 0,
                        "error": help.page?.error ?? NSNull(), "history": help.history,
                        "find": ["query": help.find.query, "status": help.find.status, "focus": help.find.hasFocus] as [String: Any]] as [String: Any]
        info["debugger"] = ["level": controller.debugLevel ?? -1, "debugOnError": controller.debugOnError,
                            "location": controller.debugLocation.map { "\(URL(filePath: $0.path).lastPathComponent):\($0.line)" } ?? "",
                            "source": controller.debugLocation?.source ?? "", "lisp": controller.inLispMode] as [String: Any]
        info["statusBar"] = ["busy": controller.busySince != nil, "cpu": controller.cpuPercent ?? -1,
                             "last": controller.lastDuration.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 } ?? -1] as [String: Any]
        refreshMenus(NSApp.mainMenu)
        info["menus"] = ["Open Recent", "Export", "HTML…", "LaTeX…", "Maxima Batch File…"].filter { findMenuItem($0, in: NSApp.mainMenu) != nil }
        // In the app's language (l10n key script).
        info["menuBar"] = NSApp.mainMenu?.items.map(\.title) ?? []
        info["stateLabel"] = WorksheetToolbar.label(controller.sessionState)
        info["sidebar"] = controller.showsSidebar ? controller.sidebarTab.rawValue : "hidden"
        info["watch"] = controller.variables.names.map { name -> [String: Any] in
            let v = controller.variables.values[name]
            return ["name": name, "kind": v.map { "\($0.kind)" } ?? "pending", "text": v?.text ?? "", "cut": v?.isCut ?? false]
        }
        info["watchAttributes"] = controller.document.worksheet.extraAttributes.filter { $0.key.hasPrefix("variables_") }
        if let popup = CompletionPopup.current, popup.isShown {
            info["completion"] = ["items": popup.items.map(\.insertion),
                                  "selected": popup.selected?.insertion ?? NSNull(),
                                  "worksheet": popup.items.filter { $0.source == .worksheet }.map(\.insertion),
                                  "symbols": popup.items.filter { $0.source == .symbol }.map(\.insertion)] as [String: Any]
        }
        if let editor = NSApp.keyWindow?.firstResponder as? CellTextView {
            info["editor"] = describe(editor)
        }
        let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: URL(filePath: path))
    }

    /// The focused editor: its selection and its coloured ranges as
    /// `text=colorName` (rendering attributes, which the model doesn't hold).
    private static func describe(_ editor: CellTextView) -> [String: Any] {
        var colors: [String] = [], backgrounds: [String] = []
        if let layout = editor.textLayoutManager, let content = layout.textContentManager {
            let ns = editor.string as NSString
            layout.enumerateRenderingAttributes(from: layout.documentRange.location, reverse: false) { _, attributes, range in
                let from = content.offset(from: layout.documentRange.location, to: range.location)
                let length = content.offset(from: range.location, to: range.endLocation)
                let text = ns.substring(with: NSRange(location: from, length: length))
                if let color = attributes[.foregroundColor] as? NSColor {
                    colors.append("\(text)=\(name(color))")
                }
                if let color = attributes[.backgroundColor] as? NSColor {
                    backgrounds.append("\(from):\(text)=\(name(color))")
                }
                return true
            }
        }
        let selection = editor.selectedRange()
        return ["colors": colors, "backgrounds": backgrounds, "selection": [selection.location, selection.length],
                "font": editor.font.map { "\($0.familyName ?? $0.fontName) \(Int($0.pointSize))" } ?? ""]
    }

    private static func name(_ color: NSColor) -> String {
        color.type == .catalog ? color.colorNameComponent : (color.type == .componentBased ? "\(color)" : "dynamic")
    }

    /// A short description of an output for dumps: kind, then the gist.
    private static func describe(_ output: Output) -> String {
        switch output {
        case .math(let xml):
            let out = TranslationCache.shared.translate(xml)
            return "math \(out.label ?? "-") \(out.plainText)"
        case .text(let t): return "text \(t)"
        case .error(let kind, let message): return "error \(kind ?? "-") \(message)"
        case .image(let data, let format, let label, _): return "image \(label ?? "-") \(format) \(data.count) bytes"
        case .animation(let frames, let format, let label, let attributes):
            return "animation \(label ?? "-") \(format) \(frames.count) frames fr=\(attributes["fr"] ?? "-")"
        case .question(let prompt, let answer):
            return "question \(TranslationCache.shared.translate(prompt).plainText) answer=\(answer ?? "nil")"
        }
    }

    private static func split(_ line: String) -> (String, String) {
        guard let space = line.firstIndex(of: " ") else { return (line, "") }
        return (String(line[..<space]), String(line[line.index(after: space)...]))
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("KeyScriptDriver: \(message)\n".utf8))
    }
}
#endif
