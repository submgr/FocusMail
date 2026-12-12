import Foundation
import SwiftUI

// A rich email is a list of blocks. The same model is used by the editor,
// the HTML renderer, and the AI (which reads/writes it as JSON).

enum BlockType: String, Codable, CaseIterable, Identifiable {
    case paragraph, heading, quote, divider, button, card, tiles, bars, chart, timeline
    var id: String { rawValue }

    var title: String {
        switch self {
        case .paragraph: L("Text")
        case .heading: L("Heading")
        case .quote: L("Quote")
        case .divider: L("Divider")
        case .button: L("Button")
        case .card: L("Card")
        case .tiles: L("Tiles")
        case .bars: L("Progress bars")
        case .chart: L("Chart")
        case .timeline: L("Timeline")
        }
    }
    var icon: String {
        switch self {
        case .paragraph: "text.alignleft"
        case .heading: "textformat.size"
        case .quote: "text.quote"
        case .divider: "minus"
        case .button: "capsule"
        case .card: "rectangle.on.rectangle"
        case .tiles: "square.grid.2x2"
        case .bars: "chart.bar.xaxis"
        case .chart: "chart.pie"
        case .timeline: "list.number"
        }
    }
}

/// Colors match the ChatGPT palette; each has a light-theme and dark-theme shade.
enum EmailColor: String, Codable, CaseIterable, Identifiable {
    case blue, sky, green, yellow, orange, red, purple, gray
    var id: String { rawValue }

    var light: String {
        switch self {
        case .blue: "#0a84ff"
        case .sky: "#0ea5e9"
        case .green: "#16a34a"
        case .yellow: "#eab308"
        case .orange: "#ea580c"
        case .red: "#dc2626"
        case .purple: "#9333ea"
        case .gray: "#8f8f8f"
        }
    }
    var dark: String {
        switch self {
        case .blue: "#0a84ff"
        case .sky: "#0ea5e9"
        case .green: "#22c55e"
        case .yellow: "#fcd34d"
        case .orange: "#f97316"
        case .red: "#ef4444"
        case .purple: "#a855f7"
        case .gray: "#a3a3a3"
        }
    }
    /// Soft background for badges.
    var lightTint: String {
        switch self {
        case .blue: "#e0efff"
        case .sky: "#e0f4fd"
        case .green: "#dcfce7"
        case .yellow: "#fef9c3"
        case .orange: "#ffedd5"
        case .red: "#fee2e2"
        case .purple: "#f3e8ff"
        case .gray: "#f0f0f0"
        }
    }
    var darkTint: String {
        switch self {
        case .blue: "#0b2540"
        case .sky: "#082f3f"
        case .green: "#0f2e1b"
        case .yellow: "#3a3110"
        case .orange: "#3b1d0a"
        case .red: "#3b1212"
        case .purple: "#2a1340"
        case .gray: "#2f2f2f"
        }
    }
    var swiftUI: Color { Color(hex: dark) }
}

enum TextTone: String, Codable, CaseIterable, Identifiable {
    case normal, secondary, small, success, error, warning
    var id: String { rawValue }
    var title: String {
        switch self {
        case .normal: L("Normal")
        case .secondary: L("Secondary")
        case .small: L("Small note")
        case .success: L("Green: success")
        case .error: L("Red: error")
        case .warning: L("Orange: warning")
        }
    }
}

enum ButtonKind: String, Codable, CaseIterable, Identifiable {
    case primary, outline, plain, destructive
    var id: String { rawValue }
    var title: String {
        switch self {
        case .primary: L("Primary")
        case .outline: L("Outline")
        case .plain: L("Minimal")
        case .destructive: L("Red")
        }
    }
}

enum ChartKind: String, Codable, CaseIterable, Identifiable {
    case donut, pie
    var id: String { rawValue }
}

