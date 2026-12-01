import UIKit
import CoreLocation
import CoreImage
import CoreImage.CIFilterBuiltins

struct PDFGenerator {

    // MARK: - Palette
    static let ink       = UIColor(white: 0.06, alpha: 1)
    static let inkDark   = UIColor(white: 0.20, alpha: 1)
    static let inkMid    = UIColor(white: 0.48, alpha: 1)
    static let inkLight  = UIColor(white: 0.66, alpha: 1)
    private static let ruleLight = UIColor(white: 0.84, alpha: 1)
    private static let ruleMid   = UIColor(white: 0.52, alpha: 1)

    // Brand navy, the same colour as BusinessProfile's default accent
    private static let defaultAccent = PlowRColor.navyUIColor

    // MARK: - Fonts
    // GillSans family for all headings/labels — clean, readable, strong character.
    // Verdana for body — highest x-height of any common font, excellent for older readers.

    private static func displayFont(_ size: CGFloat) -> UIFont {
        UIFont(name: "GillSans-Bold", size: size)
            ?? .systemFont(ofSize: size, weight: .bold)
    }
    private static func headingFont(_ size: CGFloat) -> UIFont {
        UIFont(name: "GillSans", size: size)
            ?? .systemFont(ofSize: size, weight: .regular)
    }
    static func labelFont(_ size: CGFloat) -> UIFont {
        UIFont(name: "GillSans-SemiBold", size: size)
            ?? UIFont(name: "GillSans-Bold", size: size)
            ?? .systemFont(ofSize: size, weight: .semibold)
    }
    private static func bodyFont(_ size: CGFloat) -> UIFont {
        UIFont(name: "Verdana", size: size)
            ?? .systemFont(ofSize: size)
    }
    static func bodyBoldFont(_ size: CGFloat) -> UIFont {
        UIFont(name: "Verdana-Bold", size: size)
            ?? .systemFont(ofSize: size, weight: .semibold)
    }
    private static func italicFont(_ size: CGFloat) -> UIFont {
        UIFont(name: "GillSans-Italic", size: size)
            ?? .italicSystemFont(ofSize: size)
    }

    // MARK: - Public Entry Point

    /// forceIsInvoice bypasses proposal.isInvoice to avoid SwiftData quirks on non-context objects.
    /// PlowR's line on free-tier documents (PlowR Pro leaves it off): the
    /// business's name stays, and every document sent is a small ad.
    nonisolated static let plowRLine = "Prepared with PlowR · getplowr.app"

    /// The footer: the business's name, then PlowR's line unless Pro.
    nonisolated static func footerText(companyName: String?, madeWithPlowR: Bool) -> String {
        let company = (companyName ?? "").trimmingCharacters(in: .whitespaces)
        switch (company.isEmpty, madeWithPlowR) {
        case (true, true): return plowRLine
        case (true, false): return ""
        case (false, true): return "\(company)  ·  \(plowRLine)"
        case (false, false): return company
        }
    }

    /// The business's mailing address as a document's header prints it: a
    /// line each, blank lines dropped, at most three.
    nonisolated static func addressLines(_ address: String) -> [String] {
        Array(address.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(3))
    }

    /// The mailing address on one line ("Mail to:", a one-line header): the
    /// same lines the header prints, so the two never disagree.
    nonisolated static func addressLine(_ address: String) -> String {
        addressLines(address).joined(separator: ", ")
    }

    /// The header's "Date:": an invoice's own date (InvoiceDates), a
    /// proposal's the day it was made. The due line's terms count from it.
    static func headerDate(of proposal: Proposal, isInvoice: Bool) -> Date {
        InvoiceDates.date(isInvoice: isInvoice, invoiceDate: proposal.invoiceDate,
                          sentAt: proposal.invoiceSentAt, createdAt: proposal.createdAt)
    }

    /// An invoice's due line (dueLine), its terms counted as InvoiceDates
    /// says: from its own date, or for one from before, as it always was.
    static func dueLine(of proposal: Proposal, isInvoice: Bool, due: Date) -> String {
        let dates = InvoiceDates.dates(isInvoice: isInvoice, invoiceDate: proposal.invoiceDate,
                                       sentAt: proposal.invoiceSentAt, createdAt: proposal.createdAt)
        return dueLine(issued: dates.date, sent: dates.termsSent, due: due)
    }

    /// "Tax ID: …" under the license line, on an invoice only (paid and void
    /// ones too), never a proposal; nil with no tax number.
    static func taxIDLine(profile: BusinessProfile?, isInvoice: Bool) -> String? {
        let number = (profile?.taxNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard isInvoice, !number.isEmpty else { return nil }
        return "Tax ID: \(number)"
    }

    /// What an invoice prints under DUE DATE: the date, and beside it the
    /// terms its own dates state (InvoiceTerms.statedTerms), if any.
    nonisolated static func dueLine(issued: Date, sent: Date? = nil, due: Date, calendar: Calendar = .current) -> String {
        let fmt = DateFormatter(); fmt.dateStyle = .long; fmt.calendar = calendar; fmt.timeZone = calendar.timeZone
        let date = fmt.string(from: due)
        guard let terms = InvoiceTerms.statedTerms(issued: issued, sent: sent, due: due, calendar: calendar) else { return date }
        return "\(date)  ·  \(terms)"
    }

    /// Whether the document being drawn carries PlowR's line, for the
    /// footer drawn from deep inside the page layout.
    @TaskLocal private static var madeWithPlowR = true

    /// An invoice or proposal. `madeWithPlowR` is `Access.showsMadeWithPlowR`.
    static func generate(
        proposal: Proposal,
        zones: [PropertyZone] = [],
        profile: BusinessProfile?,
        paymentMethods: [PaymentMethod] = [],
        forceIsInvoice: Bool? = nil,
        madeWithPlowR: Bool
    ) -> Data {
        $madeWithPlowR.withValue(madeWithPlowR) {
            render(proposal: proposal, zones: zones, profile: profile, paymentMethods: paymentMethods,
                   forceIsInvoice: forceIsInvoice)
        }
    }

    private static func render(
        proposal: Proposal,
        zones: [PropertyZone],
        profile: BusinessProfile?,
        paymentMethods: [PaymentMethod],
        forceIsInvoice: Bool?
    ) -> Data {
        let pageW:   CGFloat = 612
        let pageH:   CGFloat = 792
        let margin:  CGFloat = 54
        let contentW = pageW - margin * 2

        let isInvoice     = forceIsInvoice ?? proposal.isInvoice
        let colorPDFs     = profile?.colorPDFs     ?? true
        let compactHeader = profile?.compactHeader ?? false
        let accent = Self.accent(for: profile)

        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: pageW, height: pageH))
        return renderer.pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = margin
            let pageBottom = pageH - margin - 40

            // Top accent bar — professional framing at page edge
            accent.withAlphaComponent(0.9).setFill()
            UIBezierPath(rect: CGRect(x: 0, y: 0, width: pageW, height: 5)).fill()

            y = drawHeader(profile: profile, isInvoice: isInvoice,
                           invoiceNumber: proposal.invoiceNumber, date: headerDate(of: proposal, isInvoice: isInvoice),
                           contentW: contentW, margin: margin, y: y, accent: accent,
                           compactHeader: compactHeader)
            y += 18
            drawHRule(x: margin, y: y, width: contentW, weight: 0.75, color: ruleLight)
            y += 22

            y = drawClientBlock(proposal: proposal, isInvoice: isInvoice,
                                zones: zones, contentW: contentW, margin: margin,
                                y: y, accent: accent, colorPDFs: colorPDFs)
            y += 22
            drawHRule(x: margin, y: y, width: contentW, weight: 0.75, color: ruleLight)
            y += 24

            // A page's footer, then a new page with its accent bar; returns
            // where its content starts.
            func newPage() -> CGFloat {
                drawFooter(profile: profile, pageW: pageW, pageH: pageH, margin: margin, contentW: contentW)
                ctx.beginPage()
                accent.withAlphaComponent(0.9).setFill()
                UIBezierPath(rect: CGRect(x: 0, y: 0, width: pageW, height: 5)).fill()
                return margin + 10
            }
            let pageTop = margin + 10

