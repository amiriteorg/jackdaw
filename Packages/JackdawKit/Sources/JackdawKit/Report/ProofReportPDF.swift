import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Draws a `ProofReport` as a PDF, entirely on the device: a cover with the summary and the
/// steps to check the files independently, then one entry per item with its thumbnail, its
/// state as checked, its SHA-256 and a QR code holding that hash.
///
/// On iOS the pages come from `UIGraphicsPDFRenderer`; elsewhere (the package's tests on
/// macOS) from a Core Graphics PDF context. The drawing is the same Core Graphics and Core
/// Text code on both, in top-left coordinates.
public enum ProofReportPDF {
    public static let a4 = CGSize(width: 595, height: 842)
    public static let letter = CGSize(width: 612, height: 792)

    static let margin: CGFloat = 48
    static let headerHeight: CGFloat = 28
    static let footerHeight: CGFloat = 28
    static let entryHeight: CGFloat = 168
    static let thumbSide: CGFloat = 96
    static let qrSide: CGFloat = 84

    /// Entries that fit on one page after the cover.
    static func entriesPerPage(pageSize: CGSize) -> Int {
        max(1, Int((pageSize.height - 2 * margin - headerHeight - footerHeight) / entryHeight))
    }

    /// Pages the report takes: the cover, then the entries.
    public static func pageCount(entries: Int, pageSize: CGSize = a4) -> Int {
        1 + (entries + entriesPerPage(pageSize: pageSize) - 1) / entriesPerPage(pageSize: pageSize)
    }

