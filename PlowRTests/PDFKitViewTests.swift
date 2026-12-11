import PDFKit
import SwiftUI
import Testing
import UIKit
@testable import PlowR

/// The PDF on an invoice's page and in the preview follows the document:
/// `PDFKitView` swaps a changed PDF in after the screen update that brought
/// it, so it has to be seen to arrive. That the swap doesn't freeze the app
/// while text in the PDF is selected is the QA pre-pass's `invoice-page`.
@MainActor
struct PDFKitViewTests {
    @Observable final class Page { var data = Data() }

    struct Host: View {
        let page: Page
        var body: some View { PDFKitView(data: page.data) }
    }

    @Test func showsTheFirstPDFAtOnce() throws {
        let (_, window, shown) = try show("First")
        defer { window.isHidden = true }
        #expect(text(shown) == "First")
    }

    @Test func aChangedPDFReplacesTheOneShown() async throws {
        let (page, window, shown) = try show("Draft")
        defer { window.isHidden = true }
        page.data = pdf("Sent")
        await settle { text(shown) == "Sent" }
        #expect(text(shown) == "Sent")
    }

    @Test func ofTwoQuickChangesTheLastIsShown() async throws {
        let (page, window, shown) = try show("Draft")
        defer { window.isHidden = true }
        page.data = pdf("Sent")
        window.layoutIfNeeded()
        page.data = pdf("Paid")
        await settle { text(shown) == "Paid" }
        // And it stays: the first change doesn't land late over it.
        try await Task.sleep(for: .milliseconds(200))
        #expect(text(shown) == "Paid")
    }

    @Test func theSamePDFAgainIsLeftAlone() async throws {
        let (page, window, shown) = try show("Draft")
        defer { window.isHidden = true }
        let before = shown.document
        page.data = Data(page.data)
        try await Task.sleep(for: .milliseconds(200))
        #expect(shown.document === before)
    }

    // MARK: Helpers

    private func show(_ words: String) throws -> (Page, UIWindow, PDFView) {
        let page = Page()
        page.data = pdf(words)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(page: page))
        window.isHidden = false
        window.layoutIfNeeded()
        return (page, window, try #require(pdfView(in: window)))
    }

    private func pdfView(in view: UIView) -> PDFView? {
        (view as? PDFView) ?? view.subviews.lazy.compactMap { pdfView(in: $0) }.first
    }

    private func text(_ view: PDFView) -> String? {
        view.document?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func pdf(_ words: String) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 300)).pdfData { context in
            context.beginPage()
            (words as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
        }
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(20)) }
    }
}
