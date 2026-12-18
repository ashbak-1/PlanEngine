// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanKit.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI
import UniformTypeIdentifiers
import PlanKit

/// A plan saved as Microsoft Project XML (SPEC 10).
struct PlanDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.xml] }
    static var writableContentTypes: [UTType] { [.xml] }

    var project: Project
    /// What the reader had to drop or change. Shown once after opening; never saved.
    var openingWarnings: [PlanWarning] = []

    init() {
        project = Project.blank(today: WallTime.now)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let result = try MSPDIReader.read(data)
        var project = result.project
        project.reschedule()
        self.project = project
        self.openingWarnings = result.warnings + project.scheduleWarnings
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: MSPDIWriter.data(project))
    }
}

/// The task list as CSV, for the export panel.
struct CSVFile: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }

    var data: Data

    init(project: Project) {
        data = CSVExport.data(project)
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension MSPDIError: LocalizedError {
    public var errorDescription: String? { description }
}