    /// The report as PDF data. `thumbnails` are keyed by item id; an item without one (audio,
    /// or a file that couldn't be read) gets a drawn glyph. Times are shown in `timeZone`.
    public static func render(_ report: ProofReport, thumbnails: [UUID: CGImage] = [:], pageSize: CGSize = a4,
                              timeZone: TimeZone = .current) -> Data {
        let drawer = Drawer(report: report, thumbnails: thumbnails, page: pageSize, timeZone: timeZone)
        let info: [String: Any] = [
            kCGPDFContextTitle as String: "Jackdaw proof report",
            kCGPDFContextCreator as String: "Jackdaw \(report.appVersion)",
        ]
        let bounds = CGRect(origin: .zero, size: pageSize)
        #if canImport(UIKit)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = info
        return UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { context in
            drawer.drawAll { context.beginPage(); return context.cgContext }
        }
        #else
        let data = NSMutableData()
        var box = bounds
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return Data() }
        var open = false
        drawer.drawAll {
            if open { context.endPDFPage() }
            context.beginPDFPage(nil)
            open = true
            // Top-left origin, as UIKit's PDF renderer gives.
            context.translateBy(x: 0, y: pageSize.height)
            context.scaleBy(x: 1, y: -1)
            return context
        }
        if open { context.endPDFPage() }
        context.closePDF()
        return data as Data
        #endif
    }

    /// A QR code of `text`, one module per `scale` pixels, drawn by Core Image on the device.
    public static func qrCode(_ text: String, scale: CGFloat = 8) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(scaled, from: scaled.extent)
    }

    // MARK: - Drawing

    struct Drawer {
        let report: ProofReport
        let thumbnails: [UUID: CGImage]
        let page: CGSize
        let timeZone: TimeZone

        var contentWidth: CGFloat { page.width - 2 * margin }
        var pages: Int { ProofReportPDF.pageCount(entries: report.entries.count, pageSize: page) }

        /// `nextPage` starts a page and hands back its context, top-left origin.
        func drawAll(nextPage: () -> CGContext) {
            let cover = nextPage()
            drawCover(cover)
            footer(cover, page: 1)
            let perPage = entriesPerPage(pageSize: page)
            for (index, start) in stride(from: 0, to: report.entries.count, by: perPage).enumerated() {
                let context = nextPage()
                header(context)
                var y = margin + headerHeight
                for entry in report.entries[start..<min(start + perPage, report.entries.count)] {
                    drawEntry(entry, in: context, at: y)
                    y += entryHeight
                }
                footer(context, page: index + 2)
            }
        }

        // MARK: Cover

        func drawCover(_ c: CGContext) {
            var y = margin
            y += text("Proof report", font: Fonts.bold(22), at: CGPoint(x: margin, y: y), width: contentWidth, in: c) + 4
            y += text(report.scope, font: Fonts.regular(13), color: Ink.secondary, at: CGPoint(x: margin, y: y), width: contentWidth, in: c) + 2
            y += text("Made with Jackdaw \(report.appVersion) on \(format(report.generatedAt)).", font: Fonts.regular(10),
                      color: Ink.secondary, at: CGPoint(x: margin, y: y), width: contentWidth, in: c) + 16

            let s = report.summary
            var kinds: [String] = []
            if s.photos > 0 { kinds.append(plural(s.photos, "photo")) }
            if s.videos > 0 { kinds.append(plural(s.videos, "video")) }
            if s.recordings > 0 { kinds.append(plural(s.recordings, "recording")) }
            if s.copies > 0 { kinds.append(plural(s.copies, "copy", "copies")) }
            var rows: [(String, NSAttributedString)] = [
                ("Items", plain("\(s.count)" + (kinds.isEmpty ? "" : " (" + kinds.joined(separator: ", ") + ")"))),
                ("Time span", plain(span(s))),
            ]
            let keys: NSAttributedString
            if s.keyFingerprints.isEmpty {
                keys = plain("None: no signature could be verified")
            } else {
                // Each key on two fixed lines of four groups, so it never wraps mid-group.
                let shown = s.keyFingerprints.prefix(4).map { key in
                    let groups = grouped(key).split(separator: " ")
                    return groups.prefix(4).joined(separator: " ") + "\n" + groups.dropFirst(4).joined(separator: " ")
                }.joined(separator: "\n")
                    + (s.keyFingerprints.count > 4 ? "\n+\(s.keyFingerprints.count - 4) more" : "")
                keys = NSAttributedString(string: shown, attributes: attributes(Fonts.mono(8.5), Ink.primary))
            }
            rows.append((s.keyFingerprints.count > 1 ? "Signing keys (SHA-256)" : "Signing key (SHA-256)", keys))
            let states = NSMutableAttributedString()
            func state(_ count: Int, _ label: String, _ color: CGColor) {
                if states.length > 0 { states.append(plain("   ")) }
                states.append(NSAttributedString(string: "\(count) \(label)", attributes: attributes(Fonts.bold(10.5), count > 0 ? color : Ink.secondary)))
            }
            state(s.intact, "intact", Ink.intact)
            state(s.altered, "altered", Ink.altered)
            state(s.unchecked, "can't be checked", Ink.attention)
            if s.changedBeforeSigning > 0 { state(s.changedBeforeSigning, "changed before signing", Ink.attention) }
            rows.append(("Checked now", states))
            y = table(rows, at: y, in: c) + 18

            y += text(ProofReport.disclaimer, font: Fonts.regular(10), color: Ink.primary, at: CGPoint(x: margin, y: y),
                      width: contentWidth, in: c) + 16
            y += text("To check the files yourself", font: Fonts.bold(12), at: CGPoint(x: margin, y: y), width: contentWidth, in: c) + 6
            for (index, step) in ProofReport.verificationSteps.enumerated() {
                _ = text("\(index + 1).", font: Fonts.bold(10), at: CGPoint(x: margin, y: y), width: 18, in: c)
                y += text(step, font: Fonts.regular(10), at: CGPoint(x: margin + 18, y: y), width: contentWidth - 18, in: c) + 7
            }
            y += 6
            _ = text("Jackdaw made no request to any of these services: the steps are for the reader to take. The report states only what the checks above established; a state that couldn't be established is said so.",
                     font: Fonts.regular(9), color: Ink.secondary, at: CGPoint(x: margin, y: y), width: contentWidth, in: c)
        }

        /// Keys left, values right, hairlines between.
        func table(_ rows: [(String, NSAttributedString)], at top: CGFloat, in c: CGContext) -> CGFloat {
            var y = top
            let keyWidth: CGFloat = 150
            for (index, row) in rows.enumerated() {
                let keyHeight = text(row.0, font: Fonts.regular(10.5), color: Ink.secondary, at: CGPoint(x: margin, y: y + 6), width: keyWidth, in: c)
                let valueHeight = draw(row.1, at: CGPoint(x: margin + keyWidth, y: y + 6), width: contentWidth - keyWidth, in: c)
                y += max(keyHeight, valueHeight) + 12
                if index < rows.count - 1 { hairline(y, in: c) }
            }
            return y
        }

        // MARK: Entries

        func drawEntry(_ e: ProofReport.Entry, in c: CGContext, at top: CGFloat) {
            let y = top + 12
            // Thumbnail, or a glyph for audio and unreadable files.
            let thumb = CGRect(x: margin, y: y, width: thumbSide, height: thumbSide)
            c.saveGState()
            c.addPath(CGPath(roundedRect: thumb, cornerWidth: 6, cornerHeight: 6, transform: nil))
            c.clip()
            c.setFillColor(Ink.panel)
            c.fill(thumb)
            if let image = thumbnails[e.id] {
                drawImage(image, filling: thumb, in: c)
                if e.kind == .video { playGlyph(in: thumb, c) }
            } else if e.kind == .audio {
                waveformGlyph(in: thumb, c)
            }
            c.restoreGState()

            // QR code of the SHA-256, crisp at any zoom.
            if let qr = qrCode(e.sha256) {
                c.saveGState()
                c.interpolationQuality = .none
                drawImage(qr, filling: CGRect(x: page.width - margin - qrSide, y: y, width: qrSide, height: qrSide), in: c)
                c.restoreGState()
            }
            _ = text("SHA-256 in QR", font: Fonts.regular(7), color: Ink.secondary,
                     at: CGPoint(x: page.width - margin - qrSide, y: y + qrSide + 2), width: qrSide, in: c, centered: true)

            let x = margin + thumbSide + 14
            let width = contentWidth - thumbSide - 14 - qrSide - 12
            let body = NSMutableAttributedString()
            body.append(NSAttributedString(string: e.title, attributes: attributes(Fonts.bold(11.5), Ink.primary)))
            body.append(NSAttributedString(string: "   " + kindLabel(e), attributes: attributes(Fonts.regular(9), e.isCopy ? Ink.attention : Ink.secondary)))
            body.append(line(""))
            body.append(NSAttributedString(string: e.verdict.label, attributes: attributes(Fonts.bold(10), color(e.verdict))))
            body.append(NSAttributedString(string: "  " + stateNote(e.verdict), attributes: attributes(Fonts.regular(8.5), Ink.secondary)))
            for (key, value) in facts(e) {
                body.append(line(""))
                if !key.isEmpty { body.append(NSAttributedString(string: key + "  ", attributes: attributes(Fonts.regular(8.5), Ink.secondary))) }
                body.append(NSAttributedString(string: value, attributes: attributes(Fonts.regular(8.5), Ink.primary)))
            }
            frame(body, in: CGRect(x: x, y: y, width: width, height: thumbSide + 26), c)

            // The hash in full, in two fixed halves, under the row.
            let hashY = y + thumbSide + 30
            _ = text("SHA-256", font: Fonts.regular(8), color: Ink.secondary, at: CGPoint(x: margin, y: hashY), width: 60, in: c)
            _ = text(grouped(e.sha256), font: Fonts.mono(8), at: CGPoint(x: margin + 52, y: hashY), width: contentWidth - 52, in: c)
            hairline(top + entryHeight - 1, in: c)
        }

        func facts(_ e: ProofReport.Entry) -> [(String, String)] {
            var rows: [(String, String)] = []
            rows.append((e.isCopy ? "Made" : "Captured", format(e.time) + (e.timeIsSigned ? " (signed)" : " (library record, not confirmed by a signature)")))
            if let camera = e.camera { rows.append(("Lens", camera + " (signed)")) }
            switch e.location {
            case .signed(let lat, let lon, let acc): rows.append(("Location", coordinates(lat, lon, acc) + " (signed)"))
            case .recordedOnly(let lat, let lon, let acc): rows.append(("Location", coordinates(lat, lon, acc) + " (library record, not confirmed)"))
            case .notRecorded: rows.append(("Location", "not recorded"))
            case .notCarriedOver: rows.append(("Location", "not carried over to copies"))
            }
            switch e.timestamp {
            case .verified(let time): rows.append(("Timestamp", "trusted, \(time), read from the file"))
            case .recordedNotConfirmed: rows.append(("Timestamp", "recorded, but not confirmed from the file"))
            case .none: rows.append(("Timestamp", "none; the time is the phone's clock"))
            }
            var extra = ["Markers \(e.markers)", "Notes " + (e.hasNotes ? "written (not signed, not shown)" : "none")]
            if let duration = e.duration { extra.insert("Length " + length(duration), at: 0) }
            rows.append(("", extra.joined(separator: " · ")))
            if let source = e.copyOf {
                rows.append(("Copy of", source.prefix(16).uppercased() + "…" + (e.edit.map { ", \($0)" } ?? "")))
            } else if let sequence = e.sequence {
                rows.append(("Sequence", "#\(sequence)"))
            }
            return rows
        }

        func stateNote(_ verdict: IntegrityVerdict) -> String {
            switch verdict {
            case .intact: "hash matches, signature valid"
            case .altered: "the file or its signature doesn't match"
            case .unchecked(let reason): reason
            case .changedBeforeSigning: "signature valid; changed before it was signed"
            }
        }

        func kindLabel(_ e: ProofReport.Entry) -> String {
            let format: String = switch e.mimeType {
            case MediaFormat.dng.mimeType: "DNG RAW"
            case MediaFormat.jpeg.mimeType: "JPEG"
            case MediaFormat.quickTime.mimeType: "MOV"
            case MediaFormat.wav.mimeType: "WAV"
            default: e.mimeType
            }
            return "\(e.kind.rawValue.capitalized) · \(format)" + (e.isCopy ? " · COPY" : "")
        }

        // MARK: Page furniture

        func header(_ c: CGContext) {
            _ = text("Jackdaw proof report · \(report.scope)", font: Fonts.regular(8.5), color: Ink.secondary,
                     at: CGPoint(x: margin, y: margin), width: contentWidth, in: c)
            hairline(margin + 16, in: c)
        }

        func footer(_ c: CGContext, page number: Int) {
            _ = text("Made \(format(report.generatedAt)) · page \(number) of \(pages)", font: Fonts.regular(8), color: Ink.secondary,
                     at: CGPoint(x: margin, y: page.height - margin + 8), width: contentWidth, in: c)
        }

        func hairline(_ y: CGFloat, in c: CGContext) {
            c.setFillColor(Ink.hairline)
            c.fill(CGRect(x: margin, y: y, width: contentWidth, height: 0.5))
        }

        func waveformGlyph(in rect: CGRect, _ c: CGContext) {
            c.setFillColor(Ink.secondary)
            let bars = 11, gap: CGFloat = 3
            let barWidth = (rect.width * 0.6 - CGFloat(bars - 1) * gap) / CGFloat(bars)
            let heights: [CGFloat] = [0.2, 0.45, 0.3, 0.7, 0.5, 0.9, 0.55, 0.75, 0.35, 0.5, 0.25]
            var x = rect.minX + rect.width * 0.2
            for h in heights {
                let height = rect.height * 0.5 * h
                c.addPath(CGPath(roundedRect: CGRect(x: x, y: rect.midY - height / 2, width: barWidth, height: height),
                                 cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
                x += barWidth + gap
            }
            c.fillPath()
        }

        func playGlyph(in rect: CGRect, _ c: CGContext) {
            let centre = CGPoint(x: rect.midX, y: rect.midY)
            c.setFillColor(CGColor(gray: 0, alpha: 0.55))
            c.fillEllipse(in: CGRect(x: centre.x - 14, y: centre.y - 14, width: 28, height: 28))
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.move(to: CGPoint(x: centre.x - 4, y: centre.y - 7))
            c.addLine(to: CGPoint(x: centre.x + 7, y: centre.y))
            c.addLine(to: CGPoint(x: centre.x - 4, y: centre.y + 7))
            c.closePath()
            c.fillPath()
        }

        // MARK: Text and images

        func attributes(_ font: CTFont, _ color: CGColor) -> [NSAttributedString.Key: Any] {
            [NSAttributedString.Key(kCTFontAttributeName as String): font,
             NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        }

        func plain(_ string: String) -> NSAttributedString {
            NSAttributedString(string: string, attributes: attributes(Fonts.regular(10.5), Ink.primary))
        }

        func line(_ string: String) -> NSAttributedString {
            NSAttributedString(string: "\n" + string, attributes: attributes(Fonts.regular(8.5), Ink.primary))
        }

        /// Draws `string` from `origin` within `width`; returns the height it took.
        @discardableResult
        func text(_ string: String, font: CTFont, color: CGColor = Ink.primary, at origin: CGPoint, width: CGFloat,
                  in c: CGContext, centered: Bool = false) -> CGFloat {
            var attrs = attributes(font, color)
            if centered {
                var alignment = CTTextAlignment.center
                let style = withUnsafeBytes(of: &alignment) { pointer in
                    var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer.baseAddress!)
                    return CTParagraphStyleCreate(&setting, 1)
                }
                attrs[NSAttributedString.Key(kCTParagraphStyleAttributeName as String)] = style
            }
            return draw(NSAttributedString(string: string, attributes: attrs), at: origin, width: width, in: c)
        }

        @discardableResult
        func draw(_ string: NSAttributedString, at origin: CGPoint, width: CGFloat, in c: CGContext) -> CGFloat {
            let setter = CTFramesetterCreateWithAttributedString(string)
            let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil,
                                                                    CGSize(width: width, height: .greatestFiniteMagnitude), nil)
            frame(string, in: CGRect(x: origin.x, y: origin.y, width: width, height: ceil(size.height) + 1), c)
            return ceil(size.height)
        }

        /// Lays `string` out inside `rect` (top-left coordinates); what doesn't fit is cut.
        func frame(_ string: NSAttributedString, in rect: CGRect, _ c: CGContext) {
            let setter = CTFramesetterCreateWithAttributedString(string)
            c.saveGState()
            c.textMatrix = .identity
            c.translateBy(x: 0, y: rect.maxY)
            c.scaleBy(x: 1, y: -1)
            let path = CGPath(rect: CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.height), transform: nil)
            CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), path, nil), c)
            c.restoreGState()
        }

        /// Draws `image` to fill `rect`, cropped to it, upright in top-left coordinates.
        func drawImage(_ image: CGImage, filling rect: CGRect, in c: CGContext) {
            let scale = max(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            c.saveGState()
            c.clip(to: rect)
            c.translateBy(x: 0, y: rect.midY + size.height / 2)
            c.scaleBy(x: 1, y: -1)
            c.draw(image, in: CGRect(x: rect.midX - size.width / 2, y: 0, width: size.width, height: size.height))
            c.restoreGState()
        }

        // MARK: Formatting

        func format(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = "d MMM yyyy, HH:mm:ss 'UTC'xxx"
            return formatter.string(from: date)
        }

        func span(_ s: ProofReport.Summary) -> String {
            guard let first = s.first, let last = s.last else { return "—" }
            if first == last { return format(first) }
            return format(first) + " to\n" + format(last) + " (" + CaptureTimeline.duration(last.timeIntervalSince(first)) + ")"
        }

        func coordinates(_ lat: Double, _ lon: Double, _ accuracy: Double?) -> String {
            String(format: "%.5f, %.5f", lat, lon) + (accuracy.map { String(format: " ±%.0f m", $0) } ?? "")
        }

        func length(_ seconds: TimeInterval) -> String {
            let total = Int(seconds.rounded())
            return String(format: "%d:%02d", total / 60, total % 60)
        }

        func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
            "\(n) " + (n == 1 ? one : many ?? one + "s")
        }

        /// A 64-digit hash as upper-case groups of eight, so it is read aloud and compared
        /// without losing the place.
        func grouped(_ hex: String) -> String {
            let upper = Array(hex.uppercased())
            return stride(from: 0, to: upper.count, by: 8).map { String(upper[$0..<min($0 + 8, upper.count)]) }.joined(separator: " ")
        }

        func color(_ verdict: IntegrityVerdict) -> CGColor {
            switch verdict {
            case .intact: Ink.intact
            case .altered: Ink.altered
            case .unchecked, .changedBeforeSigning: Ink.attention
            }
        }
    }

    /// Ink for paper: the app's state colours, darkened to read on white.
    enum Ink {
        static let primary = CGColor(red: 0.07, green: 0.08, blue: 0.09, alpha: 1)
        static let secondary = CGColor(red: 0.36, green: 0.39, blue: 0.43, alpha: 1)
        static let hairline = CGColor(red: 0.80, green: 0.82, blue: 0.85, alpha: 1)
        static let panel = CGColor(red: 0.93, green: 0.94, blue: 0.95, alpha: 1)
        static let intact = CGColor(red: 0.08, green: 0.50, blue: 0.22, alpha: 1)
        static let altered = CGColor(red: 0.78, green: 0.13, blue: 0.11, alpha: 1)
        static let attention = CGColor(red: 0.62, green: 0.38, blue: 0.0, alpha: 1)
    }

    enum Fonts {
        static func regular(_ size: CGFloat) -> CTFont { CTFontCreateUIFontForLanguage(.system, size, nil)! }
        static func bold(_ size: CGFloat) -> CTFont { CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)! }
        static func mono(_ size: CGFloat) -> CTFont {
            #if canImport(UIKit)
            UIFont.monospacedSystemFont(ofSize: size, weight: .medium) as CTFont
            #else
            NSFont.monospacedSystemFont(ofSize: size, weight: .medium) as CTFont
            #endif
        }
    }
}
