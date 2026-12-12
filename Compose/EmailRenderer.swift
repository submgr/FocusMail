import Foundation
import SwiftUI
import Charts
import ImageIO
import UniformTypeIdentifiers

/// An image embedded in the email (charts), sent as an inline attachment.
struct InlineImage: Sendable {
    let contentId: String
    let name: String
    let data: Data
    let contentType = "image/png"
}

/// Turns blocks into email HTML that works in Outlook (Windows/Mac/web), Apple Mail, Gmail,
/// in light and dark mode:
/// - table layout + inline styles (Outlook's Word engine ignores most CSS),
/// - max width 600px (ghost table for Outlook),
/// - VML "bulletproof" buttons for Outlook,
/// - dark mode via prefers-color-scheme + Outlook.com [data-ogsc]/[data-ogsb] selectors,
/// - Helvetica everywhere.
@MainActor
enum EmailRenderer {
    enum ImageMode { case dataURI, cid }

    static let font = "Helvetica,Arial,sans-serif"
    static let width = 600

    // Light-theme values inline; dark-theme values in <style> (classes).
    private static let text1 = "#0d0d0d", text1Dark = "#ececec"
    private static let text2 = "#5d5d5d", text2Dark = "#a3a3a3"
    private static let text3 = "#8f8f8f"
    private static let cardBG = "#f9f9f9", cardBGDark = "#212121"
    private static let cardBorder = "#e5e5e5", cardBorderDark = "#333333"
    private static let tileBG = "#efefef", tileBGDark = "#2f2f2f"
    private static let line = "#e5e5e5", lineDark = "#333333"
    private static let track = "#e8e8e8", trackDark = "#333333"

    static func render(_ blocks: [EmailBlock], images mode: ImageMode) -> (html: String, images: [InlineImage]) {
        var images: [InlineImage] = []
        var rows = ""
        for block in blocks {
            let html = blockHTML(block, mode: mode, images: &images)
            guard !html.isEmpty else { continue }
            rows += "<tr><td style=\"padding:0 0 18px 0;\">\(html)</td></tr>\n"
        }
        return (document(rows), images)
    }

    // MARK: Document

