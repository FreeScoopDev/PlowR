import Foundation

/// The file an invoice's or proposal's PDF is shared as: one name for every
/// share and export path. It carries the kind and number ("Invoice INV-0042 –
/// Dana Smith.pdf"); every PDF used to be "Invoice-<Client>.pdf", so a
/// client's invoices couldn't be told apart in a mail or a folder, and two of
/// them were written over one temporary file.
nonisolated enum DocumentFile {

    /// "Invoice INV-0042 – Dana Smith.pdf", "Proposal – Dana Smith.pdf"; a
    /// document with no number yet leaves it out, and one with no client
    /// name is just its kind and number. Characters a file name can't
    /// safely hold are taken out of the client's name.
    static func name(isInvoice: Bool, number: String, clientName: String) -> String {
        let kind = isInvoice ? "Invoice" : "Proposal"
        let number = safe(number)
        let client = String(safe(clientName).prefix(80)).trimmingCharacters(in: .whitespaces)
        var name = number.isEmpty ? kind : "\(kind) \(number)"
        if !client.isEmpty { name += " – \(client)" }
        return name + ".pdf"
    }

    /// The folder, in the temporary folder, that every shared PDF is
    /// written under (one folder per document inside it). Named once here:
    /// `AccountEraser` removes it at launch and on Delete Account & Data.
    static let sharedFolderName = "PlowR Shared Documents"

    /// `sharedFolderName` in `directory`.
    static func sharedFolder(in directory: URL = FileManager.default.temporaryDirectory) -> URL {
        directory.appendingPathComponent(sharedFolderName, isDirectory: true)
    }

    /// Where a document's PDF is written to be shared: a folder of the
    /// document's own (its ID) in the shared folder, so two documents
    /// with the same name never share one file. Made if it isn't there.
    static func url(name: String, documentID: UUID,
                    in directory: URL = FileManager.default.temporaryDirectory) -> URL {
        let folder = sharedFolder(in: directory)
            .appendingPathComponent(documentID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name, isDirectory: false)
    }

    /// `text` with path separators, characters Windows and Files refuse,
    /// and control characters taken out (each a space), spaces collapsed, and
    /// no leading dot (a hidden file).
    static func safe(_ text: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters).union(.newlines)
        let spaced = String(String.UnicodeScalarView(text.unicodeScalars.map { unsafe.contains($0) ? " " : $0 }))
        let words = spaced.split(whereSeparator: { $0 == " " || $0 == "\t" })
        var result = words.joined(separator: " ")
        while result.hasPrefix(".") { result.removeFirst() }
        return result.trimmingCharacters(in: .whitespaces)
    }
}

extension DocumentFile {
    /// A saved document's file name.
    @MainActor
    static func name(for document: Proposal, isInvoice: Bool? = nil) -> String {
        name(isInvoice: isInvoice ?? document.isInvoice, number: document.invoiceNumber, clientName: document.clientName)
    }

    /// A saved document's file, in its own folder.
    @MainActor
    static func url(for document: Proposal, isInvoice: Bool? = nil) -> URL {
        url(name: name(for: document, isInvoice: isInvoice), documentID: document.id)
    }
}