            // Totals: measured, and kept together. The table keeps its last
            // row with them, so they never start a page alone.
            let totalsHeight = measured {
                drawTotals(proposal: proposal, isInvoice: isInvoice, contentW: contentW,
                           margin: margin, y: 0, accent: accent)
            }
            y = drawServiceTable(proposal: proposal, contentW: contentW,
                                 margin: margin, y: y, accent: accent, pageBottom: pageBottom,
                                 pageTop: pageTop, keepWithLast: 16 + totalsHeight, newPage: newPage)
            y += 16
            if y + totalsHeight > pageBottom { y = newPage() }
            y = drawTotals(proposal: proposal, isInvoice: isInvoice,
                           contentW: contentW, margin: margin, y: y, accent: accent)

            // Notes and the disclaimer: measured; a block that fits on a page
            // moves whole to the next one, a longer one runs on to it.
            if !proposal.notes.isEmpty {
                y += 26
                let font = bodyFont(10.5)
                let block = 15 + textHeight(proposal.notes, width: contentW, font: font)
                let firstLine = 15 + textHeight("A", width: contentW, font: font)
                if y + block > pageBottom, block <= pageBottom - pageTop || y + firstLine > pageBottom {
                    y = newPage()
                }
                y = drawNotes(proposal: proposal, contentW: contentW, margin: margin, y: y,
                              pageBottom: pageBottom, pageTop: pageTop, newPage: newPage)
            }

            if !proposal.disclaimer.isEmpty {
                y += 18
                let font = italicFont(9)
                let block = 10 + textHeight(proposal.disclaimer, width: contentW, font: font)
                let firstLine = 10 + textHeight("A", width: contentW, font: font)
                if y + block > pageBottom, block <= pageBottom - pageTop || y + firstLine > pageBottom {
                    y = newPage()
                }
                y = drawDisclaimer(proposal: proposal, contentW: contentW, margin: margin, y: y,
                                   pageBottom: pageBottom, pageTop: pageTop, newPage: newPage)
            }

            let activeMethods = paymentMethods.filter { $0.isActive }
            if isInvoice && !activeMethods.isEmpty {
                y += 22
                let mailTo = addressLine(profile?.address ?? "")
                let height = measured {
                    drawPaymentSection(methods: activeMethods, mailTo: mailTo, contentW: contentW,
                                       margin: margin, y: 0, accent: accent, pageBottom: .greatestFiniteMagnitude,
                                       newPage: { 0 }, ctx: nil)
                }
                if y + height > pageBottom { y = newPage() }
                drawPaymentSection(methods: activeMethods, mailTo: mailTo,
                                   contentW: contentW, margin: margin, y: y, accent: accent,
                                   pageBottom: pageBottom, newPage: newPage, ctx: ctx)
            }

