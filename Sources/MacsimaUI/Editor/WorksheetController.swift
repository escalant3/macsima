// SPDX-License-Identifier: GPL-2.0-or-later

import AppKit
import UniformTypeIdentifiers
import MaximaKit
import SwiftUI
import WorksheetKit
import WXMLKit

/// Per-window state and actions: which cell has focus, and the Maxima
/// session that evaluates the worksheet. One session per window, started
/// when the window opens and shut down when it closes.
@MainActor
@Observable
public final class WorksheetController {
    public let document: WorksheetDocument
    /// The cell with the keyboard focus. Setting it to another cell moves
    /// the focus there (see `focusRequest`).
    public var focusedCell: UUID? {
        didSet {
            if focusedCell != oldValue, !notingFocus { focusRequest &+= 1 }
            if focusedCell != oldValue { stopFollowing() }
            followsFocus = true
            document.cursorCell = focusedCell
        }
    }
    @ObservationIgnored private var notingFocus = false
    /// Keep the focused cell in view while outputs above it grow; off once
    /// the user scrolls (WorksheetWindow watches live scrolling).
    @ObservationIgnored var followsFocus = true

    // Following the evaluation (EvaluationFollowing.swift).
    /// The user has not gone elsewhere since the evaluation started.
    var followsEvaluation = false
    /// The run scrolls along with its cells (Evaluate All); otherwise only
    /// its questions come into view.
    @ObservationIgnored var followsRunningCells = false
    /// The cell that ran last.
    var evaluatingCell: UUID?
    /// The window acts on it.
    var evaluationScroll: EvaluationScroll?
    /// Bumped to give the answer field the keyboard.
    var answerFocusRequest = 0
    @ObservationIgnored var settleTask: Task<Void, Never>?

    // News for a user in another app (EvaluationFollowing.swift).
    @ObservationIgnored let notificationID = UUID().uuidString
    @ObservationIgnored var notify: (EvaluationNotice, WorksheetController) -> Void = { EvaluationNotifier.shared.post($0, for: $1) }
    @ObservationIgnored var isInBackground: () -> Bool = { NSApp.map { !$0.isActive } ?? false }
    /// How the cells of this run ended: one failed; one was stopped (an
    /// interrupt, a restart), which the user knows about.
    @ObservationIgnored var runFailed = false
    @ObservationIgnored var runStopped = false

    /// Whole cells selected (CellSelection.swift), in document order; empty
    /// while editing.
    public internal(set) var selectedCells: [UUID] = [] {
        didSet { if !selectedCells.isEmpty { stopFollowing() } }
    }
    /// A selected part of one math output (MathOutputSelection.swift); nil
    /// when none. Never at the same time as `selectedCells`.
    public internal(set) var mathSelection: MathOutputSelection? {
        didSet { if mathSelection != nil { stopFollowing() } }
    }
    /// Where Shift+arrows started growing the output selection.
    @ObservationIgnored var outputAnchor: OutputAnchor?
    /// Bumped when the keyboard selects an output, so the worksheet
    /// scrolls it into view.
    var outputScrollRequest = 0
    @ObservationIgnored var selectionAnchor: UUID?
    @ObservationIgnored var selectionHead: UUID?
    /// First responder while cells are selected; the window installs it.
    @ObservationIgnored var selectionResponder: CellSelectionResponder?
    /// Bumped by every request to move the focus; an editor takes the focus
    /// when it sees a new value and its cell is `focusedCell`.
    public private(set) var focusRequest = 0
    public var undoManager: UndoManager?
    /// Marks the document edited. Evaluation output changes the document
    /// without the undo manager, which is all SwiftUI watches; the window
    /// sets this to reach its NSDocument.
    var markEdited: () -> Void = {}

    /// The session's state, for the toolbar.
    public private(set) var sessionState: SessionState = .dead
    /// Why Maxima is not running, or other news for the status line.
    public internal(set) var statusMessage: String?
    /// When Maxima left idle for the evaluation now running (the status bar's clock).
    public private(set) var busySince: Date?
    /// How long the last evaluation took, from leaving idle to idle again.
    public private(set) var lastDuration: Duration?
    /// Maxima's CPU use over the last second while busy, in percent of one core.
    public private(set) var cpuPercent: Double?
    @ObservationIgnored private var cpuSampler: Task<Void, Never>?

    /// The debugger's level while Maxima is at a `(dbm:N)` prompt.
    public private(set) var debugLevel: Int?
    /// Where the debugger stopped, when Maxima said (functions from a file).
    public private(set) var debugLocation: DebugLocation?
    /// Maxima › Debug on Error: `debugmode`, for this window's Maxima.
    public private(set) var debugOnError = false
    /// After `to_lisp()`, until `(to-maxima)`: cells are read as Lisp.
    public private(set) var inLispMode = false
    /// The status message came from Maxima's `statusbar` tag.
    @ObservationIgnored private var statusFromMaxima = false
    /// Cells sent to Maxima and not finished yet.
    public private(set) var running: Set<UUID> = []
    /// The cell whose question is waiting for an answer.
    public private(set) var asking: UUID?
    /// Cells whose outputs came from a Maxima that was restarted since;
    /// drawn dimmed until they run again. Not saved.
    public private(set) var staleCells: Set<UUID> = []

    /// Where the last evaluation of a cell failed, for its editor.
    public private(set) var errorMarks: [UUID: ErrorMarks] = [:]
    /// The text each running cell was sent with, and its statements' ranges.
    @ObservationIgnored private var sentStatements: [UUID: (text: String, ranges: [Range<Int>])] = [:]
    /// The statement each running cell is at.
    @ObservationIgnored private var currentStatement: [UUID: Int] = [:]

    /// Where the worksheet is saved (WorksheetFolder.swift). Saving it
    /// somewhere else moves Maxima's working directory along.
    @ObservationIgnored var fileURL: URL? {
        didSet { if fileURL != oldValue { sendFolder() } }
    }
    /// The file Maxima was told about; `nil` before it started.
    @ObservationIgnored private var sentFileURL: URL??

    private func sendFolder() {
        guard let session, let sent = sentFileURL, sent != fileURL, let fileURL else { return }
        sentFileURL = .some(fileURL)
        Task { await session.setWorksheet(path: fileURL.path) }
    }