struct BlockItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = ""
    var detail = ""
    var value: Double = 0
    var emoji = ""
    var color: EmailColor?

    enum CodingKeys: String, CodingKey { case title, detail, value, emoji, color }

    init(title: String = "", detail: String = "", value: Double = 0, emoji: String = "", color: EmailColor? = nil) {
        self.title = title; self.detail = detail; self.value = value; self.emoji = emoji; self.color = color
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
        value = Self.number(c, .value) ?? 0
        emoji = (try? c.decodeIfPresent(String.self, forKey: .emoji)) ?? ""
        color = try? c.decodeIfPresent(EmailColor.self, forKey: .color)
    }

    /// AIs sometimes send numbers as strings ("45" / "45%").
    static func number(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return d }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return Double(s.filter { "0123456789.-".contains($0) })
        }
        return nil
    }

    static func == (a: BlockItem, b: BlockItem) -> Bool {
        a.title == b.title && a.detail == b.detail && a.value == b.value && a.emoji == b.emoji && a.color == b.color
    }
}

struct EmailBlock: Identifiable, Codable, Equatable {
    var id = UUID()
    var type: BlockType
    /// Paragraph/heading/quote text, button title, card/chart/bars title.
    var text = ""
    /// Card subtitle, chart caption.
    var subtitle = ""
    var tone: TextTone = .normal
    var buttonKind: ButtonKind = .primary
    /// Button link (also the card's button link).
    var url = ""
    var emoji = ""
    var badge = ""
    var badgeColor: EmailColor = .green
    /// Card button title (empty = no button).
    var buttonTitle = ""
    var chartKind: ChartKind = .donut
    /// Progress bars: the 100% value (0 = use the largest item).
    var total: Double = 0
    /// Card stats, tiles, bars, chart slices, timeline steps.
    var items: [BlockItem] = []

    enum CodingKeys: String, CodingKey {
        case type, text, subtitle, tone, buttonKind, url, emoji, badge, badgeColor, buttonTitle, chartKind, total, items
    }

    init(type: BlockType, text: String = "") {
        self.type = type
        self.text = text
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(BlockType.self, forKey: .type)
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        subtitle = (try? c.decodeIfPresent(String.self, forKey: .subtitle)) ?? ""
        tone = (try? c.decodeIfPresent(TextTone.self, forKey: .tone)) ?? .normal
        buttonKind = (try? c.decodeIfPresent(ButtonKind.self, forKey: .buttonKind)) ?? .primary
        url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? ""
        emoji = (try? c.decodeIfPresent(String.self, forKey: .emoji)) ?? ""
        badge = (try? c.decodeIfPresent(String.self, forKey: .badge)) ?? ""
        badgeColor = (try? c.decodeIfPresent(EmailColor.self, forKey: .badgeColor)) ?? .green
        buttonTitle = (try? c.decodeIfPresent(String.self, forKey: .buttonTitle)) ?? ""
        chartKind = (try? c.decodeIfPresent(ChartKind.self, forKey: .chartKind)) ?? .donut
        total = (try? c.decodeIfPresent(Double.self, forKey: .total)) ?? 0
        items = (try? c.decodeIfPresent([BlockItem].self, forKey: .items)) ?? []
    }

    /// Content equality (ignores ids), used to diff AI edits.
    static func == (a: EmailBlock, b: EmailBlock) -> Bool {
        a.type == b.type && a.text == b.text && a.subtitle == b.subtitle && a.tone == b.tone
            && a.buttonKind == b.buttonKind && a.url == b.url && a.emoji == b.emoji && a.badge == b.badge
            && a.badgeColor == b.badgeColor && a.buttonTitle == b.buttonTitle && a.chartKind == b.chartKind
            && a.total == b.total && a.items == b.items
    }