            drawFooter(profile: profile, pageW: pageW, pageH: pageH,
                       margin: margin, contentW: contentW)
        }
    }

    // MARK: - Header

    @discardableResult
    private static func drawHeader(
        profile: BusinessProfile?, isInvoice: Bool,
        invoiceNumber: String, date: Date,
        contentW: CGFloat, margin: CGFloat, y: CGFloat, accent: UIColor,
        compactHeader: Bool = false
    ) -> CGFloat {
        let rightW:  CGFloat = 180
        let leftW    = contentW - rightW - 14
        let dateFmt  = DateFormatter(); dateFmt.dateStyle = .short

        // Right — document title; compact mode shrinks it for narrow logo-heavy headers
        let titleSize: CGFloat = compactHeader ? 15 : 20
        let docTitle = isInvoice ? "INVOICE" : "PROPOSAL"
        drawText(docTitle, x: margin + leftW + 14, y: y - 2, width: rightW,
                 font: displayFont(titleSize), color: accent, kern: 2.5, alignment: .right, singleLine: true)

        var metaY = y + (compactHeader ? 20 : 27)
        if isInvoice && !invoiceNumber.isEmpty {
            labeled("Invoice\u{00A0}#", value: invoiceNumber)
                .draw(in: CGRect(x: margin + leftW + 14, y: metaY, width: rightW, height: 20))
            metaY += 15
        }
        labeled("Date:", value: dateFmt.string(from: date))
            .draw(in: CGRect(x: margin + leftW + 14, y: metaY, width: rightW, height: 20))
        metaY += 15

        // Left — company block
        var leftY = y
        var logoOffset: CGFloat = 0
        if let logoData = profile?.logoData, let logo = PhotoSize.pdfLogo(logoData, fitting: CGSize(width: 72, height: 48)) {
            let logoH: CGFloat = 48
            let scale = min(logoH / logo.size.height, 72 / logo.size.width)
            let lW = logo.size.width * scale, lH = logo.size.height * scale
            logo.draw(in: CGRect(x: margin, y: leftY, width: lW, height: lH))
            logoOffset = lW + 12
        }
        let name = profile.flatMap { $0.companyName.isEmpty ? nil : $0.companyName } ?? "Service Provider"
        drawText(name, x: margin + logoOffset, y: leftY, width: leftW - logoOffset,
                 font: headingFont(14), color: ink, singleLine: true)
        leftY += 18
        if let tagline = profile?.tagline, !tagline.isEmpty {
            drawText(tagline, x: margin + logoOffset, y: leftY, width: leftW - logoOffset,
                     font: bodyFont(9.5), color: inkMid, singleLine: true)
            leftY += 13
        }
        for line in addressLines(profile?.address ?? "") {
            drawText(line, x: margin + logoOffset, y: leftY, width: leftW - logoOffset,
                     font: bodyFont(9), color: inkMid, singleLine: true)
            leftY += 12
        }
        let contacts = [profile?.phone, profile?.email].compactMap { $0 }.filter { !$0.isEmpty }
        if !contacts.isEmpty {
            drawText(contacts.joined(separator: "   ·   "), x: margin + logoOffset, y: leftY,
                     width: leftW - logoOffset, font: bodyFont(9), color: inkLight, singleLine: true)
            leftY += 12
        }
        if let lic = profile?.licenseNumber, !lic.isEmpty {
            drawText("License: \(lic)", x: margin + logoOffset, y: leftY,
                     width: leftW - logoOffset, font: bodyFont(9), color: inkLight)
            leftY += 12
        }
        if let taxID = taxIDLine(profile: profile, isInvoice: isInvoice) {
            drawText(taxID, x: margin + logoOffset, y: leftY,
                     width: leftW - logoOffset, font: bodyFont(9), color: inkLight)
            leftY += 12
        }

        // Thin vertical rule separating company block from document-type block
        let ruleBottom = max(leftY, metaY)
        ruleLight.withAlphaComponent(0.6).setStroke()
        let vr = UIBezierPath()
        vr.move(to: CGPoint(x: margin + leftW + 7, y: y))
        vr.addLine(to: CGPoint(x: margin + leftW + 7, y: ruleBottom))
        vr.lineWidth = 0.5; vr.stroke()

        return ruleBottom
    }

    /// Gill Sans bold label + Verdana value, right-aligned.
    private static func labeled(_ label: String, value: String) -> NSAttributedString {
        let para = NSMutableParagraphStyle(); para.alignment = .right
        let str = NSMutableAttributedString(string: "\(label) ", attributes: [
            .font: labelFont(9), .foregroundColor: inkMid, .paragraphStyle: para
        ])
        str.append(NSAttributedString(string: value, attributes: [
            .font: bodyFont(9), .foregroundColor: inkDark, .paragraphStyle: para
        ]))
        return str
    }

    // MARK: - Client Block + Minimap

    @discardableResult
    private static func drawClientBlock(
        proposal: Proposal, isInvoice: Bool,
        zones: [PropertyZone], contentW: CGFloat, margin: CGFloat, y: CGFloat,
        accent: UIColor, colorPDFs: Bool
    ) -> CGFloat {
        let validZones = zones.filter { $0.coordinates.count >= 3 }
        let hasMap     = !validZones.isEmpty
        // Minimap needs extra ring for compass labels outside circle
        let mapD:      CGFloat = 120
        let compassRing: CGFloat = 20   // extra space outside circle for ticks + labels
        let totalMapW  = mapD + compassRing * 2
        let leftW      = hasMap ? contentW - totalMapW - 16 : contentW

        var leftY = y

        drawText("BILLED TO", x: margin, y: leftY, width: leftW,
                 font: labelFont(8), color: accent, kern: 1.8)
        leftY += 15
        // Each measured: a name or address that wraps (beside the map, the
        // column is narrow) pushes what follows down instead of under it.
        drawText(proposal.clientName, x: margin, y: leftY, width: leftW,
                 font: headingFont(14), color: ink)
        leftY += 19 + extraLines(proposal.clientName, width: leftW, font: headingFont(14))
        if !proposal.clientAddress.isEmpty {
            drawText(proposal.clientAddress, x: margin, y: leftY, width: leftW - 8,
                     font: bodyFont(11), color: inkDark)
            leftY += 15 + extraLines(proposal.clientAddress, width: leftW - 8, font: bodyFont(11))
        }
        if !proposal.clientPhone.isEmpty {
            drawText(proposal.clientPhone, x: margin, y: leftY, width: leftW - 8,
                     font: bodyFont(11), color: inkDark)
            leftY += 15 + extraLines(proposal.clientPhone, width: leftW - 8, font: bodyFont(11))
        }

        if isInvoice, let due = proposal.invoiceDueDate {
            leftY += 8
            drawText("DUE DATE", x: margin, y: leftY, width: leftW,
                     font: labelFont(8), color: accent, kern: 1.8)
            leftY += 14
            // The terms from the invoice's own dates (InvoiceDates: one from
            // before reads as it always did), never the profile's choice
            // now: a document mustn't restate its terms later.
            drawText(dueLine(of: proposal, isInvoice: isInvoice, due: due),
                     x: margin, y: leftY, width: leftW,
                     font: bodyBoldFont(11), color: ink)
            leftY += 15
        } else if !isInvoice, let validUntil = proposal.validUntil {
            leftY += 8
            let fmt = DateFormatter(); fmt.dateStyle = .long
            drawText("VALID UNTIL", x: margin, y: leftY, width: leftW,
                     font: labelFont(8), color: accent, kern: 1.8)
            leftY += 14
            drawText(fmt.string(from: validUntil), x: margin, y: leftY, width: leftW,
                     font: bodyBoldFont(11), color: ink)
            leftY += 15
        }

        if hasMap {
            // Center the minimap (including compass ring) in the right column
            let mapAreaX = margin + leftW + 16
            let center = CGPoint(
                x: mapAreaX + compassRing + mapD / 2,
                y: y + compassRing + mapD / 2 + 4
            )
            drawMinimap(zones: validZones, center: center,
                        radius: mapD / 2, accent: accent, colorPDFs: colorPDFs)
        }

        let mapBottom = hasMap ? y + mapD + compassRing * 2 + 8 : y
        return max(leftY, mapBottom)
    }

    // MARK: - Minimap

    private static func drawMinimap(
        zones: [PropertyZone], center: CGPoint, radius: CGFloat,
        accent: UIColor, colorPDFs: Bool
    ) {
        let allCoords = zones.flatMap { $0.coordinates }
        guard let bounds = CoordinateBounds(allCoords) else { return }

        let rawMinLat = bounds.minLatitude
        let rawMinLon = bounds.minLongitude
        let latSpan   = bounds.latitudeSpan
        let lonSpan   = bounds.longitudeSpan
        guard latSpan > 0, lonSpan > 0 else { return }

        let cosLat  = CGFloat(cos(bounds.center.latitude * .pi / 180))
        let adjLon  = CGFloat(lonSpan) * cosLat
        let fitSize = radius * 2 * 0.78
        let scale   = min(fitSize / adjLon, fitSize / CGFloat(latSpan))
        let drawW   = adjLon * scale
        let drawH   = CGFloat(latSpan) * scale
        let originX = center.x - drawW / 2
        let originY = center.y - drawH / 2

        func toPoint(_ c: CLLocationCoordinate2D) -> CGPoint {
            CGPoint(
                x: originX + CGFloat(c.longitude - rawMinLon) * cosLat * scale,
                y: originY + CGFloat(1.0 - (c.latitude - rawMinLat) / latSpan) * drawH
            )
        }

        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let circleRect = CGRect(x: center.x - radius, y: center.y - radius,
                                width: radius * 2, height: radius * 2)

        // Interior (clipped to circle)
        ctx.saveGState()
        UIBezierPath(ovalIn: circleRect).addClip()

        UIColor(white: 0.955, alpha: 1).setFill()
        UIBezierPath(ovalIn: circleRect).fill()

        let zoneAlphas: [CGFloat] = [0.82, 0.42, 0.62, 0.28, 0.72]
        for (i, zone) in zones.enumerated() {
            guard zone.coordinates.count >= 3 else { continue }
            let pts  = zone.coordinates.map { toPoint($0) }
            let path = UIBezierPath()
            path.move(to: pts[0]); pts.dropFirst().forEach { path.addLine(to: $0) }; path.close()
            let a = zoneAlphas[i % zoneAlphas.count]
            let fillColor: UIColor = colorPDFs
                ? accent.withAlphaComponent(a)
                : UIColor(white: 0.55 - a * 0.2, alpha: 1)
            fillColor.setFill()
            accent.withAlphaComponent(min(1, a + 0.12)).setStroke()
            path.lineWidth = 0.75; path.fill(); path.stroke()
        }

        // Zone labels inside circle
        for (i, zone) in zones.enumerated() {
            guard zone.coordinates.count >= 3 else { continue }
            let pts = zone.coordinates.map { toPoint($0) }
            let cx  = pts.map(\.x).reduce(0, +) / CGFloat(pts.count)
            let cy  = pts.map(\.y).reduce(0, +) / CGFloat(pts.count)
            guard circleRect.contains(CGPoint(x: cx, y: cy)) else { continue }
            let a   = zoneAlphas[i % zoneAlphas.count]
            let fg: UIColor = a > 0.55 ? .white : UIColor(white: 0.1, alpha: 1)
            let attr = NSAttributedString(string: zone.label, attributes: [
                .font: UIFont(name: "GillSans-Bold", size: 6.5) ?? .systemFont(ofSize: 6.5, weight: .bold),
                .foregroundColor: fg
            ])
            let sz = attr.size()
            attr.draw(at: CGPoint(x: cx - sz.width / 2, y: cy - sz.height / 2))
        }

        ctx.restoreGState()

        // Circle border
        accent.withAlphaComponent(0.5).setStroke()
        UIBezierPath(ovalIn: circleRect.insetBy(dx: 0.5, dy: 0.5)).lineWidth = 1.2
        UIBezierPath(ovalIn: circleRect.insetBy(dx: 0.5, dy: 0.5)).stroke()

        // Degree hash marks on the ring outside the circle
        drawCompassRing(center: center, radius: radius, accent: accent)
    }

    private static func drawCompassRing(center: CGPoint, radius: CGFloat, accent: UIColor) {
        // 12 tick marks at 30° intervals — major at cardinal (every 90°), minor otherwise
        for i in 0..<12 {
            let angleDeg = Double(i) * 30.0
            let angleRad = CGFloat(angleDeg - 90) * .pi / 180  // -90° rotates 0° to top (N)
            let isMajor  = i % 3 == 0   // 0°, 90°, 180°, 270°
            let tickInner = radius + 3
            let tickOuter = radius + (isMajor ? 10 : 6)
            let cosA = cos(angleRad), sinA = sin(angleRad)

            inkLight.withAlphaComponent(isMajor ? 0.7 : 0.45).setStroke()
            let tick = UIBezierPath()
            tick.move(to: CGPoint(x: center.x + tickInner * cosA, y: center.y + tickInner * sinA))
            tick.addLine(to: CGPoint(x: center.x + tickOuter * cosA, y: center.y + tickOuter * sinA))
            tick.lineWidth = isMajor ? 1.2 : 0.75
            tick.stroke()
        }

        // N arrow — small filled triangle just above the tick at N
        let arrowTip  = CGPoint(x: center.x, y: center.y - radius - 3)
        let arrowBase = center.y - radius + 5
        let aw: CGFloat = 5
        accent.setFill()
        let arrow = UIBezierPath()
        arrow.move(to: arrowTip)
        arrow.addLine(to: CGPoint(x: center.x - aw, y: arrowBase))
        arrow.addLine(to: CGPoint(x: center.x + aw, y: arrowBase))
        arrow.close(); arrow.fill()

        // Cardinal labels outside the tick ring
        let labelOffset: CGFloat = radius + 18
        let cardinals: [(String, CGFloat, Bool)] = [
            ("N", -.pi / 2, true),
            ("S",  .pi / 2, false),
            ("E",  0,       false),
            ("W",  .pi,     false),
        ]
        for (label, angle, isNorth) in cardinals {
            let lx = center.x + labelOffset * cos(angle)
            let ly = center.y + labelOffset * sin(angle)
            let font: UIFont = isNorth
                ? (UIFont(name: "GillSans-Bold", size: 10)   ?? .systemFont(ofSize: 10, weight: .bold))
                : (UIFont(name: "GillSans-SemiBold", size: 8) ?? .systemFont(ofSize: 8))
            let color: UIColor = isNorth ? accent : inkMid
            let attr = NSAttributedString(string: label,
                                          attributes: [.font: font, .foregroundColor: color])
            let sz = attr.size()
            attr.draw(at: CGPoint(x: lx - sz.width / 2, y: ly - sz.height / 2))
        }
    }

    // MARK: - Service Table

    /// The line-item table's columns: description, zone, quantity, amount.
    static func tableColumns(contentW: CGFloat) -> (c1: CGFloat, c2: CGFloat, c3: CGFloat, c4: CGFloat) {
        let c1 = contentW * 0.44, c2 = contentW * 0.22, c3 = contentW * 0.14
        return (c1, c2, c3, contentW - c1 - c2 - c3)
    }

    static var rowNameFont: UIFont { bodyBoldFont(11) }
    static var rowDataFont: UIFont { bodyFont(11) }
    static var rowNoteFont: UIFont { italicFont(9) }

    /// A line's row in the table: where its note starts below the row's
    /// first line, and how tall the row is.
    struct LineRow: Equatable {
        var noteOffset: CGFloat
        var height: CGFloat
    }

    /// The row for a line, measured at the columns' real widths: the name,
    /// then the note under the name's last line; the zone beside them. A
    /// row with one line of each is 26 pt, or 34 with a note, as it always
    /// was; each line more makes it taller. (Rows were 26 or 34 whatever
    /// the text, so a wrapped name printed over its note and a wrapped note
    /// over the next row.)
    static func lineRow(name: String, note: String, zone: String, contentW: CGFloat) -> LineRow {
        let columns = tableColumns(contentW: contentW)
        let textW = columns.c1 - 15
        let nameExtra = extraLines(name, width: textW, font: rowNameFont)
        let zoneExtra = extraLines(zone, width: columns.c2, font: rowDataFont)
        let noteOffset = 14 + nameExtra
        guard !note.isEmpty else {
            return LineRow(noteOffset: noteOffset, height: 26 + max(nameExtra, zoneExtra))
        }
        let noteExtra = extraLines(note, width: textW, font: rowNoteFont)
        return LineRow(noteOffset: noteOffset, height: 34 + max(nameExtra + noteExtra, zoneExtra))
    }

    /// How many rows go on each page of the table. `firstSpace` is what's
    /// left on the first page under the column headers, `pageSpace` what a
    /// continued page has. A row is never split; a row taller than a whole
    /// page gets a page of its own (its note runs on). The last row goes to
    /// the next page with `keepWithLast` (the totals) when they don't fit
    /// after it, so the totals never start a page with nothing above them,
    /// unless the last row is alone on its page already.
    static func rowsPerPage(_ heights: [CGFloat], firstSpace: CGFloat, pageSpace: CGFloat,
                            keepWithLast: CGFloat) -> [Int] {
        var pages = [0]
        var space = firstSpace
        for height in heights {
            let onFreshPage = pages.count > 1 && pages[pages.count - 1] == 0
            if height > space, !onFreshPage {
                pages.append(0)
                space = pageSpace
            }
            pages[pages.count - 1] += 1
            space -= height
        }
        if let last = heights.last, keepWithLast > space, pages[pages.count - 1] > 1,
           last + keepWithLast <= pageSpace {
            pages[pages.count - 1] -= 1
            pages.append(1)
        }
        return pages
    }

    @discardableResult
    private static func drawServiceTable(
        proposal: Proposal, contentW: CGFloat, margin: CGFloat,
        y: CGFloat, accent: UIColor, pageBottom: CGFloat, pageTop: CGFloat,
        keepWithLast: CGFloat, newPage: () -> CGFloat
    ) -> CGFloat {
        var curY = y
        let (c1, c2, c3, c4) = tableColumns(contentW: contentW)

        // Section label
        drawText("DESCRIPTION OF SERVICES", x: margin, y: curY, width: contentW,
                 font: labelFont(8.5), color: accent, kern: 2)
        curY += 16

        curY = drawServiceTableHeaders(contentW: contentW, margin: margin, y: curY,
                                       accent: accent, c1: c1, c2: c2, c3: c3, c4: c4)
        let headersHeight = curY - y

        let nameFont = rowNameFont
        let dataFont = rowDataFont
        let noteFont = rowNoteFont
        let items    = proposal.sortedLineItems
        let rows = items.map { lineRow(name: $0.serviceName, note: $0.itemNotes, zone: $0.zoneLabel, contentW: contentW) }
        let pages = rowsPerPage(rows.map(\.height), firstSpace: pageBottom - curY,
                                pageSpace: pageBottom - pageTop - headersHeight, keepWithLast: keepWithLast)
        var index = 0
        for (page, count) in pages.enumerated() {
            if page > 0 {
                curY = newPage()
                drawText("DESCRIPTION OF SERVICES (continued)", x: margin, y: curY, width: contentW,
                         font: labelFont(8.5), color: accent, kern: 2)
                curY += 16
                curY = drawServiceTableHeaders(contentW: contentW, margin: margin, y: curY,
                                               accent: accent, c1: c1, c2: c2, c3: c3, c4: c4)
            }
            for _ in 0..<count {
                let item = items[index], row = rows[index]
                index += 1
                let hasNotes = !item.itemNotes.isEmpty
                let rY = curY + 7
                drawServiceIcon(name: iconForService(item.serviceName),
                                rect: CGRect(x: margin, y: rY, width: 11, height: 11),
                                color: accent.withAlphaComponent(0.45))
                drawText(item.serviceName, x: margin + 15, y: rY, width: c1 - 15, font: nameFont, color: ink)
                drawText(item.zoneLabel, x: margin + c1, y: rY, width: c2, font: dataFont, color: inkDark)
                let qtyStr: String
                switch item.unitType {
                case "flat":    qtyStr = "—"
                case "perSqFt": qtyStr = "\(Int(item.quantity)) ft²"
                default:        qtyStr = "\(Int(item.quantity))"
                }
                drawText(qtyStr, x: margin + c1 + c2, y: rY, width: c3,
                         font: dataFont, color: inkMid, alignment: .right)
                drawText(Money.text(item.lineTotal),
                         x: margin + c1 + c2 + c3, y: rY, width: c4 - 4,
                         font: nameFont, color: ink, alignment: .right)
                if hasNotes, curY + row.height > pageBottom {
                    // Taller than a page: the note runs on to the next.
                    let end = drawFlowing(item.itemNotes, x: margin + 15, y: rY + row.noteOffset, width: c1 - 15,
                                          font: noteFont, color: inkMid, pageBottom: pageBottom,
                                          pageTop: pageTop, newPage: newPage)
                    curY = end + 4
                } else {
                    if hasNotes {
                        drawText(item.itemNotes, x: margin + 15, y: rY + row.noteOffset, width: c1 - 15,
                                 font: noteFont, color: inkMid)
                    }
                    curY += row.height
                }
                drawHRule(x: margin, y: curY, width: contentW, weight: 0.5, color: ruleLight)
            }
        }
        return curY
    }

    @discardableResult
    private static func drawServiceTableHeaders(
        contentW: CGFloat, margin: CGFloat, y: CGFloat, accent: UIColor,
        c1: CGFloat, c2: CGFloat, c3: CGFloat, c4: CGFloat
    ) -> CGFloat {
        let hFont = labelFont(8)
        drawText("DESCRIPTION", x: margin,               y: y, width: c1, font: hFont, color: inkMid, kern: 0.5)
        drawText("ZONE",        x: margin + c1,           y: y, width: c2, font: hFont, color: inkMid, kern: 0.5)
        drawText("QTY",         x: margin + c1 + c2,      y: y, width: c3, font: hFont, color: inkMid, kern: 0.5, alignment: .right)
        drawText("AMOUNT",      x: margin + c1 + c2 + c3, y: y, width: c4 - 4, font: hFont, color: inkMid, kern: 0.5, alignment: .right)
        let ruleY = y + 12
        accent.withAlphaComponent(0.65).setStroke()
        let rl = UIBezierPath()
        rl.move(to: CGPoint(x: margin, y: ruleY))
        rl.addLine(to: CGPoint(x: margin + contentW, y: ruleY))
        rl.lineWidth = 1.2; rl.stroke()
        return ruleY + 9
    }

    // MARK: - Totals

    /// The totals block's columns, from the left of the content: the value
    /// column fits "$999,999.99" in the bold total, the label column
    /// "PAID · BALANCE DUE". (At 17%, a total from $10,000 up wrapped once
    /// amounts had thousands separators.)
    static func totalsColumns(contentW: CGFloat) -> (labelX: CGFloat, labelW: CGFloat, valueW: CGFloat) {
        (contentW * 0.50, contentW * 0.28, contentW * 0.22)
    }

    @discardableResult
    private static func drawTotals(
        proposal: Proposal, isInvoice: Bool,
        contentW: CGFloat, margin: CGFloat, y: CGFloat, accent: UIColor
    ) -> CGFloat {
        var curY = y + 10
        let columns = totalsColumns(contentW: contentW)
        let lX = margin + columns.labelX
        let lW = columns.labelW
        let vW = columns.valueW
        let vX = margin + contentW - vW

        if proposal.discountAmount > 0 || proposal.taxRate > 0 {
            subtotalRow("Sub-Total", value: proposal.subtotal, lX: lX, lW: lW, vX: vX, vW: vW, y: curY)
            curY += 17
        }
        if proposal.discountAmount > 0 {
            subtotalRow("Discount", value: proposal.appliedDiscount, lX: lX, lW: lW, vX: vX, vW: vW, y: curY, negate: true)
            curY += 17
        }
        if proposal.taxRate > 0 {
            subtotalRow("Tax (\(Proposal.percentText(proposal.taxRate))%)",
                        value: proposal.taxAmount, lX: lX, lW: lW, vX: vX, vW: vW, y: curY)
            curY += 17
        }

        curY += 6
        drawHRule(x: lX, y: curY, width: lW + vW, weight: 0.75, color: ruleMid)
        curY += 12

        // Void: kept on record, owes nothing; never "TOTAL DUE".
        if isInvoice, proposal.voidedAt != nil {
            subtotalRow("Total", value: proposal.total, lX: lX, lW: lW, vX: vX, vW: vW, y: curY)
            curY += 20
            drawText("VOID", x: lX, y: curY, width: lW + vW,
                     font: labelFont(10), color: UIColor.systemRed, kern: 1.5, alignment: .right)
            curY += 16
            // The reason on lines of its own, wrapped and measured: on one
            // letter-spaced line with "VOID", a long one ran past its space.
            if !proposal.voidNote.isEmpty {
                let font = bodyFont(10)
                drawText(proposal.voidNote, x: lX, y: curY, width: lW + vW, font: font, color: inkMid, alignment: .right)
                curY += textHeight(proposal.voidNote, width: lW + vW, font: font)
            }
            return curY + 12
        }

        // Paid, part paid, owed: the rows from the total down (`closingRows`).
        let rows = closingRows(for: proposal, isInvoice: isInvoice) ?? []
        for row in rows.dropLast() {
            subtotalRow(row.label, value: row.value, lX: lX, lW: lW, vX: vX, vW: vW, y: curY, negate: row.negate)
            curY += 17
        }
        if rows.count > 1 { curY += 3 }
        if let final = rows.last {
            drawText(final.label, x: lX, y: curY, width: lW,
                     font: labelFont(10), color: accent, kern: 1.5, alignment: .right)
            drawText(Money.text(final.value), x: vX, y: curY, width: vW,
                     font: bodyBoldFont(14), color: ink, alignment: .right)
        }
        return curY + 24
    }

    /// One printed row of the totals below the rule.
    struct TotalsRow: Equatable {
        let label: String
        let value: Double
        /// Printed as taken off ("−$20.00").
        var negate = false
    }

    /// The totals block's rows below the rule, the last one the bold figure;
    /// nil for a void invoice (printed as void). Each row less the next
    /// adds up, to the cent:
    /// - owed, nothing in: TOTAL DUE (TOTAL on a proposal);
    /// - with client credit used: Total, Client credit, BALANCE DUE;
    /// - part paid: Total, (Client credit), Paid, BALANCE DUE;
    /// - paid: Total, (Client credit), Paid, PAID · BALANCE DUE (Paid left
    ///   out when credit paid it all).
    /// Tips and credit kept from a payment aren't printed: they aren't the
    /// invoice's money.
    static func closingRows(for proposal: Proposal, isInvoice: Bool) -> [TotalsRow]? {
        guard isInvoice else { return [TotalsRow(label: "TOTAL", value: proposal.total)] }
        if proposal.voidedAt != nil { return nil }
        let credit = proposal.creditApplied
        let paid = proposal.amountPaid
        var rows = [TotalsRow(label: "Total", value: proposal.total)]
        if credit > 0 { rows.append(TotalsRow(label: "Client credit", value: credit, negate: true)) }
        if proposal.invoicePaidAt != nil {
            if paid > 0 || credit <= 0 { rows.append(TotalsRow(label: "Paid", value: paid, negate: true)) }
            rows.append(TotalsRow(label: "PAID · BALANCE DUE", value: proposal.balanceDue))
            return rows
        }
        if paid > 0 { rows.append(TotalsRow(label: "Paid", value: paid, negate: true)) }
        guard rows.count > 1 else { return [TotalsRow(label: "TOTAL DUE", value: proposal.total)] }
        rows.append(TotalsRow(label: "BALANCE DUE", value: proposal.balanceDue))
        return rows
    }

    private static func subtotalRow(
        _ label: String, value: Double,
        lX: CGFloat, lW: CGFloat, vX: CGFloat, vW: CGFloat,
        y: CGFloat, negate: Bool = false
    ) {
        drawText(label, x: lX, y: y, width: lW, font: bodyFont(11), color: inkMid, alignment: .right)
        let valStr = negate
            ? Money.deducted(value)
            : Money.text(value)
        drawText(valStr, x: vX, y: y, width: vW, font: bodyFont(11), color: inkDark, alignment: .right)
    }

    // MARK: - Notes

    /// The notes under their label, measured with the font they're drawn
    /// in, running on to the next page where this one ends: nothing typed is
    /// cut off. (Their height was guessed from the character count, and
    /// anything past 300 pt wasn't drawn.)
    @discardableResult
    private static func drawNotes(
        proposal: Proposal, contentW: CGFloat, margin: CGFloat, y: CGFloat,
        pageBottom: CGFloat, pageTop: CGFloat, newPage: () -> CGFloat
    ) -> CGFloat {
        let font = bodyFont(10.5)
        var y = y
        // Nothing of the note fits under the heading on this page (a first
        // word longer than a line): heading and note start the next page
        // together, so "NOTES" is never left alone at a page's bottom.
        if notesStartNextPage(proposal.notes, y: y, contentW: contentW, font: font,
                              pageBottom: pageBottom, pageTop: pageTop) {
            y = newPage()
        }
        drawText("NOTES", x: margin, y: y, width: contentW,
                 font: labelFont(7.5), color: inkLight, kern: 1.5)
        let end = drawFlowing(proposal.notes, x: margin, y: y + 15, width: contentW, font: font, color: inkDark,
                              pageBottom: pageBottom, pageTop: pageTop, newPage: newPage)
        // One line takes 14 pt, as it always did.
        return end + max(0, 14 - textHeight("A", width: contentW, font: font))
    }

    /// Whether the notes' first piece on this page, under a heading at `y`,
    /// comes back empty (pagePieces): then the heading moves on with them.
    static func notesStartNextPage(_ notes: String, y: CGFloat, contentW: CGFloat, font: UIFont,
                                   pageBottom: CGFloat, pageTop: CGFloat) -> Bool {
        let pieces = pagePieces(notes, width: contentW, font: font,
                                firstSpace: pageBottom - (y + 15), pageSpace: pageBottom - pageTop)
        return pieces.count > 1 && (pieces.first ?? "").isEmpty
    }

    // MARK: - Disclaimer

    @discardableResult
    private static func drawDisclaimer(
        proposal: Proposal, contentW: CGFloat, margin: CGFloat, y: CGFloat,
        pageBottom: CGFloat, pageTop: CGFloat, newPage: () -> CGFloat
    ) -> CGFloat {
        drawHRule(x: margin, y: y, width: contentW, weight: 0.5, color: ruleLight)
        let font = italicFont(9)
        let end = drawFlowing(proposal.disclaimer, x: margin, y: y + 10, width: contentW, font: font, color: inkLight,
                              pageBottom: pageBottom, pageTop: pageTop, newPage: newPage)
        // One line: 26 pt from the rule, as it always was.
        return end + max(0, 16 - textHeight("A", width: contentW, font: font))
    }

    // MARK: - Payment Section

    /// Payment Options: each method measured (a long link wraps), and the
    /// QR code beside them. Returns the section's bottom. The caller moves
    /// the section to a new page when it doesn't fit; a list longer than a
    /// page carries on to the next (`newPage`).
    ///
    /// Each link method's line is a real link in the PDF (`ctx`), opening
    /// its address with "https://" added (PayLink.url(from:)); the QR code
    /// is the pay link (PayLink), the same one an emailed or texted invoice
    /// carries. It printed the link as typed, with no scheme, and nothing
    /// was tappable.
    @discardableResult
    private static func drawPaymentSection(
        methods: [PaymentMethod], mailTo: String, contentW: CGFloat, margin: CGFloat,
        y: CGFloat, accent: UIColor, pageBottom: CGFloat, newPage: () -> CGFloat,
        ctx: UIGraphicsPDFRendererContext?
    ) -> CGFloat {
        drawHRule(x: margin, y: y, width: contentW, weight: 0.75, color: ruleLight)
        var curY = y + 14
        drawText("PAYMENT OPTIONS", x: margin, y: curY, width: contentW,
                 font: labelFont(8), color: accent, kern: 2)
        curY += 15

        let qrSize: CGFloat = 72
        let payLink = PayLink.url(in: methods)
        let listW = payLink != nil ? contentW - qrSize - 20 : contentW
        let font = bodyFont(10.5)

        for method in methods {
            let (text, color) = paymentLine(method)
            let lineH = 17 + extraLines(text, width: listW, font: font)
            if curY + lineH > pageBottom { curY = newPage() }
            drawText(text, x: margin, y: curY, width: listW, font: font, color: color)
            if !measuring, method.isURLBased, let url = PayLink.url(from: method.value) {
                ctx?.setURL(url, for: CGRect(x: margin, y: curY, width: listW, height: lineH))
            }
            curY += lineH
            // Where to send the check.
            if method.isCheck && !mailTo.isEmpty {
                if curY + 17 > pageBottom { curY = newPage() }
                // One line, cut short if it can't fit: wrapped, its second
                // line was drawn over the next payment method.
                drawText("Mail to: \(mailTo)", x: margin, y: curY, width: listW, font: font, color: inkDark,
                         singleLine: true)
                curY += 17
            }
        }

        var bottom = curY
        if payLink != nil, let qrImg = paymentQRCode(for: methods, size: qrSize) {
            if !measuring {
                qrImg.draw(in: CGRect(x: margin + listW + 20, y: y + 28, width: qrSize, height: qrSize))
            }
            let captionY = y + 28 + qrSize + 3
            drawText("Scan to pay", x: margin + listW + 20, y: captionY, width: qrSize,
                     font: italicFont(7), color: inkLight, alignment: .center)
            bottom = max(bottom, captionY + textHeight("Scan to pay", width: qrSize, font: italicFont(7)))
        }
        return bottom
    }

    private static func paymentLine(_ method: PaymentMethod) -> (String, UIColor) {
        if method.isCash  { return ("Cash accepted", inkMid) }
        if method.isCheck { return ("Make check payable to: \(method.value)", inkDark) }
        let text = method.value.isEmpty ? method.label : "\(method.label): \(method.value)"
        return (text, method.isURLBased ? UIColor.systemBlue : inkDark)
    }

    // MARK: - Footer

    private static func drawFooter(
        profile: BusinessProfile?, pageW: CGFloat, pageH: CGFloat,
        margin: CGFloat, contentW: CGFloat
    ) {
        let footerY = pageH - margin - 14
        drawHRule(x: margin, y: footerY - 10, width: contentW, weight: 0.5, color: ruleLight)
        drawText(footerText(companyName: profile?.companyName, madeWithPlowR: madeWithPlowR),
                 x: margin, y: footerY, width: contentW, font: bodyFont(8), color: inkLight, alignment: .center)
    }

    // MARK: - Color Helpers

    /// The business's document colour: its accent, or near-black when its
    /// PDFs are set to black and white. Every PDF PlowR makes uses it.
    static func accent(for profile: BusinessProfile?) -> UIColor {
        (profile?.colorPDFs ?? true)
            ? (accentUIColor(from: profile?.accentColorHex) ?? defaultAccent)
            : UIColor(white: 0.08, alpha: 1)
    }

    private static func accentUIColor(from hex: String?) -> UIColor? {
        guard let hex, hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return UIColor(
            red:   CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >>  8) & 0xFF) / 255,
            blue:  CGFloat( value        & 0xFF) / 255,
            alpha: 1
        )
    }

    // MARK: - Service Icons

    private static func iconForService(_ name: String) -> String {
        ServiceIcon.symbol(for: name)
    }

    private static func drawServiceIcon(name: String, rect: CGRect, color: UIColor) {
        let cfg = UIImage.SymbolConfiguration(pointSize: rect.width, weight: .medium)
        guard let img = UIImage(systemName: name, withConfiguration: cfg)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        img.draw(in: rect)
    }

    // MARK: - QR Code

    /// What an invoice's QR code encodes: the pay link with its scheme, so
    /// a phone's camera opens it as a web page.
    static func qrPayload(for payLink: URL) -> String { payLink.absoluteString }

    /// The QR code Payment Options draws for `methods`: the pay link's, or
    /// nil with none.
    static func paymentQRCode(for methods: [PaymentMethod], size: CGFloat) -> UIImage? {
        guard let payLink = PayLink.url(in: methods) else { return nil }
        return makeQRCode(from: qrPayload(for: payLink), size: size)
    }

    private static func makeQRCode(from string: String, size: CGFloat) -> UIImage? {
        QRCode.image(for: string, size: size)
    }

    // MARK: - Season Report

    /// The Season Report for `period` (SeasonReport works out the figures).
    static func generateSeasonReport(
        clients: [Client],
        proposals: [Proposal],
        records: [ServiceRecord],
        period: SeasonReport.Period,
        profile: BusinessProfile?,
        reportDate: Date = Date(),
        madeWithPlowR: Bool
    ) -> Data {
        let interval = period.interval(now: reportDate)
        let figures = SeasonReport.figures(clients: clients, proposals: proposals, records: records, period: interval)
        return $madeWithPlowR.withValue(madeWithPlowR) {
            renderSeasonReport(figures, title: periodTitle(period, interval), profile: profile, reportDate: reportDate)
        }
    }

    /// "This Year: Jan 1 – Oct 10, 2026"; all time has no dates.
    private static func periodTitle(_ period: SeasonReport.Period, _ interval: DateInterval) -> String {
        guard period != .allTime else { return period.title }
        let end = interval.end.addingTimeInterval(-1)                      // the end isn't in it
        let range = (interval.start..<max(end, interval.start)).formatted(.interval.month(.abbreviated).day().year())
        return "\(period.title): \(range)"
    }

    private static func renderSeasonReport(
        _ figures: SeasonReport.Figures,
        title: String,
        profile: BusinessProfile?,
        reportDate: Date
    ) -> Data {
        let pageW:  CGFloat = 612
        let pageH:  CGFloat = 792
        let margin: CGFloat = 54
        let contentW = pageW - margin * 2
        let accent = Self.accent(for: profile)

        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: pageW, height: pageH))
        return renderer.pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = margin

            accent.withAlphaComponent(0.9).setFill()
            UIBezierPath(rect: CGRect(x: 0, y: 0, width: pageW, height: 5)).fill()

            y = drawSeasonHeader(profile: profile, reportDate: reportDate, period: title,
                                 contentW: contentW, margin: margin, y: y, accent: accent)
            y += 16
            drawHRule(x: margin, y: y, width: contentW, weight: 0.75, color: ruleLight)
            y += 22

            y = drawSeasonMetrics(figures, contentW: contentW, margin: margin, y: y, accent: accent)
            y += 20
            drawHRule(x: margin, y: y, width: contentW, weight: 0.5, color: ruleLight)
            y += 20

            if !figures.months.isEmpty {
                y = drawSeasonMonthly(figures.months, contentW: contentW, margin: margin, y: y, accent: accent,
                                      ctx: ctx, profile: profile, pageW: pageW, pageH: pageH)
                // The separator only where there's room above the footer; the
                // client table starts a new page otherwise.
                if y + 20 <= pageH - margin - 30 {
                    y += 20
                    drawHRule(x: margin, y: y, width: contentW, weight: 0.5, color: ruleLight)
                }
                y += 20
            }

            drawSeasonClientTable(
                figures.clients,
                contentW: contentW, margin: margin, y: y, accent: accent,
                ctx: ctx, profile: profile, pageW: pageW, pageH: pageH
            )

            drawFooter(profile: profile, pageW: pageW, pageH: pageH, margin: margin, contentW: contentW)
        }
    }

    @discardableResult
    private static func drawSeasonHeader(
        profile: BusinessProfile?,
        reportDate: Date, period: String,
        contentW: CGFloat, margin: CGFloat, y: CGFloat, accent: UIColor
    ) -> CGFloat {
        let rightW: CGFloat = 190
        let leftW   = contentW - rightW - 14
        let dateFmt = DateFormatter(); dateFmt.dateStyle = .medium

        drawText("SEASON REPORT", x: margin + leftW + 14, y: y, width: rightW,
                 font: displayFont(17), color: accent, kern: 2.0, alignment: .right, singleLine: true)
        drawText(period, x: margin + leftW + 14, y: y + 26, width: rightW,
                 font: bodyFont(9.5), color: inkMid, alignment: .right, singleLine: true)
        drawText("Generated: \(dateFmt.string(from: reportDate))",
                 x: margin + leftW + 14, y: y + 40, width: rightW,
                 font: bodyFont(9), color: inkLight, alignment: .right, singleLine: true)

        var leftY: CGFloat = y
        var logoOffset: CGFloat = 0
        if let logoData = profile?.logoData, let logo = PhotoSize.pdfLogo(logoData, fitting: CGSize(width: 68, height: 44)) {
            let logoH: CGFloat = 44
            let scale  = min(logoH / logo.size.height, 68.0 / logo.size.width)
            let lW = logo.size.width * scale, lH = logo.size.height * scale
            logo.draw(in: CGRect(x: margin, y: leftY, width: lW, height: lH))
            logoOffset = lW + 12
        }
        let name = profile.flatMap { $0.companyName.isEmpty ? nil : $0.companyName } ?? "Service Provider"
        drawText(name, x: margin + logoOffset, y: leftY, width: leftW - logoOffset,
                 font: headingFont(15), color: ink, singleLine: true)
        leftY += 20
        let contacts = [profile?.phone, profile?.email].compactMap { $0 }.filter { !$0.isEmpty }
        if !contacts.isEmpty {
            drawText(contacts.joined(separator: "   ·   "),
                     x: margin + logoOffset, y: leftY, width: leftW - logoOffset,
                     font: bodyFont(9.5), color: inkLight, singleLine: true)
            leftY += 14
        }
        return max(leftY, y + 54)
    }

    @discardableResult
    private static func drawSeasonMetrics(
        _ figures: SeasonReport.Figures,
        contentW: CGFloat, margin: CGFloat, y: CGFloat, accent: UIColor
    ) -> CGFloat {
        let colW = contentW / 4
        let metrics: [(String, String, UIColor)] = [
            ("CLIENTS",   "\(figures.clientCount)", accent),
            ("VISITS",    "\(figures.visits)",      accent),
            ("COLLECTED", Money.text(figures.collected), UIColor.systemGreen),
            // Owed today, whatever the period: it isn't a figure of the past.
            ("OWED NOW",  Money.text(figures.owedNow), figures.owedNow > 0 ? UIColor.systemRed : inkMid),
        ]
        for (i, (label, value, color)) in metrics.enumerated() {
            let x = margin + CGFloat(i) * colW
            drawText(label, x: x, y: y, width: colW - 4,
                     font: labelFont(7.5), color: inkLight, kern: 1.2)
            drawText(value, x: x, y: y + 14, width: colW - 4,
                     font: bodyBoldFont(16), color: color, singleLine: true)
        }
        var bottom = y + 14 + 26
        // Tips came in with payments and are in Collected; said apart.
        if figures.tips > 0 {
            drawText("Tips: \(Money.text(figures.tips)) of what was collected",
                     x: margin, y: bottom + 4, width: contentW, font: bodyFont(10), color: inkMid)
            bottom += 18
        }
        if figures.minutes > 0 {
            let t = ServiceLog.totalTimeText(minutes: figures.minutes)
            drawText(t, x: margin, y: bottom + 4, width: contentW, font: bodyFont(10), color: inkMid)
            bottom += 18
        }
        return bottom
    }

    @discardableResult
    private static func drawSeasonMonthly(
        _ months: [SeasonReport.Month],
        contentW: CGFloat, margin: CGFloat, y: CGFloat, accent: UIColor,
        ctx: UIGraphicsPDFRendererContext, profile: BusinessProfile?, pageW: CGFloat, pageH: CGFloat
    ) -> CGFloat {
        let pageBottom = pageH - margin - 30
        // The heading and a row or two, or a new page: never a heading alone.
        var curY = startsOnPage(needing: 80, y: y, margin: margin, pageBottom: pageBottom,
                                ctx: ctx, profile: profile, pageW: pageW, pageH: pageH, contentW: contentW)
        drawText("COLLECTED BY MONTH", x: margin, y: curY, width: contentW,
                 font: labelFont(8.5), color: accent, kern: 2)
        curY += 16

        let c1: CGFloat = contentW * 0.5
        let c2 = contentW - c1
        drawText("MONTH",     x: margin,      y: curY, width: c1,
                 font: labelFont(8), color: inkMid, kern: 0.4)
        drawText("COLLECTED", x: margin + c1, y: curY, width: c2,
                 font: labelFont(8), color: inkMid, kern: 0.4, alignment: .right)
        curY += 12
        accent.withAlphaComponent(0.55).setStroke()
        let rl = UIBezierPath()
        rl.move(to: CGPoint(x: margin, y: curY))
        rl.addLine(to: CGPoint(x: margin + contentW, y: curY))
        rl.lineWidth = 1.0; rl.stroke()
        curY += 8

        for month in months {
            if curY + 19 > pageBottom {
                drawFooter(profile: profile, pageW: pageW, pageH: pageH, margin: margin, contentW: contentW)
                ctx.beginPage()
                curY = margin
            }
            drawText(month.start.formatted(.dateTime.month(.abbreviated).year()),
                     x: margin, y: curY, width: c1, font: bodyFont(10.5), color: ink)
            drawText(Money.text(month.received), x: margin + c1, y: curY, width: c2, font: bodyFont(10.5),
                     color: UIColor.systemGreen, alignment: .right)
            curY += 17
            drawHRule(x: margin, y: curY, width: contentW, weight: 0.4, color: ruleLight)
            curY += 2
        }
        return curY
    }

    @discardableResult
    private static func drawSeasonClientTable(
        _ rows: [SeasonReport.ClientRow],
        contentW: CGFloat, margin: CGFloat, y: CGFloat,
        accent: UIColor, ctx: UIGraphicsPDFRendererContext,
        profile: BusinessProfile?, pageW: CGFloat, pageH: CGFloat
    ) -> CGFloat {
        guard !rows.isEmpty else { return y }
        let pageBottom = pageH - margin - 30
        var curY = startsOnPage(needing: 80, y: y, margin: margin, pageBottom: pageBottom,
                                ctx: ctx, profile: profile, pageW: pageW, pageH: pageH, contentW: contentW)

        drawText("CLIENT BREAKDOWN", x: margin, y: curY, width: contentW,
                 font: labelFont(8.5), color: accent, kern: 2)
        curY += 16

        let c1: CGFloat = contentW * 0.40
        let c2: CGFloat = contentW * 0.13
        let c3: CGFloat = contentW * 0.22
        let c4 = contentW - c1 - c2 - c3
        drawText("CLIENT",       x: margin,                y: curY, width: c1,
                 font: labelFont(8), color: inkMid, kern: 0.4)
        drawText("VISITS",       x: margin + c1,           y: curY, width: c2,
                 font: labelFont(8), color: inkMid, kern: 0.4, alignment: .right)
        drawText("COLLECTED",    x: margin + c1 + c2,      y: curY, width: c3,
                 font: labelFont(8), color: inkMid, kern: 0.4, alignment: .right)
        drawText("LAST SERVICE", x: margin + c1 + c2 + c3, y: curY, width: c4,
                 font: labelFont(8), color: inkMid, kern: 0.4, alignment: .right)
        curY += 12
        accent.withAlphaComponent(0.55).setStroke()
        let rl2 = UIBezierPath()
        rl2.move(to: CGPoint(x: margin, y: curY))
        rl2.addLine(to: CGPoint(x: margin + contentW, y: curY))
        rl2.lineWidth = 1.0; rl2.stroke()
        curY += 8

        let dateFmt = DateFormatter(); dateFmt.dateStyle = .medium
        for row in rows {
            if curY + 22 > pageBottom {
                drawFooter(profile: profile, pageW: pageW, pageH: pageH, margin: margin, contentW: contentW)
                ctx.beginPage()
                curY = margin
            }
            let lastStr = row.lastService.map { dateFmt.string(from: $0) } ?? "—"
            let collStr = row.collected > 0 ? Money.text(row.collected) : "—"
            drawText(row.name, x: margin, y: curY, width: c1,
                     font: bodyFont(10.5), color: ink, singleLine: true)
            drawText("\(row.visits)", x: margin + c1, y: curY, width: c2,
                     font: bodyFont(10.5), color: inkDark, alignment: .right, singleLine: true)
            drawText(collStr, x: margin + c1 + c2, y: curY, width: c3,
                     font: bodyFont(10.5), color: row.collected > 0 ? UIColor.systemGreen : inkMid,
                     alignment: .right, singleLine: true)
            drawText(lastStr, x: margin + c1 + c2 + c3, y: curY, width: c4,
                     font: bodyFont(10.5), color: inkLight, alignment: .right, singleLine: true)
            curY += 20
            drawHRule(x: margin, y: curY, width: contentW, weight: 0.4, color: ruleLight)
            curY += 2
        }
        return curY
    }

    /// `y`, or the top of a new page when `needing` points don't fit above
    /// `pageBottom` (the page so far gets its footer).
    private static func startsOnPage(needing: CGFloat, y: CGFloat, margin: CGFloat, pageBottom: CGFloat,
                                     ctx: UIGraphicsPDFRendererContext, profile: BusinessProfile?,
                                     pageW: CGFloat, pageH: CGFloat, contentW: CGFloat) -> CGFloat {
        guard y + needing > pageBottom else { return y }
        drawFooter(profile: profile, pageW: pageW, pageH: pageH, margin: margin, contentW: contentW)
        ctx.beginPage()
        return margin
    }

    // MARK: - Primitives

    private static func drawHRule(x: CGFloat, y: CGFloat, width: CGFloat, weight: CGFloat, color: UIColor) {
        guard !measuring else { return }
        color.setStroke()
        let p = UIBezierPath()
        p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x + width, y: y))
        p.lineWidth = weight; p.stroke()
    }

    /// The height `text` takes wrapped to `width` (as drawText draws it).
    static func textHeight(_ text: String, width: CGFloat, font: UIFont) -> CGFloat {
        let box = NSAttributedString(string: text, attributes: [.font: font])
            .boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return ceil(box.height)
    }

    /// How much taller than one line `text` is, wrapped to `width`: 0 for a
    /// line, so what fit on one line is laid out as it always was.
    static func extraLines(_ text: String, width: CGFloat, font: UIFont) -> CGFloat {
        max(0, textHeight(text, width: width, font: font) - textHeight("A", width: width, font: font))
    }

    /// While set, the drawing helpers draw nothing: a block is laid out
    /// once to measure it, by the same code that draws it.
    @TaskLocal private static var measuring = false

    /// The height `layout` (which returns its bottom, laid out from y 0)
    /// takes, with nothing drawn.
    private static func measured(_ layout: () -> CGFloat) -> CGFloat {
        $measuring.withValue(true) { layout() }
    }

    /// `text` split into what goes on each page: the first piece fits in
    /// `firstSpace`, each one after in `pageSpace`. Breaks fall between
    /// words (between lines where they can), and every word is in a piece.
    static func pagePieces(_ text: String, width: CGFloat, font: UIFont,
                           firstSpace: CGFloat, pageSpace: CGFloat) -> [String] {
        var pieces: [String] = []
        var current: [String] = []
        var space = firstSpace
        func fits(_ lines: [String]) -> Bool {
            textHeight(lines.joined(separator: "\n"), width: width, font: font) <= space
        }
        func endPage() {
            pieces.append(current.joined(separator: "\n"))
            current = []
            space = pageSpace
        }
        for paragraph in text.components(separatedBy: "\n") {
            var words = paragraph.split(separator: " ", omittingEmptySubsequences: false).map { String($0) }
            while !words.isEmpty {
                if fits(current + [words.joined(separator: " ")]) {
                    current.append(words.joined(separator: " "))
                    break
                }
                // The most words that fit what's left of the page.
                var low = 0, high = words.count - 1
                while low < high {
                    let mid = (low + high + 1) / 2
                    if fits(current + [words[..<mid].joined(separator: " ")]) { low = mid } else { high = mid - 1 }
                }
                if low == 0 {
                    guard current.isEmpty else { endPage(); continue }
                    // Nothing placed yet, on a part of a page: start on the
                    // next page rather than print over the footer.
                    if pieces.isEmpty && firstSpace < pageSpace { endPage(); continue }
                    low = 1     // not even a word fits a whole page: it goes anyway
                }
                current.append(words[..<low].joined(separator: " "))
                words.removeFirst(low)
                if !words.isEmpty { endPage() }
            }
        }
        if !current.isEmpty || pieces.isEmpty { pieces.append(current.joined(separator: "\n")) }
        return pieces
    }

    /// Draws `text` from `y`, carrying on at `pageTop` of a new page
    /// (`newPage`) where this one ends at `pageBottom`. Returns the bottom of
    /// what was drawn.
    private static func drawFlowing(
        _ text: String, x: CGFloat, y: CGFloat, width: CGFloat, font: UIFont, color: UIColor,
        pageBottom: CGFloat, pageTop: CGFloat, newPage: () -> CGFloat
    ) -> CGFloat {
        let pieces = pagePieces(text, width: width, font: font,
                                firstSpace: pageBottom - y, pageSpace: pageBottom - pageTop)
        var curY = y
        for (index, piece) in pieces.enumerated() {
            if index > 0 { curY = newPage() }
            drawText(piece, x: x, y: curY, width: width, font: font, color: color)
            curY += textHeight(piece, width: width, font: font)
        }
        return curY
    }

    private static func drawText(
        _ text: String, x: CGFloat, y: CGFloat, width: CGFloat,
        font: UIFont, color: UIColor,
        kern: CGFloat = 0, alignment: NSTextAlignment = .left,
        singleLine: Bool = false
    ) {
        guard !measuring else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        if singleLine { para.lineBreakMode = .byTruncatingTail }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: para
        ]
        if kern != 0 { attrs[.kern] = kern }
        // Wrapped text is measured by its callers, never cut off here (it
        // used to stop at 300 pt).
        let height: CGFloat = singleLine ? ceil(font.lineHeight) + 4 : 10_000
        NSAttributedString(string: text, attributes: attrs)
            .draw(in: CGRect(x: x, y: y, width: width, height: height))
    }
}