    private var session: MaximaSession?
    private var sessionWatcher: Task<Void, Never>?
    /// The input label the next statement gets.
    private var nextLabel = 1
    /// Output waiting for the next 100 ms flush, per cell.
    private var pending: [UUID: [Change]] = [:]
    private var flushTask: Task<Void, Never>?
    /// Cell streams waiting to be read, in the order the cells were sent.
    private var streams: [(id: UUID, stream: AsyncStream<CellEvent>)] = []
    private var reader: Task<Void, Never>?
    /// Session factory, replaceable in tests.
    var makeSession: (MaximaConfiguration) -> MaximaSession = { MaximaSession(configuration: $0) }

    /// Find and Replace for this window.
    public let find = FindController()
    /// The sidebar and its panels.
    public var showsSidebar = false
    public var sidebarTab: SidebarTab = .contents
    public let help = HelpModel()
    public let variables = VariablesModel()

    /// Shows the sidebar on `tab`, or hides it when it already shows that tab.
    public func toggleSidebar(_ tab: SidebarTab) {
        if showsSidebar && sidebarTab == tab { showsSidebar = false } else { showSidebar(tab) }
    }

    public func showSidebar(_ tab: SidebarTab) {
        sidebarTab = tab
        showsSidebar = true
    }

    /// The names of ezunits' units, for completion; empty until it is loaded.
    @ObservationIgnored private(set) var units: [String] = []
    @ObservationIgnored private var unitsAreStale = false

    public init(document: WorksheetDocument) {
        self.document = document
        find.controller = self
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                  object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        help.ask = { [weak self] topic in
            guard let session = self?.session else { return false }
            Task { await session.help(topic) }
            return true
        }
        help.onShow = { [weak self] in self?.showSidebar(.manual) }
        help.find.onClose = { [weak self] in self?.requestFocus() }
        variables.load(document.worksheet.watchedVariables)
        variables.onChange = { [weak self] names in
            guard let self, self.document.worksheet.watchedVariables != names else { return }
            self.document.worksheet.watchedVariables = names
            self.markEdited()
        }
        variables.askValues = { [weak self] names in
            guard let session = self?.session else { return false }
            Task { await session.values(of: names) }
            return true
        }
        variables.askNames = { [weak self] in
            guard let session = self?.session else { return false }
            Task { await session.variableNames() }
            return true
        }
    }

    // MARK: - Window registry

    /// Controllers of open windows, most recently focused last.
    private static var live: [WeakController] = []
    private struct WeakController { weak var controller: WorksheetController? }

    /// Records this controller as the one of the key window.
    func becameKey() {
        Self.live.removeAll { $0.controller == nil || $0.controller === self }
        Self.live.append(WeakController(controller: self))
    }

    /// The window showing this worksheet, once it is on screen.
    @ObservationIgnored weak var window: NSWindow?

    /// The controller of the key window, else of the window used last.
    static var keyController: WorksheetController? {
        let controllers = all
        return controllers.first { $0.window != nil && $0.window === NSApp.keyWindow } ?? controllers.last
    }

    /// Every open window's controller.
    static var all: [WorksheetController] { live.compactMap(\.controller) }

    // MARK: - Cells

    /// Where the caret goes in the cell that gets the focus next.
    public private(set) var caretRequest: CaretRequest?

    /// Moves the focus to `id` with the caret at `place`. An editor already
    /// in the window takes it at once, so the next keystroke lands there; a
    /// lazy cell not created yet takes it when it arrives.
    public func focus(_ id: UUID, caret place: CaretPlace) {
        stopFollowing()
        reveal(id)
        caretRequest = CaretRequest(cell: id, place: place, serial: (caretRequest?.serial ?? 0) + 1)
        if let editor = editors[id], let window = editor.window {
            editor.pendingCaret = place
            window.makeFirstResponder(editor)   // records the focus through noteFocus
            editor.applyPendingCaret()
        }
        if focusedCell == id { requestFocus() } else { focusedCell = id }
    }

    /// Each cell's editor, kept for the document's lifetime. The lazy stack
    /// drops views that scroll away; a text view made anew would lose its
    /// undo actions, and undoing them would edit an orphaned text storage
    /// (Phase 3: undo after scrolling did nothing). Callbacks hold the
    /// controller weakly; the controller owns the views.
    @ObservationIgnored private var editors: [UUID: CellTextView] = [:]

    func forEachEditor(_ body: (UUID, CellTextView) -> Void) {
        for (id, editor) in editors { body(id, editor) }
    }

    /// A request to scroll a cell into view, then run `then` (the window acts on it).
    public private(set) var scrollRequest: (cell: UUID, serial: Int)?
    @ObservationIgnored var afterScroll: (() -> Void)?

    func scroll(to id: UUID, then: @escaping () -> Void) {
        afterScroll = then
        scrollRequest = (id, (scrollRequest?.serial ?? 0) + 1)
    }

    /// The cell the next focus scroll puts at the top of the worksheet,
    /// instead of just bringing it into view.
    @ObservationIgnored private var scrollsToTop: UUID?

    /// The Contents panel: focuses a heading and shows it at the top of the
    /// worksheet, with its section below it.
    func goToHeading(_ id: UUID) {
        scrollsToTop = id
        focus(id, caret: .end)
    }

    /// Whether the focus scroll for `id` puts it at the top (once).
    func takeScrollToTop(_ id: UUID) -> Bool {
        defer { scrollsToTop = nil }
        return scrollsToTop == id
    }

    /// The Symbols panel: types `glyph` at the focused cell's caret, as typing
    /// does (one undo step with the typing around it). Beeps without a cell.
    func insertSymbol(_ glyph: String) {
        guard let id = focusedCell, let editor = editors[id], let window = editor.window else { return NSSound.beep() }
        if window.firstResponder !== editor { window.makeFirstResponder(editor) }
        editor.insertText(glyph, replacementRange: editor.selectedRange())
    }

    /// The cell's editor if one was made (for the key-script dumps).
    func existingEditor(for id: UUID) -> CellTextView? { editors[id] }

