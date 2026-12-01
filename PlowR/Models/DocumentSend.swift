import Foundation
import SwiftData

/// One time an invoice or proposal went to its client: emailed or texted
/// from its page, or shared to them from the share sheet with Mark Sent on
/// (DocumentSends). A row each, not a list on the document: two devices
/// sending the same day both keep theirs when they sync.
@Model
final class DocumentSend {
    var id: UUID = UUID()
    var operatorID: String = ""
    var sentAt: Date = Date()
    /// How it went (DocumentSendChannel): "email", "text" or "share".
    var channel: String = ""
    /// The address or number it was addressed to; empty for a share.
    var recipient: String = ""
    var document: Proposal?

    init(operatorID: String, sentAt: Date, channel: String, recipient: String) {
        self.operatorID = operatorID
        self.sentAt = sentAt
        self.channel = channel
        self.recipient = recipient
    }
}