    private static func document(_ rows: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="en" xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:w="urn:schemas-microsoft-com:office:word">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="x-apple-disable-message-reformatting">
        <meta name="color-scheme" content="light dark">
        <meta name="supported-color-schemes" content="light dark">
        <!--[if mso]><noscript><xml><o:OfficeDocumentSettings><o:PixelsPerInch>96</o:PixelsPerInch></o:OfficeDocumentSettings></xml></noscript>
        <style>table,td,div,p,a,span,h1,h2,h3{font-family:\(font) !important;}</style><![endif]-->
        <style>
        :root{color-scheme:light dark;supported-color-schemes:light dark;}
        a{text-decoration:none;}
        \(darkCSS())
        </style>
        </head>
        <body style="margin:0;padding:0;word-spacing:normal;-webkit-text-size-adjust:100%;">
        <div role="article" style="font-family:\(font);">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"><tr><td align="left">
        <!--[if mso]><table role="presentation" width="\(width)" cellpadding="0" cellspacing="0" border="0"><tr><td><![endif]-->
        <table role="presentation" cellpadding="0" cellspacing="0" border="0" style="width:100%;max-width:\(width)px;">
        \(rows)</table>
        <!--[if mso]></td></tr></table><![endif]-->
        </td></tr></table>
        </div>
        </body>
        </html>
        """
    }

    /// Dark-mode overrides, repeated for Outlook.com's dark mode attributes.
    private static func darkCSS() -> String {
        var rules = [
            ".tx1{color:\(text1Dark) !important;}",
            ".tx2{color:\(text2Dark) !important;}",
            ".card{background:\(cardBGDark) !important;border-color:\(cardBorderDark) !important;}",
            ".tile{background:\(tileBGDark) !important;}",
            ".line{border-color:\(lineDark) !important;}",
            ".track{background:\(trackDark) !important;}",
            ".quote{border-color:#4d4d4d !important;}",
            ".code{background:#2f2f2f !important;color:\(text1Dark) !important;}",
            ".btn-primary{background:#f4f4f4 !important;color:#0d0d0d !important;border-color:#f4f4f4 !important;}",
            ".btn-outline{color:\(text1Dark) !important;border-color:#4d4d4d !important;}",
            ".btn-plain{color:\(text1Dark) !important;}",
        ]
        for c in EmailColor.allCases {
            rules.append(".c-\(c.rawValue){color:\(c.dark) !important;}")
            rules.append(".bg-\(c.rawValue){background:\(c.dark) !important;}")
            rules.append(".tint-\(c.rawValue){background:\(c.darkTint) !important;color:\(c.dark) !important;}")
        }
        let media = "@media (prefers-color-scheme:dark){\n" + rules.joined(separator: "\n") + "\n}"
        let ogsc = rules.map { "[data-ogsc] " + $0 }.joined(separator: "\n")
        return media + "\n" + ogsc
    }

    // MARK: Blocks

    private static func blockHTML(_ b: EmailBlock, mode: ImageMode, images: inout [InlineImage]) -> String {
        switch b.type {
        case .paragraph: return paragraph(b)
        case .heading:
            guard !b.text.isEmpty else { return "" }
            return "<h2 class=\"tx1\" style=\"margin:0;font-family:\(font);font-size:22px;line-height:28px;font-weight:700;color:\(text1);\">\(inline(b.text))</h2>"
        case .quote: return quote(b)
        case .divider:
            return "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\"><tr><td class=\"line\" style=\"border-top:1px solid \(line);font-size:0;line-height:0;height:1px;\">&nbsp;</td></tr></table>"
        case .button: return button(b.text, url: b.url, kind: b.buttonKind, emoji: b.emoji)
        case .card: return card(b)
        case .tiles: return tiles(b)
        case .bars: return bars(b)
        case .chart: return chart(b, mode: mode, images: &images)
        case .timeline: return timeline(b)
        }
    }

    private static func paragraph(_ b: EmailBlock) -> String {
        guard !b.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        var cls = "tx1", color = text1, size = 16, lineH = 24
        switch b.tone {
        case .normal: break
        case .secondary: cls = "tx2"; color = text2
        case .small: cls = "tx2"; color = text3; size = 13; lineH = 19
        case .success: cls = "c-green"; color = EmailColor.green.light
        case .error: cls = "c-red"; color = EmailColor.red.light
        case .warning: cls = "c-orange"; color = EmailColor.orange.light
        }
        return "<p class=\"\(cls)\" style=\"margin:0;font-family:\(font);font-size:\(size)px;line-height:\(lineH)px;color:\(color);\">\(inline(b.text))</p>"
    }

    private static func quote(_ b: EmailBlock) -> String {
        guard !b.text.isEmpty else { return "" }
        return """
        <table role="presentation" cellpadding="0" cellspacing="0" border="0" width="100%"><tr>
        <td class="quote" style="border-left:3px solid #d4d4d4;padding:2px 0 2px 16px;">
        <p class="tx1" style="margin:0;font-family:\(font);font-size:17px;line-height:26px;color:\(text1);">\(inline(b.text))</p>
        </td></tr></table>
        """
    }

    static func button(_ title: String, url: String, kind: ButtonKind, emoji: String = "") -> String {
        guard !title.isEmpty else { return "" }
        let label = (emoji.isEmpty ? "" : emoji + "&nbsp;&nbsp;") + escape(title)
        let href = escape(url.isEmpty ? "#" : url)
        let (bg, fg, border, cls): (String, String, String, String) = switch kind {
        case .primary: ("#0d0d0d", "#ffffff", "#0d0d0d", "btn-primary")
        case .outline: ("transparent", text1, "#d0d0d0", "btn-outline")
        case .plain: ("transparent", text1, "transparent", "btn-plain")
        case .destructive: ("#e02e2a", "#ffffff", "#e02e2a", "")
        }
        let vmlFill = bg == "transparent" ? "#ffffff" : bg
        let vmlStroke = border == "transparent" ? "#ffffff" : border
        return """
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"><tr><td>
        <!--[if mso]><v:roundrect xmlns:v="urn:schemas-microsoft-com:vml" xmlns:w="urn:schemas-microsoft-com:office:word" href="\(href)" style="height:46px;v-text-anchor:middle;width:\(width)px;" arcsize="50%" fillcolor="\(vmlFill)" strokecolor="\(vmlStroke)" strokeweight="1px"><w:anchorlock/><center style="color:\(fg);font-family:\(font);font-size:16px;font-weight:500;">\(label)</center></v:roundrect><![endif]-->
        <!--[if !mso]><!--><a href="\(href)" class="\(cls)" style="display:block;background:\(bg);color:\(fg);border:1px solid \(border);border-radius:999px;padding:12px 20px;text-align:center;font-family:\(font);font-size:16px;line-height:20px;font-weight:500;text-decoration:none;">\(label)</a><!--<![endif]-->
        </td></tr></table>
        """
    }

    private static func cardOpen(padding: Int = 20) -> String {
        "<table role=\"presentation\" class=\"card\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\" style=\"background:\(cardBG);border:1px solid \(cardBorder);border-radius:18px;border-collapse:separate;\"><tr><td style=\"padding:\(padding)px;\">"
    }
    private static let cardClose = "</td></tr></table>"

    private static func card(_ b: EmailBlock) -> String {
        var html = cardOpen()
        // Header: icon · title/subtitle · badge
        html += "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\"><tr>"
        if !b.emoji.isEmpty {
            html += "<td width=\"56\" valign=\"top\" style=\"width:56px;padding-right:14px;\"><table role=\"presentation\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\"><tr><td class=\"tile\" width=\"56\" height=\"56\" align=\"center\" valign=\"middle\" style=\"width:56px;height:56px;background:\(tileBG);border-radius:14px;font-size:28px;line-height:56px;\">\(escape(b.emoji))</td></tr></table></td>"
        }
        html += "<td valign=\"middle\">"
        if !b.text.isEmpty {
            html += "<p class=\"tx1\" style=\"margin:0;font-family:\(font);font-size:19px;line-height:24px;font-weight:700;color:\(text1);\">\(inline(b.text))</p>"
        }
        if !b.subtitle.isEmpty {
            html += "<p class=\"tx2\" style=\"margin:4px 0 0 0;font-family:\(font);font-size:15px;line-height:21px;color:\(text2);\">\(inline(b.subtitle))</p>"
        }
        html += "</td>"
        if !b.badge.isEmpty {
            let c = b.badgeColor
            html += "<td align=\"right\" valign=\"middle\" style=\"padding-left:10px;white-space:nowrap;\"><span class=\"tint-\(c.rawValue)\" style=\"display:inline-block;background:\(c.lightTint);color:\(c.light);border-radius:999px;padding:5px 12px;font-family:\(font);font-size:14px;line-height:18px;font-weight:600;\">\(escape(b.badge))</span></td>"
        }
        html += "</tr></table>"

        // Stats row
        let stats = b.items.filter { !$0.title.isEmpty || !$0.detail.isEmpty }
        if !stats.isEmpty {
            html += "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\" style=\"margin-top:18px;\"><tr><td class=\"line\" style=\"border-top:1px solid \(line);font-size:0;line-height:0;height:1px;\">&nbsp;</td></tr></table>"
            let w = 100 / stats.count
            html += "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\" style=\"margin-top:16px;\"><tr>"
            for s in stats {
                let (cls, color) = s.color.map { ("c-\($0.rawValue)", $0.light) } ?? ("tx1", text1)
                html += "<td width=\"\(w)%\" valign=\"top\" style=\"width:\(w)%;padding-right:8px;\">"
                html += "<p class=\"tx2\" style=\"margin:0;font-family:\(font);font-size:14px;line-height:19px;color:\(text2);\">\(escape(s.title))</p>"
                html += "<p class=\"\(cls)\" style=\"margin:6px 0 0 0;font-family:\(font);font-size:30px;line-height:36px;font-weight:700;color:\(color);\">\(escape(s.detail))</p>"
                html += "</td>"
            }
            html += "</tr></table>"
        }
        if !b.buttonTitle.isEmpty {
            html += "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\" style=\"margin-top:18px;\"><tr><td>"
            html += button(b.buttonTitle + "  →", url: b.url, kind: .primary)
            html += "</td></tr></table>"
        }
        return html + cardClose
    }

    private static func tiles(_ b: EmailBlock) -> String {
        guard !b.items.isEmpty else { return "" }
        var html = "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\">"
        for row in stride(from: 0, to: b.items.count, by: 2) {
            html += "<tr>"
            for col in 0..<2 {
                let i = row + col
                let pad = col == 0 ? "padding:0 6px 12px 0;" : "padding:0 0 12px 6px;"
                html += "<td width=\"50%\" valign=\"top\" style=\"width:50%;\(pad)\">"
                if i < b.items.count {
                    let t = b.items[i]
                    html += cardOpen(padding: 18)
                    if !t.emoji.isEmpty {
                        html += "<p style=\"margin:0 0 10px 0;font-size:26px;line-height:30px;\">\(escape(t.emoji))</p>"
                    }
                    html += "<p class=\"tx1\" style=\"margin:0;font-family:\(font);font-size:18px;line-height:23px;font-weight:700;color:\(text1);\">\(escape(t.title))</p>"
                    if !t.detail.isEmpty {
                        html += "<p class=\"tx2\" style=\"margin:6px 0 0 0;font-family:\(font);font-size:15px;line-height:20px;color:\(text2);\">\(escape(t.detail))</p>"
                    }
                    html += cardClose
                }
                html += "</td>"
            }
            html += "</tr>"
        }
        return html + "</table>"
    }

    private static func bars(_ b: EmailBlock) -> String {
        guard !b.items.isEmpty else { return "" }
        let maxValue = b.total > 0 ? b.total : max(b.items.map(\.value).max() ?? 1, 1)
        var html = cardOpen()
        if !b.text.isEmpty {
            html += "<p class=\"tx1\" style=\"margin:0 0 14px 0;font-family:\(font);font-size:19px;line-height:24px;font-weight:700;color:\(text1);\">\(escape(b.text))</p>"
        }
        for (index, item) in b.items.enumerated() {
            let color = item.color ?? chartPalette[index % chartPalette.count]
            let pct = max(1, min(100, Int((item.value / maxValue * 100).rounded())))
            let top = index == 0 ? 0 : 14
            html += """
            <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin-top:\(top)px;"><tr>
            <td class="tx1" style="font-family:\(font);font-size:15px;line-height:20px;color:\(text1);">\(escape(item.title))</td>
            <td class="tx1" align="right" style="font-family:\(font);font-size:15px;line-height:20px;font-weight:700;color:\(text1);">\(item.value.clean)</td>
            </tr></table>
            <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin-top:8px;"><tr>
            <td class="track" style="background:\(track);border-radius:999px;height:6px;font-size:0;line-height:0;">
            <table role="presentation" width="\(pct)%" cellpadding="0" cellspacing="0" border="0"><tr><td class="bg-\(color.rawValue)" style="background:\(color.light);border-radius:999px;height:6px;font-size:0;line-height:0;">&nbsp;</td></tr></table>
            </td></tr></table>
            """
        }
        return html + cardClose
    }

    private static func chart(_ b: EmailBlock, mode: ImageMode, images: inout [InlineImage]) -> String {
        let items = b.items.filter { $0.value > 0 }
        guard !items.isEmpty, let png = ChartImage.png(b) else { return "" }
        let size = ChartImage.displaySize
        let src: String
        switch mode {
        case .dataURI:
            src = "data:image/png;base64," + png.base64EncodedString()
        case .cid:
            let cid = "chart-\(UUID().uuidString.prefix(8).lowercased())@focusmail"
            images.append(InlineImage(contentId: cid, name: "chart.png", data: png))
            src = "cid:" + cid
        }
        var html = cardOpen()
        if !b.text.isEmpty {
            html += "<p class=\"tx1\" style=\"margin:0;font-family:\(font);font-size:19px;line-height:24px;font-weight:700;color:\(text1);\">\(escape(b.text))</p>"
        }
        html += "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\" style=\"margin:20px 0;\"><tr><td align=\"center\"><img src=\"\(src)\" width=\"\(size)\" height=\"\(size)\" alt=\"\(escape(b.text))\" style=\"display:block;width:\(size)px;height:\(size)px;border:0;\"></td></tr></table>"
        // Legend: 2 columns, colored bar + label + value
        html += "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\">"
        for row in stride(from: 0, to: items.count, by: 2) {
            html += "<tr>"
            for col in 0..<2 {
                html += "<td width=\"50%\" valign=\"top\" style=\"width:50%;padding:0 0 14px 0;\">"
                let i = row + col
                if i < items.count {
                    let item = items[i]
                    let color = item.color ?? chartPalette[b.items.firstIndex(of: item).map { $0 % chartPalette.count } ?? 0]
                    html += "<table role=\"presentation\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\"><tr><td style=\"border-left:4px solid \(color.light);padding-left:10px;\">"
                    html += "<p class=\"tx1\" style=\"margin:0;font-family:\(font);font-size:15px;line-height:20px;color:\(text1);\">\(escape(item.title))</p>"
                    html += "<p class=\"tx1\" style=\"margin:2px 0 0 0;font-family:\(font);font-size:19px;line-height:24px;font-weight:600;color:\(text1);\">\(item.value.clean)</p>"
                    html += "</td></tr></table>"
                }
                html += "</td>"
            }
            html += "</tr>"
        }
        html += "</table>"
        if !b.subtitle.isEmpty {
            html += "<p class=\"tx2\" style=\"margin:4px 0 0 0;font-family:\(font);font-size:14px;line-height:19px;color:\(text2);\">\(escape(b.subtitle))</p>"
        }
        return html + cardClose
    }

    private static func timeline(_ b: EmailBlock) -> String {
        guard !b.items.isEmpty else { return "" }
        var html = "<table role=\"presentation\" width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\">"
        for (i, item) in b.items.enumerated() {
            let isLast = i == b.items.count - 1
            html += """
            <tr>
            <td colspan="2" width="28" align="center" valign="top" class="tx1" style="width:28px;font-family:\(font);font-size:18px;line-height:24px;color:\(text1);">\(i + 1)</td>
            <td valign="top" style="padding-left:14px;"><p class="tx1" style="margin:0;font-family:\(font);font-size:18px;line-height:24px;font-weight:700;color:\(text1);">\(escape(item.title))</p></td>
            </tr>
            <tr>
            <td width="13" style="width:13px;font-size:0;line-height:0;">&nbsp;</td>
            <td width="15" class="line" style="width:15px;\(isLast ? "" : "border-left:2px solid \(line);")font-size:0;line-height:0;">&nbsp;</td>
            <td valign="top" style="padding:8px 0 \(isLast ? 0 : 20)px 14px;"><p class="tx2" style="margin:0;font-family:\(font);font-size:15px;line-height:21px;color:\(text2);">\(escape(item.detail))</p></td>
            </tr>
            """
        }
        return html + "</table>"
    }

    // MARK: Text

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Inline formatting: **bold**, *italic*, ++underline++, ~~strike~~, `code`, [link](https://…), line breaks.
    static func inline(_ s: String) -> String {
        var h = escape(s)
        let rules: [(String, String)] = [
            (#"\[([^\]]+)\]\((https?://[^)\s]+|mailto:[^)\s]+)\)"#,
             "<a href=\"$2\" style=\"color:#0a84ff;text-decoration:underline;\">$1</a>"),
            (#"\*\*(.+?)\*\*"#, "<strong>$1</strong>"),
            (#"\+\+(.+?)\+\+"#, "<u>$1</u>"),
            (#"~~(.+?)~~"#, "<s>$1</s>"),
            (#"`([^`]+)`"#, "<span class=\"code\" style=\"font-family:Menlo,Consolas,monospace;font-size:14px;background:#efefef;border-radius:6px;padding:1px 6px;\">$1</span>"),
            (#"(?<![\*\w])\*(?!\s)(.+?)(?<!\s)\*(?![\*\w])"#, "<em>$1</em>"),
        ]
        for (pattern, template) in rules {
            h = h.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return h.replacingOccurrences(of: "\n", with: "<br>")
    }
}

// MARK: - Chart → PNG

@MainActor
enum ChartImage {
    /// Shown at this size in the email; rendered at 3× for sharp screens.
    static let displaySize = 240

    static func png(_ b: EmailBlock) -> Data? {
        let items = b.items.enumerated().filter { $0.element.value > 0 }.map { index, item in
            (item, item.color ?? chartPalette[index % chartPalette.count])
        }
        guard !items.isEmpty else { return nil }
        let chart = Chart(items.indices, id: \.self) { i in
            SectorMark(
                angle: .value("Value", items[i].0.value),
                innerRadius: .ratio(b.chartKind == .donut ? 0.5 : 0),
                angularInset: 1.5
            )
            .foregroundStyle(Color(hex: items[i].1.dark))
        }
        .chartLegend(.hidden)
        .frame(width: CGFloat(displaySize), height: CGFloat(displaySize))

        let renderer = ImageRenderer(content: chart)
        renderer.scale = 3
        renderer.isOpaque = false // transparent → looks right on light and dark backgrounds
        guard let cg = renderer.cgImage else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