    /// The cell's editor, made on first use.
    func editor(for id: UUID) -> CellTextView {
        if let editor = editors[id] { return editor }
        let editor = CellTextView()
        editor.string = document.worksheet[id]?.input ?? ""
        editor.onTextChange = { [weak self] text in
            self?.stopFollowing()
            self?.document.setInput(id, text)
            self?.find.documentChanged()
        }
        editor.findMarks = find.marks(for: id)
        editor.errorMarks = errorMarks[id]
        editor.runningStatement = runningStatement(of: id)
        editor.undoSource = { [weak self] in self?.undoManager }
        editor.onFocus = { [weak self] in self?.editorTookFocus(id) }
        editor.onEvaluate = { [weak self] in self?.evaluateAndAdvance(id) }
        editor.onEvaluateAndStay = { [weak self] in self?.evaluateAndStay(id) }
        editor.onLeave = { [weak self] up, x in self?.leave(id, up: up, x: x) ?? false }
        editor.onSelectCells = { [weak self] up in self?.startCellSelection(from: id, up: up) }
        editor.onPasteCells = { [weak self] in self?.pasteCells(after: id) ?? false }
        editor.onLookUp = { [weak self] topic in self?.help.lookUp(topic) }
        editor.completionSymbols = { [weak self] word in self?.completionSymbols(skipping: word, in: id) ?? CompletionIndex() }
        editor.completionUnits = { [weak self] in self?.units ?? [] }
        editor.completionFiles = { [weak self] in self?.fileCompletions($0) ?? [] }
        editor.onFormatsChange = { [weak self] formats in
            guard let self, self.document.worksheet[id]?.textFormats != formats else { return }
            self.document.worksheet.update(id) { $0.textFormats = formats }
        }
        editor.isFocusedCell = { [weak self] in self?.focusedCell == id && self?.selectedCells.isEmpty == true
            && self?.mathSelection == nil }
        editor.onRemovedWhileFocused = { [weak self] in
            // Output above pushed the cell out of view: follow it, as
            // wxMaxima does, unless the user scrolled away.
            guard let self, self.followsFocus, self.focusedCell == id, !self.scrollsWithEvaluation else { return }
            DispatchQueue.main.async { self.requestFocus() }
        }
        editors[id] = editor
        return editor
    }

    /// Up from a cell's first line, or Down from its last: the previous or
    /// next cell with an editor, at the same x. False when there is none.
    @discardableResult
    public func leave(_ id: UUID, up: Bool, x: CGFloat) -> Bool {
        let cells = document.worksheet.cells
        guard let index = cells.firstIndex(where: { $0.id == id }) else { return false }
        // The arrow keys stop on outputs on the way (MathOutputSelection.swift).
        if enterOutputs(from: id, up: up) { return true }
        let range = up ? Array(cells[..<index].reversed()) : Array(cells[(index + 1)...])
        guard let target = range.first(where: { $0.hasEditor && isVisible($0.id) }) else { return false }
        focus(target.id, caret: up ? .lastLine(x: x) : .firstLine(x: x))
        return true
    }

    /// Gives the focus back to `focusedCell` (after the answer field had it).
    public func requestFocus() { focusRequest &+= 1 }

    /// The user scrolled the worksheet: stop following the focused cell
    /// until it gets the focus again, and the evaluation.
    func userScrolled() {
        followsFocus = false
        stopFollowing()
    }

    /// An editor took the focus by itself (a click, Tab): record it without
    /// a focus request, so the worksheet doesn't scroll.
    func noteFocus(_ id: UUID) {
        clearCellSelection()
        clearMathSelection()
        notingFocus = true
        focusedCell = id
        notingFocus = false
        becameKey()
    }

    public func insertCell(_ kind: CellKind) {
        let id = document.insertCell(kind, after: focusedCell ?? document.worksheet.cells.last?.id,
                                     undo: undoManager)
        focusedCell = id
    }

    /// Cell › Insert Page Break: after the focused cell. A page break has
    /// nothing to edit, so the cursor goes to the cell after it (wxMaxima's
    /// goes below the break too); at the end, to a new code cell.
    public func insertPageBreak() {
        let cells = document.worksheet.cells
        let at = focusedCell.flatMap { document.worksheet.index(of: $0) }.map { $0 + 1 } ?? cells.count
        var new = [Cell(kind: .pageBreak)]
        let next = cells[at...].first(where: \.hasEditor)?.id
        if next == nil { new.append(Cell(kind: .code)) }
        document.insertCells(new, at: at, undo: undoManager, name: String(localized: "Insert Page Break", comment: "Undo action name"))
        focusedCell = next ?? new.last?.id
    }

    /// Cell › Insert Image…: an image cell after the focused cell, its
    /// caption the file's name (as wxMaxima's).
    public func insertImage(from url: URL) {
        guard let data = try? Data(contentsOf: url), ImageDecoding.image(data, format: url.pathExtension) != nil else {
            statusMessage = String(localized: "\(url.lastPathComponent) is not an image Macsima can show.")
            return
        }
        let format = url.pathExtension.lowercased()
        let cell = Cell(kind: .image, input: url.lastPathComponent,
                        outputs: [.image(data: data, format: format.isEmpty ? "png" : format, label: nil)])
        let after = focusedCell.flatMap { document.worksheet.index(of: $0) }.map { $0 + 1 } ?? document.worksheet.cells.count
        document.insertCells([cell], at: after, undo: undoManager, name: String(localized: "Insert Image", comment: "Undo action name"))
        focusedCell = cell.id
    }

