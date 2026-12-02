// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing
@testable import MaximaKit

struct FileCompletionTests {
    func context(_ text: String) -> FileCompletion.Context? {
        // `|` is the caret.
        let caret = (text as NSString).range(of: "|").location
        return FileCompletion.context(in: text.replacingOccurrences(of: "|", with: ""), caret: caret)
    }

    @Test func contexts() {
        #expect(context(#"load("dis|"#) == .init(kind: .package, range: NSRange(location: 6, length: 3), prefix: "dis", isClosed: false))
        #expect(context(#"load("di|s")"#) == .init(kind: .package, range: NSRange(location: 6, length: 3), prefix: "di", isClosed: true))
        #expect(context(#"load("|")"#)?.prefix == "")
        #expect(context(#"demo("a|")"#)?.kind == .demo)
        #expect(context(#"write_data([f(1), 2], "a|")"#)?.kind == .any)
        #expect(context(#"batch(concat("a|"))"#)?.kind == .any)
        #expect(context(#"load("dis"|)"#) == nil, "after the closing quote")
        #expect(context(#"load(dis|)"#) == nil)
        #expect(context(#"/* "dis| */"#) == nil)
    }

    @Test func anOpenStringLeavesWhatFollowsAlone() {
        // The string runs on to the next quote; only the name is replaced.
        let sameLine = context(#"load("dis|); x: "abc";"#)
        #expect(sameLine?.range == NSRange(location: 6, length: 3))
        #expect(sameLine?.isClosed == false)
        let nextLine = context("load(\"dis|\nload(\"draw\")$")
        #expect(nextLine?.range == NSRange(location: 6, length: 3))
        #expect(nextLine?.isClosed == false)
    }

    @Test func missingStrings() {
        func missing(_ text: String, _ location: Int, _ length: Int = 0) -> NSRange? {
            FileCompletion.missingString(in: text, selection: NSRange(location: location, length: length))
        }
        #expect(missing("load(", 5) == NSRange(location: 5, length: 0))
        #expect(missing("load()", 5) == NSRange(location: 5, length: 0))
        #expect(missing("load(x)", 5) == nil)
        #expect(missing("sin(", 4) == nil)
        #expect(missing("(", 1) == nil)
        #expect(missing("openr(<file>)", 6, 6) == NSRange(location: 6, length: 6))
        #expect(missing("f(<x>)", 2, 3) == nil)
    }

    @Test func itemsFromAFolder() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "macsima-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base.appending(path: "data/deep"), withIntermediateDirectories: true)
        for name in ["distance.mac", "notes.txt", ".hidden.mac", "data/points.csv", "data/more.mac"] {
            try Data().write(to: base.appending(path: name))
        }
        func names(_ text: String) throws -> [String] {
            FileCompletion.items(for: try #require(context(text)), base: base, packages: ["distrib", "draw"], demos: ["cf"]).map(\.name)
        }
        #expect(try names(#"load("dis|"#) == ["distance.mac", "distrib"])
        #expect(try names(#"load("DR|"#) == ["draw"], "the case is ignored when nothing matches")
        #expect(try names(#"load("|"#) == ["data/", "distance.mac", "distrib", "draw"])
        #expect(try names(#"load("data/|"#) == ["data/deep/", "data/more.mac"])
        #expect(try names(#"read_matrix("data/p|"#) == ["data/points.csv"])
        #expect(try names("load(\"\(base.path)/dis|") == ["\(base.path)/distance.mac"])
        #expect(try names(#"demo("c|"#) == ["cf"])
        #expect(try names(#"load("zzz|"#) == [])
    }

    @Test func worksheetLinesQuoteThePath() {
        let lines = GlueLisp.worksheetLines(path: #"/tmp/a "b"/s.wxmx"#)
        #expect(lines.contains(":lisp-quiet (setf $wxdirname \"/tmp/a \\\"b\\\"\")\n"))
        #expect(GlueLisp.worksheetLines(path: "/tmp/a\nb/s.wxmx").isEmpty)
    }
}

/// The working directory and the names offered, against a real Maxima.
@Suite(.serialized, .enabled(if: Integration.maximaAvailable))
struct WorkingDirectoryIntegrationTests {
    @Test func filesNextToTheWorksheetLoad() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "macsima cwd [v2] é \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, value) in [("one", 11), ("two", 22)] {
            let sub = folder.appending(path: name)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data("macsima_v: \(value)$\n".utf8).write(to: sub.appending(path: "mine.mac"))
        }
        var configuration = MaximaConfiguration()
        configuration.additionalSetupLines = GlueLisp.worksheetLines(path: folder.appending(path: "one/s.wxmx").path)
        let session = MaximaSession(configuration: configuration)
        let variables = Task { () -> FileCompletion.Folders? in
            for await event in session.events {
                if case .tag("variables", let content) = event, let folders = FileCompletion.Folders(variables: content) { return folders }
            }
            return nil
        }
        try await session.start()
        func value(_ id: String) async throws -> String {
            let events = await drain(try await session.evaluate(cellID: id, text: "load(\"mine.mac\")$ macsima_v;"))
            return events.compactMap { if case .math(let m) = $0 { m } else { nil } }.joined()
        }
        #expect(try await value("a").contains("<mn>11</mn>"))
        // Saved elsewhere.
        await session.setWorksheet(path: folder.appending(path: "two/s.wxmx").path)
        #expect(try await value("b").contains("<mn>22</mn>"))

        let folders = try #require(await variables.value)
        let packages = FileCompletion.names(under: folders.share, kind: .package)
        #expect(packages.isSuperset(of: ["distrib", "draw", "orthopoly"]))
        #expect(!folders.user.isEmpty)
        #expect(!FileCompletion.names(under: folders.share, kind: .demo).isEmpty)
        // A package is found by the name offered.
        let events = await drain(try await session.evaluate(cellID: "c", text: "load(\"distrib\")$ 5;"))
        #expect(events.last == .finished(.completed))
        await session.shutdown()
    }
}
