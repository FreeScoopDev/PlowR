import Foundation
import OSLog
import SwiftUI

/// A made file (a PDF, a spreadsheet) written to the temporary folder to be
/// shared. It's shared only once it's written: a failed write used to open
/// the share sheet anyway, offering a file that wasn't there, or an older
/// copy left from before. On failure the screen says so in one line
/// (`shareFileAlert`) and it's logged.
enum ShareFile {
    enum Kind {
        case pdf, file

        var failureTitle: String {
            switch self {
            case .pdf: "Couldn't Make the PDF"
            case .file: "Couldn't Save the File"
            }
        }

        /// Check PlowR's words for it (RecentProblems).
        var problemWords: String {
            switch self {
            case .pdf: "Couldn't make a PDF to share"
            case .file: "Couldn't save a file to share"
            }
        }
    }

    /// What the alert says.
    struct Failure: Error, Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// Writes `data` to `url` (protected), and returns the URL to share, or
    /// what to tell the user. `write` stands in for the disk in tests.
    static func write(_ data: Data, to url: URL, kind: Kind = .pdf, problems: RecentProblems = .shared,
                      using write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .completeFileProtection) })
        -> Result<URL, Failure> {
        do {
            try write(data, url)
            return .success(url)
        } catch {
            let nsError = error as NSError
            // The file name carries a client's name: private, as the system's words may be.
            log.error("Couldn't write \(url.lastPathComponent, privacy: .private): \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public) \(error.localizedDescription, privacy: .private)")
            return .failure(failure(error, kind: kind, problems: problems))
        }
    }

    /// The alert for `error`: the kind's title, and the system's own words on
    /// one line. Kept for Check PlowR too (`problems`), as fixed words and
    /// the error's domain and code: the system's words can name the file,
    /// and the file is named after a client.
    static func failure(_ error: Error, kind: Kind, problems: RecentProblems = .shared) -> Failure {
        problems.record(.share, kind.problemWords, error: error)
        let line = error.localizedDescription
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return Failure(title: kind.failureTitle, message: line)
    }

    private static let log = Logger(subsystem: "Scoops.PlowR", category: "ShareFile")
}

extension View {
    /// Says a file couldn't be written (`ShareFile.write`), once.
    func shareFileAlert(_ failure: Binding<ShareFile.Failure?>) -> some View {
        alert(failure.wrappedValue?.title ?? "", isPresented: Binding(
            get: { failure.wrappedValue != nil },
            set: { if !$0 { failure.wrappedValue = nil } }
        ), presenting: failure.wrappedValue) { _ in
            Button("OK", role: .cancel) { }
        } message: { failure in
            Text(failure.message)
        }
    }
}