    public func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .svg, .tiff]
        panel.allowsMultipleSelection = false
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.insertImage(from: url) }
        }
    }

    public func deleteFocusedCell() {
        guard let id = focusedCell, let index = document.worksheet.index(of: id) else { return }
        document.deleteCell(id, undo: undoManager)
        let cells = document.worksheet.cells
        focusedCell = cells.isEmpty ? nil : cells[min(index, cells.count - 1)].id
    }

    // MARK: - Folding and hiding

    /// Folds or unfolds the heading `id`'s section (wxMaxima's triangle on
    /// a heading's bracket). Not undoable, as in wxMaxima; marks the document edited.
    public func toggleFold(_ id: UUID) {
        guard let i = document.worksheet.index(of: id), document.worksheet.cells[i].kind.isHeading,
              !document.worksheet.foldRange(of: i).isEmpty else { return }
        document.worksheet.cells[i].isFolded.toggle()
        markEdited()
    }

    /// Folds every heading with something under it, or unfolds all.
    public func setAllFolded(_ folded: Bool) {
        var changed = false
        for i in document.worksheet.cells.indices where document.worksheet.cells[i].kind.isHeading
            && document.worksheet.cells[i].isFolded != folded && (!folded || !document.worksheet.foldRange(of: i).isEmpty) {
            document.worksheet.cells[i].isFolded = folded
            changed = true
        }
        if changed {
            if folded, let focused = focusedCell, let i = document.worksheet.index(of: focused),
               !document.worksheet.visibleIndices.contains(i) {
                // The focused cell went out of sight: focus its outermost heading.
                focusedCell = document.worksheet.foldedAncestors(of: i).first.map { document.worksheet.cells[$0].id }
            }
            markEdited()
        }
    }

    /// Shows a code or text cell as its first line only, outputs hidden (wxMaxima's hide).
    public func toggleHidden(_ id: UUID) {
        guard let i = document.worksheet.index(of: id), [.code, .text].contains(document.worksheet.cells[i].kind) else { return }
        document.worksheet.cells[i].isHidden.toggle()
        markEdited()
    }

    /// Unfolds the headings that hide `id`, and shows the cell whole if it
    /// was hidden, so it can be seen and edited.
    func reveal(_ id: UUID) {
        guard let i = document.worksheet.index(of: id) else { return }
        let ancestors = document.worksheet.foldedAncestors(of: i)
        guard !ancestors.isEmpty || document.worksheet.cells[i].isHidden else { return }
        for a in ancestors { document.worksheet.cells[a].isFolded = false }
        document.worksheet.cells[i].isHidden = false
        markEdited()
    }

    var focusedCellIsHeading: Bool {
        focusedCell.flatMap { document.worksheet[$0] }?.kind.isHeading ?? false
    }

    func isVisible(_ id: UUID) -> Bool {
        guard let i = document.worksheet.index(of: id) else { return false }
        return document.worksheet.foldedAncestors(of: i).isEmpty
    }

    // MARK: - Text formats

    /// Format › Bold and the like, in the focused text cell.
    public func toggleFormat(_ flag: TextFormat) {
        guard let id = focusedCell, document.worksheet[id]?.kind == .text, let editor = editors[id],
              let base = editor.baseFont else { return }
        editor.toggleFormat(flag, base: base)
    }

    var focusedCellIsCode: Bool { focusedCell.flatMap { document.worksheet[$0] }?.kind == .code }
    var focusedCellIsText: Bool { focusedCell.flatMap { document.worksheet[$0] }?.kind == .text }

    // MARK: - Zoom

    /// wxMaxima's limits and step (Configuration.h, MaximaCommandMenus.cpp):
    /// 10% to 3200%, 10 points at a time. Saved in the file as `zoom`.
    static let zoomRange = 10...3200
    static let zoomStep = 10

    /// The zoom as a factor (1 = 100%).
    public var scale: CGFloat { CGFloat(document.worksheet.zoom) / 100 }

    public func zoomIn() { setZoom(document.worksheet.zoom + Self.zoomStep) }
    public func zoomOut() { setZoom(document.worksheet.zoom - Self.zoomStep) }
    public func actualSize() { setZoom(100) }

    /// Sets the zoom in percent, clamped; it goes into the file, so it marks
    /// the worksheet edited (without an undo step).
    public func setZoom(_ percent: Int) {
        let zoom = min(max(percent, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        guard zoom != document.worksheet.zoom else { return }
        document.worksheet.zoom = zoom
        markEdited()
    }

    /// Cmd+F: the manual's page while the focus is in its panel, else the worksheet.
    func showFind() {
        if help.find.hasFocus, help.find.focus() { return }
        find.show(replace: false)
    }

    /// Cmd+G and Shift+Cmd+G, where the focus is.
    func findStep(forward: Bool) {
        if help.find.hasFocus { forward ? help.find.next() : help.find.previous() }
        else { forward ? find.next() : find.previous() }
    }

    /// Edit › Find in Manual Page (Shift+Cmd+F): shows the panel, with the
    /// focus in its find field when there is a page to search.
    func findInManual() {
        showSidebar(.manual)
        // As FindController.show: the field has to exist before the next key.
        window?.contentView?.layoutSubtreeIfNeeded()
        if !help.find.focus() { DispatchQueue.main.async { [weak self] in self?.help.find.focus() } }
    }

    /// Help › Look Up in Maxima Manual (F1): the name at the caret of the
    /// focused code cell, or the selection; with neither, just the panel.
    public func lookUpHelp() {
        guard let id = focusedCell, document.worksheet[id]?.kind == .code else { return showSidebar(.manual) }
        help.lookUp(editor(for: id).helpTopic ?? "")
    }

    // MARK: - Settings

    @ObservationIgnored private var settingsObserver: NSObjectProtocol?
    /// What this window's Maxima was last told, so only changes are sent.
    @ObservationIgnored private var appliedAbort: Bool?
    @ObservationIgnored private var appliedSVG: Bool?

    @ObservationIgnored private var shownCodeColors = CodePalette.choices(in: AppSettings.store)

    /// Code colours show at once; abort on error and the plot format reach
    /// the running Maxima at once.
    func applySettings() {
        let colors = CodePalette.choices(in: AppSettings.store)
        if colors != shownCodeColors {
            shownCodeColors = colors
            forEachEditor { _, editor in editor.rehighlight() }
        }
        guard let session else { return }
        let abort = AppSettings.abortOnError, svg = AppSettings.plotsAsSVG
        if appliedAbort != nil, appliedAbort != abort { Task { await session.setAbortOnError(abort) } }
        if appliedSVG != nil, appliedSVG != svg { Task { await session.setOption("wxplot_usesvg", svg) } }
        appliedAbort = abort
        appliedSVG = svg
    }

    // MARK: - Debugger and Lisp mode

    /// A debugger command (`:next`, `:bt`) or an expression, as typed into
    /// the prompt's field.
    public func debugCommand(_ command: String) {
        guard sessionState == .debugger, let id = asking else { return }
        answer(command, for: id)
    }

    public func setDebugOnError(_ on: Bool) {
        debugOnError = on
        Task { await session?.setOption("debugmode", on) }
    }

    /// Leaves Lisp mode: `(to-maxima)`, run apart from the cells. Its
    /// output ("Returning to Maxima", to_lisp's value) is dropped.
    public func returnToMaxima() {
        guard inLispMode, let session else { return }
        Task {
            guard let stream = try? await session.evaluate(cellID: "macsima-to-maxima", text: "(to-maxima)") else { return }
            for await event in stream { if case .prompt(let label) = event { nextLabel = label } }
        }
    }

    /// `^Z^Z/path/f.mac:3::`, which Maxima prints where the debugger stops.
    static func debugMarker(_ line: String) -> (path: String, line: Int)? {
        guard line.hasPrefix("\u{1A}\u{1A}"), let m = line.dropFirst(2).wholeMatch(of: /(.+):(\d+)::/),
              let number = Int(m.2) else { return nil }
        return (String(m.1), number)
    }

    /// The status bar's clock and CPU figure: from leaving idle (or Lisp
    /// mode) to coming back, questions included.
    private func trackBusyTime(from old: SessionState, to new: SessionState) {
        let resting: Set<SessionState> = [.idle, .lisp, .dead]
        if resting.contains(old), !resting.contains(new), [.busy, .question, .debugger].contains(new) {
            busySince = Date()
            cpuPercent = nil
            startCPUSampler()
        } else if !resting.contains(old), resting.contains(new), let since = busySince {
            lastDuration = .seconds(Date().timeIntervalSince(since))
            busySince = nil
            cpuSampler?.cancel()
            cpuSampler = nil
            cpuPercent = nil
        }
    }

    private func startCPUSampler() {
        cpuSampler?.cancel()
        cpuSampler = Task { [weak self] in
            guard let group = await self?.session?.processGroup else { return }
            let clock = ContinuousClock()
            var last = (clock.now, ProcessCPU.time(ofGroup: group))
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let now = (clock.now, ProcessCPU.time(ofGroup: group))
                if let a = last.1, let b = now.1 {
                    self.cpuPercent = ProcessCPU.percent(from: a, to: b, over: now.0 - last.0)
                }
                last = now
            }
        }
    }

    /// Cell › Go to Next Error (⌘') and Previous Error (⌘"): the next code
    /// cell after the focused one, round the worksheet, whose outputs hold an
    /// error (an interrupt is none), with the failing statement selected.
    /// False when there is none.
    @discardableResult
    public func goToError(forward: Bool = true) -> Bool {
        let cells = document.worksheet.cells
        let failed = cells.indices.filter { i in
            cells[i].outputs.contains { if case .error(let kind, _) = $0 { kind != "interrupted" } else { false } }
        }
        guard !failed.isEmpty else { NSSound.beep(); return false }
        let here = focusedCell.flatMap { document.worksheet.index(of: $0) } ?? (forward ? -1 : cells.count)
        let next = forward ? failed.first { $0 > here } ?? failed[0] : failed.last { $0 < here } ?? failed[failed.count - 1]
        let cell = cells[next]
        if let marks = errorMarks[cell.id], marks.text == cell.input, let statement = marks.statements.first {
            focus(cell.id, caret: .range(statement))
        } else {
            focus(cell.id, caret: .start)
        }
        return true
    }

    /// Where the focus goes when the window opens: the file's `activecell`,
    /// or the next cell with an editor after it, else the first cell.
    func initialFocus() -> UUID? {
        let cells = document.worksheet.cells
        guard let id = document.worksheet.activeCell, let i = document.worksheet.index(of: id) else { return cells.first?.id }
        return cells[i...].first(where: \.hasEditor)?.id ?? cells.first?.id
    }

    /// Cell › Complete Word and Show Template, in the focused code cell.
    public func complete(templatesOnly: Bool) {
        guard let id = focusedCell, document.worksheet[id]?.kind == .code else { return }
        editor(for: id).showCompletions(templatesOnly: templatesOnly)
    }

    /// The names every code cell uses and the functions it defines, for
    /// completion; in the cell `id`, without the word being completed.
    func completionSymbols(skipping word: NSRange, in id: UUID) -> CompletionIndex {
        var index = CompletionIndex()
        for cell in document.worksheet.cells where cell.kind == .code {
            index.merge(MaximaCompletion.symbols(in: cell.input, skipping: cell.id == id ? word : nil))
        }
        return index
    }

    /// Asks for ezunits' units after the package was loaded, and after every
    /// evaluation in a worksheet that declares its own.
    private func refreshUnits() {
        guard let session, unitsAreStale || !units.isEmpty && document.worksheet.cells.contains(where: {
            $0.kind == .code && $0.input.contains("declare_unit_conversion")
        }) else { return }
        unitsAreStale = false
        Task { await session.units() }
    }

    /// Cmd+/ in the focused code cell.
    public func toggleComment() {
        guard let id = focusedCell, document.worksheet[id]?.kind == .code else { return }
        editor(for: id).toggleComment()
    }

    public func setFocusedKind(_ kind: CellKind) {
        guard let id = focusedCell else { return }
        document.setKind(id, kind, undo: undoManager)
    }

    // MARK: - Session lifecycle

    /// Starts Maxima for this window.
    public func start() async {
        guard session == nil else { return }
        let configuration = inFolder(await AppSettings.configuration())
        let startedWith = fileURL
        let session = makeSession(configuration)
        self.session = session
        nextLabel = 1
        sessionWatcher = Task { [weak self] in
            for await event in session.events { self?.handle(event) }
        }
        do {
            statusMessage = nil
            try await session.start()
            sentFileURL = .some(startedWith)
            sendFolder()
            if debugOnError { await session.setOption("debugmode", true) }
            await settingsStarted(with: configuration, in: session)
        } catch {
            statusMessage = String(localized: "Maxima did not start: \(String(describing: error))")
        }
    }

    /// After a start or restart with `configuration`: sends what Settings
    /// changed while Maxima was starting (`applySettings` skips changes
    /// until then); changes are sent from here on.
    private func settingsStarted(with configuration: MaximaConfiguration, in session: MaximaSession) async {
        let abort = AppSettings.abortOnError, svg = AppSettings.plotsAsSVG
        if abort != configuration.abortCellOnError { await session.setAbortOnError(abort) }
        if svg != configuration.additionalSetupLines.contains(AppSettings.svgSetupLine) { await session.setOption("wxplot_usesvg", svg) }
        appliedAbort = abort
        appliedSVG = svg
    }

    @ObservationIgnored private var closeObserver: NSObjectProtocol?

    /// Shuts Maxima down when `window` closes. A window closes after its
    /// document agreed (the save sheet); SwiftUI's onDisappear also fires for
    /// windows that only hide, a background tab for one.
    @ObservationIgnored private var scrollObserver: NSObjectProtocol?

    func watchClose(of window: NSWindow) {
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.shutdown() }
            }
        }
    }

    /// A user scroll (trackpad, wheel, scroller) in this window's worksheet
    /// stops the following of the focused cell. Programmatic scrolls don't
    /// send this notification.
    func watchScrolling(in window: NSWindow) {
        guard scrollObserver == nil else { return }
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main) { [weak self, weak window] note in
            let scrollView = note.object as? NSScrollView
            MainActor.assumeIsolated {
                guard let window, scrollView?.window === window else { return }
                self?.userScrolled()
            }
        }
    }

    /// Shuts Maxima down (window closing or app quitting).
    public func shutdown() async {
        guard let session else { return }
        self.session = nil
        await session.shutdown()
        sessionWatcher?.cancel()
        sessionState = .dead
    }

    private func handle(_ event: SessionEvent) {
        switch event {
        case .state(let state):
            // Back to idle after an evaluation, or started: the watched values may have changed.
            if state == .idle, sessionState != .idle {
                variables.refresh()
                refreshUnits()
            }
            trackBusyTime(from: sessionState, to: state)
            sessionState = state
            if state == .lisp { inLispMode = true }
            if state == .idle || state == .dead {
                inLispMode = false
                debugLevel = nil
                debugLocation = nil
            }
        case .died(let reason):
            // A restart the user asked for is not news.
            if reason != MaximaSession.restartReason { statusMessage = String(localized: "Maxima stopped: \(reason)") }
        case .slowStart:
            statusMessage = String(localized: "Maxima is slow to start…")
        case .async(let cellID, let content):
            if let id = UUID(uuidString: cellID) { enqueue(id, .append(.math(xml: Self.storedMath(content)))) }
        case .tag("statusbar", let content):
            statusMessage = content
            statusFromMaxima = true
        case .tag("worksheetexport", let content):
            handleExportRequest(content)
        case .tag("macsima-help", let content):
            help.received(MaximaHelp.parse(content))
        case .tag("macsima-values", let content):
            variables.received(MaximaVariables.parse(content))
        case .tag("macsima-variable-names", let content):
            variables.receivedNames(MaximaVariables.parseNames(content))
        case .tag("variables", let content):
            MaximaFiles.shared.ingest(variables: content)
        case .tag("wxxml-symbols", let content):
            MaximaSymbols.shared.ingestInBackground(content)
            // The list holds every name there is: this one comes with ezunits.
            if content.contains("<value>known_units</value>") { unitsAreStale = true }
        case .tag("macsima-units", let content):
            units = MaximaVariables.parseNames(content)
        case .interruptChannelReady, .tag, .output:
            break
        }
    }

    // MARK: - Evaluation

    /// Shift+Return: evaluates the cell, then moves on as wxMaxima does: to
    /// the next cell that has an editor, or to a new code cell at the end.
    public func evaluateAndAdvance(_ id: UUID) {
        beginFollowing(runningCells: false)
        evaluate(id)
        let cells = document.worksheet.cells
        guard let index = cells.firstIndex(where: { $0.id == id }) else { return }
        keepingFollowing {
            if let next = cells[(index + 1)...].first(where: { $0.hasEditor && isVisible($0.id) }) {
                focusedCell = next.id
            } else {
                focusedCell = document.insertCell(.code, after: cells.last?.id, undo: undoManager)
            }
        }
    }

    /// Cmd+Return: evaluates the cell and keeps the cursor where it is, to
    /// edit and run the same cell again (not in wxMaxima).
    public func evaluateAndStay(_ id: UUID) {
        beginFollowing(runningCells: false)
        evaluate(id)
    }

    public func evaluate(_ id: UUID) {
        guard let cell = document.worksheet[id], cell.kind == .code, let session else { return }
        let text = cell.input
        // The old outputs stay until the cell runs, as in wxMaxima: a cell
        // that waits, or is not run after an error (abort on error), keeps them.
        pending[id] = nil
        running.insert(id)
        setErrorMarks(nil, for: id)
        sentStatements[id] = (text, (try? StatementSplitter.ranges(text)) ?? [])
        currentStatement[id] = nil
        Task {
            do {
                let stream = try await session.evaluate(cellID: id.uuidString, text: text)
                streams.append((id, stream))
                startReader()
            } catch {
                staleCells.remove(id)
                enqueue(id, .clearOutputs)
                enqueue(id, .append(.error(kind: nil, message: "\(error)")))
                // Unbalanced brackets: nothing was sent; mark the bracket.
                if case .split(let split)? = error as? MaximaError, let at = split.position.utf16Offset(in: text) {
                    let length = at < (text as NSString).length ? 1 : 0
                    setErrorMarks(ErrorMarks(text: text, statements: [], spots: [NSRange(location: at, length: length)]), for: id)
                }
                running.remove(id)
                runFailed = true
                if running.isEmpty { evaluationEnded() }
            }
        }
    }

    /// Reads the cell streams one after the other. Maxima runs cells in
    /// order, so this keeps every event (and so every input label) in the
    /// order Maxima produced it; one task per stream would interleave them.
    private func startReader() {
        guard reader == nil else { return }
        reader = Task { [weak self] in
            while let self, !self.streams.isEmpty {
                let (id, stream) = self.streams.removeFirst()
                for await event in stream { self.receive(event, for: id) }
            }
            self?.reader = nil
        }
    }

    public func evaluateAll() {
        beginFollowing(runningCells: true)
        for cell in document.worksheet.codeCells { evaluate(cell.id) }
    }

    public func interrupt() {
        guard let session else { return }
        Task { await session.interrupt() }
    }

    public func restart() {
        resetInputLabels()
        units = []
        unitsAreStale = false
        Task {
            guard let session else { await start(); return }
            statusMessage = nil
            nextLabel = 1
            do {
                // Today's settings: the paths, abort on error, the plot format.
                let configuration = inFolder(await AppSettings.configuration())
                let startedWith = fileURL
                sentFileURL = nil
                try await session.restart(configuration: configuration)
                sentFileURL = .some(startedWith)
                sendFolder()
                if debugOnError { await session.setOption("debugmode", true) }
                await settingsStarted(with: configuration, in: session)
            } catch {
                statusMessage = String(localized: "Maxima did not restart: \(String(describing: error))")
            }
        }
    }

    /// What wxMaxima's ResetInputPrompts does on restart: every input label
    /// back to `-->`. The outputs stay, dimmed, until their cell runs again.
    /// Input labels are not saved, so the document is not edited.
    private func resetInputLabels() {
        flush()
        for cell in document.worksheet.cells where cell.kind == .code {
            if cell.inputLabel != nil { document.worksheet.update(cell.id) { $0.inputLabel = nil } }
            if !cell.outputs.isEmpty { staleCells.insert(cell.id) }
        }
    }

    /// Answers the question the cell `id` is showing.
    public func answer(_ text: String, for id: UUID) {
        guard asking == id, let session else { return }
        asking = nil
        // The user is at the question: go on from here, as wxMaxima does.
        followsEvaluation = true
        // Keep what Maxima gets (the session adds a missing ";", not to a
        // debugger command), as wxMaxima stores it.
        var sent = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = sessionState == .debugger && sent.hasPrefix(":")
        if !command, !sent.hasSuffix(";") && !sent.hasSuffix("$") { sent += ";" }
        enqueue(id, .answered(sent))
        Task {
            do { try await session.answer(text) } catch { statusMessage = "\(error)" }
        }
    }

    // MARK: - Events to model, batched

    enum Change {
        case append(Output)
        case appendText(String)
        case label(Int)
        /// The statement failed: the text since it started becomes the error.
        case error(kind: String?, message: String)
        case answered(String)
        /// The cell starts running: the last run's outputs and label go.
        case clearOutputs
        /// Drops the empty text runs statement marks left behind.
        case cleanUp
    }

    /// Maps one cell event. Image bytes are read right away: Maxima's temp
    /// file disappears on kill and restart.
    func receive(_ event: CellEvent, for id: UUID) {
        switch event {
        case .started(let index, let statement):
            currentStatement[id] = index
            evaluatingCell = id
            if index == 0 {
                staleCells.remove(id)
                enqueue(id, .clearOutputs)
            }
            // Lisp mode has no input labels. Its statements are whole lines
            // without a terminator; normal statements end in ; or $ or are
            // :commands. (The state event comes too early to go by: the
            // to_lisp() cell itself has a label.)
            let lisp = statement.terminator == .line && !statement.text.hasPrefix(":")
            if index == 0, !lisp { enqueue(id, .label(nextLabel)) }
            enqueue(id, .appendText(Self.statementMark))
        case .math(let xml):
            let out = TranslationCache.shared.translate(xml)
            for path in out.imagePaths {
                if let data = FileManager.default.contents(atPath: path) {
                    let format = URL(filePath: path).pathExtension.lowercased()
                    // ppi is kept with the image, so the file says it too (wxMaxima reads it).
                    let attributes = out.imagePPI[path].map { ["ppi": $0] } ?? [:]
                    enqueue(id, .append(.image(data: data, format: format.isEmpty ? "png" : format, label: out.label,
                                               attributes: attributes)))
                } else {
                    enqueue(id, .append(.error(kind: nil, message: String(localized: "The plot file \(path) was gone before it could be read."))))
                }
            }
            if let animation = out.animation {
                let frames = animation.frames.compactMap { FileManager.default.contents(atPath: $0) }
                if frames.count == animation.frames.count, !frames.isEmpty {
                    let format = URL(filePath: animation.frames[0]).pathExtension.lowercased()
                    var attributes = animation.attributes
                    attributes["del"] = nil
                    enqueue(id, .append(.animation(frames: frames, format: format, label: out.label, attributes: attributes)))
                } else {
                    enqueue(id, .append(.error(kind: nil, message: String(localized: "The animation's frames were gone before they could be read."))))
                }
                return
            }
            // The empty line Maxima prints after an animation (ldisp's newline).
            if out.label?.hasPrefix("%t") == true, out.imagePaths.isEmpty, Self.isBlank(xml) { return }
            // A label with nothing after it (the empty result of a plot) is kept, as wxMaxima keeps it.
            if !out.mathML.isEmpty || (out.imagePaths.isEmpty && out.label != nil) {
                enqueue(id, .append(.math(xml: Self.storedMath(xml))))
            }
        case .text(let line):
            // The debugger's location goes to its controls, not the output.
            if let (path, number) = Self.debugMarker(line) {
                debugLocation = DebugLocation(path: path, line: number)
                return
            }
            enqueue(id, .appendText(line))
        case .question(let prompt):
            enqueue(id, .append(.question(prompt: Self.storedMath(prompt), answer: nil)))
            ask(in: id)
        case .debugger(let level):
            debugLevel = level
            enqueue(id, .append(.question(prompt: "<math><st>Maxima debugger (dbm:\(level))</st></math>", answer: nil)))
            ask(in: id)
        case .error(let kind, let message):
            enqueue(id, .error(kind: kind.rawValue, message: message))
            markError(in: id, syntax: kind == .syntax, message: message)
        case .interrupted:
            enqueue(id, .error(kind: "interrupted", message: String(localized: "Interrupted", comment: "Shown in a cell whose evaluation was interrupted")))
        case .skipped:
            break
        case .prompt(let label):
            nextLabel = label
        case .async(let xml):
            enqueue(id, .append(.math(xml: Self.storedMath(xml))))
        case .tag("wxxml-asciimath", let content):
            enqueue(id, .appendText(content))
        case .tag("statusbar", let content):
            statusMessage = content
            statusFromMaxima = true
        case .tag("worksheetexport", let content):
            // After this cell's outputs so far are in the model.
            flush()
            handleExportRequest(content)
        case .tag:
            break
        case .finished(let outcome):
            if case .sessionDied(let reason) = outcome {
                enqueue(id, .append(.error(kind: nil, message: String(localized: "Not finished: \(reason).", comment: "A cell left unfinished; the argument says what happened to Maxima"))))
            }
            if asking == id { asking = nil }
            switch outcome {
            case .failed: runFailed = true
            case .interrupted, .sessionDied: runStopped = true
            case .completed, .cancelled: break
            }
            currentStatement[id] = nil
            enqueue(id, .cleanUp)
            flush()
            running.remove(id)
            if running.isEmpty { evaluationEnded() }
            // Maxima's progress text ("Preparing Frame #3") is done once
            // nothing runs; wxMaxima shows "Ready" there.
            if running.isEmpty, statusFromMaxima {
                statusMessage = nil
                statusFromMaxima = false
            }
        }
    }

    /// A question or debugger prompt waits in the cell `id`: shows it now
    /// when the evaluation is followed, even in a folded section.
    private func ask(in id: UUID) {
        asking = id
        if followsEvaluation { reveal(id) }
        flush()
        tell(debugLevel == nil ? .question : .debugger)
    }

    /// The statement of the cell `id` Maxima is working on, while it is.
    private func runningStatement(of id: UUID) -> RunningStatement? {
        guard evaluatingCell == id, running.contains(id), let sent = sentStatements[id], let index = currentStatement[id],
              index < sent.ranges.count else { return nil }
        let range = sent.ranges[index]
        return RunningStatement(text: sent.text, range: NSRange(location: range.lowerBound, length: range.count))
    }

    /// The cell whose editor shows its running statement.
    @ObservationIgnored private var markedCell: UUID?

    /// Moves the mark to the statement Maxima is working on. Called with
    /// each flush, so statements that take no time never flicker.
    private func markRunningStatement() {
        if let old = markedCell, old != evaluatingCell { existingEditor(for: old)?.runningStatement = nil }
        markedCell = evaluatingCell
        guard let id = evaluatingCell else { return }
        existingEditor(for: id)?.runningStatement = runningStatement(of: id)
    }

    /// Marks the statement that failed in the cell's input, and for a
    /// syntax error the spot Maxima's parser stopped at (as wxMaxima does
    /// since GH #289).
    private func markError(in id: UUID, syntax: Bool, message: String) {
        guard let sent = sentStatements[id], let index = currentStatement[id], index < sent.ranges.count else { return }
        let statement = sent.ranges[index]
        var marks = errorMarks[id].flatMap { $0.text == sent.text ? $0 : nil }
            ?? ErrorMarks(text: sent.text, statements: [], spots: [])
        marks.statements.append(NSRange(location: statement.lowerBound, length: statement.count))
        if syntax, let spot = SyntaxErrorLocation.locate(output: message, cellText: sent.text, statement: statement) {
            marks.spots.append(NSRange(location: spot.lowerBound, length: spot.count))
        }
        setErrorMarks(marks, for: id)
    }

    private func setErrorMarks(_ marks: ErrorMarks?, for id: UUID) {
        errorMarks[id] = marks
        existingEditor(for: id)?.errorMarks = marks
    }

    /// Math as the model keeps it: one `<math>` element in canonical XML,
    /// so it comes back byte for byte from a saved .wxmx. Background output
    /// arrives as `<mth>`, prompts may hold several nodes.
    /// Math holding nothing but its label and blank text.
    static func isBlank(_ xml: String) -> Bool {
        let withoutLabel = xml.replacingOccurrences(of: #"<lbl[^>]*>.*?</lbl>"#, with: "", options: .regularExpression)
        let text = withoutLabel.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func storedMath(_ xml: String) -> String {
        guard let nodes = try? XMLTree.parseFragment(xml) else { return xml }
        let content: [XMLTreeNode]
        if nodes.count == 1, let name = nodes[0].name, name == "math" || name == "mth" {
            content = nodes[0].children
        } else {
            content = nodes
        }
        return XMLTreeNode.element(name: "math", attributes: [:], children: content).xml
    }

    /// Marks where a statement's text starts, so an error can take just that text.
    static let statementMark = "\u{1}"

    private func enqueue(_ id: UUID, _ change: Change) {
        pending[id, default: []].append(change)
        if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                self?.flush()
            }
        }
    }

    /// Applies pending output to the document (at most every 100 ms).
    func flush() {
        flushTask?.cancel()
        flushTask = nil
        let batch = pending
        pending = [:]
        if !batch.isEmpty { markEdited() }
        for (id, changes) in batch {
            document.worksheet.update(id) { cell in
                for change in changes { Self.apply(change, to: &cell) }
            }
        }
        if !batch.isEmpty { scrollToEvaluation() }
        markRunningStatement()
    }

    static func apply(_ change: Change, to cell: inout Cell) {
        switch change {
        case .label(let n):
            cell.inputLabel = n
        case .append(let output):
            cell.outputs.append(output)
        case .appendText(let line):
            if line == statementMark {
                cell.outputs.append(.text(""))   // a fresh text run for the statement
            } else if case .text(let previous)? = cell.outputs.last {
                cell.outputs[cell.outputs.count - 1] = .text(previous.isEmpty ? line : previous + "\n" + line)
            } else {
                cell.outputs.append(.text(line))
            }
        case .error(let kind, let message):
            // The error's lines already arrived as text: show that text as the error.
            if case .text(let text)? = cell.outputs.last, !text.isEmpty {
                cell.outputs[cell.outputs.count - 1] = .error(kind: kind, message: kind == "interrupted" ? message : text)
            } else {
                cell.outputs.append(.error(kind: kind, message: message))
            }
        case .clearOutputs:
            cell.outputs = []
            cell.inputLabel = nil
        case .cleanUp:
            cell.outputs.removeAll { if case .text(let t) = $0 { t.isEmpty } else { false } }
        case .answered(let answer):
            if let i = cell.outputs.lastIndex(where: { if case .question(_, nil) = $0 { true } else { false } }),
               case .question(let prompt, _) = cell.outputs[i] {
                cell.outputs[i] = .question(prompt: prompt, answer: answer)
            }
        }
    }
}

extension Cell {
    /// The cell shows a text editor (page breaks, image and unknown cells don't).
    var hasEditor: Bool { ![.raw, .pageBreak].contains(kind) }
}

/// Where a cell's last evaluation failed: the statements Maxima reported an
/// error for and the places a syntax error points at, as UTF-16 ranges in
/// `text`. Shown only while the cell still holds that text.
public struct ErrorMarks: Equatable, Sendable {
    public var text: String
    public var statements: [NSRange]
    public var spots: [NSRange]
}

/// The statement Maxima is working on, as a UTF-16 range in `text`; shown
/// only while the cell still holds that text.
struct RunningStatement: Equatable {
    var text: String
    var range: NSRange
}
