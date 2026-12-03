import Foundation

/// The business's pay link: the link payment method (Venmo, PayPal, Square,
/// Cash App, Custom) that an invoice's QR code shows and an emailed or
/// texted invoice carries. There's no field of its own: it's the first
/// active link method, in the order Payment Methods lists them, whose value
/// makes a web address. The PDF's QR code and the message both ask here, so
/// they can't point at two different links.
enum PayLink {

    /// The pay link's method among `methods`, or nil with none.
    static func method(in methods: [PaymentMethod]) -> PaymentMethod? {
        methods.enumerated()
            .filter { $0.element.isActive && $0.element.isURLBased }
            // In the list's order; two with one sort order keep the order given.
            .sorted { ($0.element.sortOrder, $0.offset) < ($1.element.sortOrder, $1.offset) }
            .first { url(from: $0.element.value) != nil }?
            .element
    }

    /// The pay link among `methods`, as a web address.
    static func url(in methods: [PaymentMethod]) -> URL? {
        method(in: methods).flatMap { url(from: $0.value) }
    }

    /// A pasted link as a web address. Links are kept as typed, usually
    /// with no scheme ("venmo.com/u/x"): "https://" is added then. Nil for
    /// text that isn't a web address (a handle, words, an empty value), so
    /// nothing is printed or sent as a link that doesn't open.
    nonisolated static func url(from value: String) -> URL? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }
        let full: String
        if let schemeEnd = text.range(of: "://") {
            let scheme = text[..<schemeEnd.lowerBound].lowercased()
            guard scheme == "https" || scheme == "http" else { return nil }
            full = text
        } else {
            full = "https://" + text
        }
        guard let url = URL(string: full),
              let host = url.host(percentEncoded: false), !host.isEmpty,
              url.user == nil,
              host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return url
    }

    /// What to keep from the Add Payment Method field, which starts filled
    /// with the provider's `prefix` ("venmo.com/u/") so that only a handle
    /// has to be typed. People paste their whole link after it instead, or
    /// type the handle with its "@" or "$", and the two halves joined make a
    /// link that opens nothing. So:
    /// - a whole link after the prefix is kept alone, without the prefix;
    /// - a handle's leading "@", and a "$" the prefix already ends with, go;
    /// - the prefix with nothing after it is nothing ("" — no link to save).
    /// A value that doesn't start with the prefix (it was cleared first) and
    /// one with no prefix (Zelle, Check, Custom) is only trimmed.
    nonisolated static func tidied(_ value: String, prefix: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty,
              text.count >= prefix.count,
              text.prefix(prefix.count).lowercased() == prefix.lowercased() else { return text }
        var rest = String(text.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if isWholeLink(rest) { return rest }
        if rest.hasPrefix("@") { rest.removeFirst() }
        if prefix.hasSuffix("$"), rest.hasPrefix("$") { rest.removeFirst() }
        return rest.isEmpty ? "" : String(text.prefix(prefix.count)) + rest
    }

    /// Whether `text` is a link by itself rather than a handle: it names a
    /// scheme, or it's a host followed by a path ("venmo.com/u/x"). A handle
    /// with a dot in it ("joe.smith") has no path, so it stays a handle.
    private nonisolated static func isWholeLink(_ text: String) -> Bool {
        if text.contains("://") { return true }
        return text.contains("/") && url(from: text) != nil
    }
}