    /// Readable one-liner, for the review screen and AI context.
    var summary: String {
        switch type {
        case .divider: return "———"
        case .button: return "[\(text)] → \(url)"
        case .card:
            let stats = items.map { "\($0.title): \($0.detail)" }.joined(separator: ", ")
            return [emoji + " " + text, subtitle, badge, stats, buttonTitle].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " · ")
        case .tiles, .timeline:
            return items.map { "\($0.emoji) \($0.title): \($0.detail)" }.joined(separator: " | ")
        case .bars, .chart:
            return (text.isEmpty ? "" : text + ": ") + items.map { "\($0.title) \($0.value.clean)" }.joined(separator: ", ")
        default:
            return text
        }
    }

    // MARK: Templates for "Add block"

    static func template(_ type: BlockType) -> EmailBlock {
        var b = EmailBlock(type: type)
        switch type {
        case .paragraph: break
        case .heading: b.text = L("Heading")
        case .quote: b.text = ""
        case .divider: break
        case .button: b.text = L("Open"); b.url = "https://"
        case .card:
            b.emoji = "✉️"; b.text = L("Title"); b.subtitle = L("Short description")
            b.badge = L("Active"); b.badgeColor = .green
            b.items = [BlockItem(title: L("Label"), detail: "123"), BlockItem(title: L("Label"), detail: "98%", color: .green)]
        case .tiles:
            b.items = [BlockItem(title: L("Title"), detail: L("Description"), emoji: "🧠"),
                       BlockItem(title: L("Title"), detail: L("Description"), emoji: "✉️")]
        case .bars:
            b.text = L("Progress")
            b.items = [BlockItem(title: L("Done"), value: 60, color: .blue), BlockItem(title: L("Sent"), value: 13, color: .sky)]
        case .chart:
            b.text = L("Chart")
            b.items = [BlockItem(title: L("Work"), value: 45, color: .sky), BlockItem(title: L("Study"), value: 30, color: .blue),
                       BlockItem(title: L("Personal"), value: 15, color: .green), BlockItem(title: L("Other"), value: 10, color: .yellow)]
        case .timeline:
            b.items = [BlockItem(title: L("Step one"), detail: L("What happens")), BlockItem(title: L("Step two"), detail: L("What happens next"))]
        }
        return b
    }
}

/// Default slice colors in ChatGPT order.
let chartPalette: [EmailColor] = [.sky, .blue, .green, .yellow, .orange, .purple, .red, .gray]

extension Double {
    var clean: String {
        self == rounded() ? String(Int(self)) : String(format: "%.1f", self)
    }
}

extension Color {
    init(hex: String) {
        let v = UInt64(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

// MARK: - Diff (for reviewing AI edits)

struct BlockChange: Identifiable {
    enum Kind { case same, modified, added, removed }
    enum Decision { case pending, accepted, rejected }

    let id = UUID()
    var kind: Kind
    var old: EmailBlock?
    var new: EmailBlock?
    var decision: Decision = .pending

    /// What ends up in the email.
    var result: EmailBlock? {
        switch (kind, decision) {
        case (.same, _): return old
        case (.removed, .rejected): return old
        case (.removed, _): return nil
        case (.added, .rejected): return nil
        case (.modified, .rejected): return old
        default: return new
        }
    }
}

enum BlockDiff {
    /// LCS diff; a removal directly followed by an addition becomes a "modified" pair.
    static func diff(_ old: [EmailBlock], _ new: [EmailBlock]) -> [BlockChange] {
        let n = old.count, m = new.count
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = old[i] == new[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var raw: [BlockChange] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, old[i] == new[j] {
                raw.append(BlockChange(kind: .same, old: old[i], new: new[j])); i += 1; j += 1
            } else if j < m, i == n || lcs[i][j + 1] > lcs[i + 1][j] {
                raw.append(BlockChange(kind: .added, new: new[j])); j += 1
            } else {
                raw.append(BlockChange(kind: .removed, old: old[i])); i += 1
            }
        }
        // Pair up each run of removals/additions into modifications.
        var result: [BlockChange] = []
        var k = 0
        while k < raw.count {
            if raw[k].kind != .same {
                var removed: [BlockChange] = []
                var added: [BlockChange] = []
                while k < raw.count, raw[k].kind != .same {
                    if raw[k].kind == .removed { removed.append(raw[k]) } else { added.append(raw[k]) }
                    k += 1
                }
                let pairs = min(removed.count, added.count)
                for p in 0..<pairs {
                    result.append(BlockChange(kind: .modified, old: removed[p].old, new: added[p].new))
                }
                result += removed.dropFirst(pairs)
                result += added.dropFirst(pairs)
            } else {
                result.append(raw[k]); k += 1
            }
        }
        return result
    }
}
