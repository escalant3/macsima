// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import MaximaKit

/// The packages and demos Maxima can load by name, from its own folders.
/// Every window's Maxima is the same program, so one list serves the app.
@MainActor
final class MaximaFiles {
    static let shared = MaximaFiles()
    private(set) var packages: [String] = []
    private(set) var demos: [String] = []
    private var folders: FileCompletion.Folders?

    /// The glue's `<variables>`: looks through the folders when they are new.
    func ingest(variables content: String) {
        guard let new = FileCompletion.Folders(variables: content), new != folders else { return }
        folders = new
        Task {
            let found = await Task.detached {
                (FileCompletion.names(under: new.share, kind: .package).union(FileCompletion.names(under: new.user, kind: .package)),
                 FileCompletion.names(under: new.share, kind: .demo).union(FileCompletion.names(under: new.demo, kind: .demo)))
            }.value
            packages = found.0.sorted()
            demos = found.1.sorted()
        }
    }
}

/// The worksheet's folder is Maxima's working directory, as in wxMaxima; an
/// untitled worksheet's is the home folder.
extension WorksheetController {
    var folder: URL { fileURL?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser }

    /// `configuration` with the working directory for this worksheet.
    func inFolder(_ configuration: MaximaConfiguration) -> MaximaConfiguration {
        var configuration = configuration
        configuration.initialFolder = folder.path
        if let fileURL { configuration.additionalSetupLines += GlueLisp.worksheetLines(path: fileURL.path) }
        return configuration
    }

    /// What completes a file name in a code cell.
    func fileCompletions(_ context: FileCompletion.Context) -> [CompletionItem] {
        FileCompletion.items(for: context, base: folder, packages: MaximaFiles.shared.packages, demos: MaximaFiles.shared.demos)
    }
}
