import SwiftUI
import UniformTypeIdentifiers

// MARK: - Canvas model

/// The editor works on a "canvas": text, block, text, block, …, text.
/// Text pieces are plain multi-paragraph text; blocks (cards, buttons, charts…) sit between them.
/// The email itself is still a list of blocks — `flatten` / `make` convert between the two.
enum Canvas {
    /// Email blocks → canvas (neighbouring paragraphs merged into one text piece).
    static func make(_ blocks: [EmailBlock]) -> [EmailBlock] {
        var out: [EmailBlock] = []
        var texts: [String] = []
        var tones: [TextTone] = []
        func flush() {
            var b = EmailBlock(type: .paragraph, text: texts.joined(separator: "\n\n"))
            if let t = tones.first, tones.allSatisfy({ $0 == t }) { b.tone = t }
            out.append(b)
            texts = []; tones = []
        }
        for b in blocks {
            if b.type == .paragraph {
                let t = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { texts.append(t); tones.append(b.tone) }
            } else {
                flush()
                out.append(b)
            }
        }
        flush()
        return out
    }

    /// Canvas → email blocks (text split into paragraphs at blank lines, empty text dropped).
    static func flatten(_ canvas: [EmailBlock]) -> [EmailBlock] {
        canvas.flatMap { b -> [EmailBlock] in
            guard b.type == .paragraph else { return [b] }
            return b.text.split(separator: /\n[ \t]*\n/)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { var p = EmailBlock(type: .paragraph, text: $0); p.tone = b.tone; return p }
        }
    }

    /// Puts `block` into the text piece at index `i`, splitting the text at `offset` (characters).
    static func insert(_ block: EmailBlock, in canvas: inout [EmailBlock], text i: Int, at offset: Int) {
        let text = canvas[i].text
        let cut = text.index(text.startIndex, offsetBy: max(0, min(offset, text.count)))
        canvas[i].text = String(text[..<cut]).trimmingTrailing()
        var tail = EmailBlock(type: .paragraph, text: String(text[cut...]).trimmingLeading())
        tail.tone = canvas[i].tone
        canvas.insert(contentsOf: [block, tail], at: i + 1)
    }

    /// Removes the block at `i` and joins the text around it. Returns the block and where the second text now starts.
    @discardableResult
    static func remove(at i: Int, in canvas: inout [EmailBlock]) -> (block: EmailBlock, join: Int) {
        let block = canvas.remove(at: i)
        let a = canvas[i - 1].text, b = canvas[i].text
        let sep = a.isEmpty || b.isEmpty ? "" : "\n\n"
        canvas[i - 1].text = a + sep + b
        canvas.remove(at: i)
        return (block, a.count + sep.count)
    }

    /// Where a drop at `fraction` of a text's height should go: the nearest line or sentence break.
    static func snap(_ text: String, fraction: Double) -> Int {
        let n = text.count
        guard n > 0 else { return 0 }
        let want = Int(Double(n) * fraction)
        var candidates = [0, n]
        var pos = 0
        var previous: Character = " "
        for ch in text {
            pos += 1
            if ch == "\n" || (ch == " " && ".!?".contains(previous)) { candidates.append(pos) }
            previous = ch
        }
        return candidates.min { abs($0 - want) < abs($1 - want) } ?? n
    }
}

private extension String {
    func trimmingTrailing() -> String {
        var s = self
        while let last = s.last, last.isWhitespace { s.removeLast() }
        return s
    }
    func trimmingLeading() -> String {
        String(drop(while: \.isWhitespace))
    }
}

/// Drag payload: a new block from the bar, or a block already in the email.
struct BlockDrag: Codable, Transferable {
    var newType: String?
    var moveID: UUID?

    static var transferRepresentation: some TransferRepresentation {
        // Own type, so text fields don't paste it as text.
        CodableRepresentation(contentType: .emailBlockDrag)
    }
}

extension UTType {
    static let emailBlockDrag = UTType(exportedAs: "com.adhdmail.emailblock")
}

// MARK: - Editor

/// One sheet of text. Blocks are inserted at the cursor (tap in the bar) or dragged between lines.
struct CanvasEditor: View {
    @Binding var canvas: [EmailBlock]
    var placeholder: String

    @FocusState private var focus: UUID?
    @State private var lastText: UUID?
    @State private var selections: [UUID: TextSelection] = [:]
    @State private var heights: [UUID: CGFloat] = [:]
    @State private var editing: UUID?
    @State private var dropTarget: UUID?

    private static let inlineTypes: Set<BlockType> = [.heading, .quote, .divider]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(canvas) { piece in
                        element(piece)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[piece.id] = $0 }
                            .dropDestination(for: BlockDrag.self) { items, location in
                                drop(items, on: piece.id, at: location)
                            } isTargeted: { on in
                                if on { dropTarget = piece.id } else if dropTarget == piece.id { dropTarget = nil }
                            }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    // Tap on empty space → continue writing at the end.
                    if let last = canvas.last?.id { focus = last }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            Divider()
            bar
        }
        .onChange(of: focus) {
            if let focus, let i = index(focus), canvas[i].type == .paragraph { lastText = focus }
        }
        .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            if let id = editing, let i = index(id) {
                NavigationStack {
                    ScrollView {
                        BlockEditor(block: blockBinding(id)) { action in
                            editing = nil
                            perform(action, on: id)
                        }
                        .padding(16)
                    }
                    .navigationTitle(canvas[i].type.title)
                    .inlineNavigationTitle()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L("Done")) { editing = nil }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: Pieces

    @ViewBuilder
    private func element(_ piece: EmailBlock) -> some View {
        let id = piece.id
        switch piece.type {
        case .paragraph:
            TextField(piece.id == canvas.first?.id ? placeholder : "", text: textBinding(id),
                      selection: selectionBinding(id), axis: .vertical)
                .focused($focus, equals: id)
                .font(.body)
                .foregroundStyle(piece.tone.editorColor)
                .textFieldStyle(.plain)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .topLeading)
                .overlay {
                    if dropTarget == id {
                        RoundedRectangle(cornerRadius: 8).fill(Color.brand.opacity(0.08)).allowsHitTesting(false)
                    }
                }
        case .heading:
            blockRow(piece) {
                TextField(L("Heading"), text: textBinding(id), axis: .vertical)
                    .font(.title3.weight(.bold))
                    .textFieldStyle(.plain)
                    .focused($focus, equals: id)
            }
        case .quote:
            blockRow(piece) {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.3)).frame(width: 3)
                    TextField(L("Quote"), text: textBinding(id), axis: .vertical)
                        .textFieldStyle(.plain)
                        .foregroundStyle(.secondary)
                        .focused($focus, equals: id)
                }
            }
        case .divider:
            blockRow(piece) { Divider().padding(.vertical, 8) }
        default:
            blockRow(piece) {
                Button { editing = id } label: { BlockPreview(block: piece) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func blockRow(_ piece: EmailBlock, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 6) {
            content().frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                if !Self.inlineTypes.contains(piece.type) {
                    Button(L("Edit"), systemImage: "pencil") { editing = piece.id }
                }
                Button(L("Move up"), systemImage: "arrow.up") { perform(.moveUp, on: piece.id) }
                Button(L("Move down"), systemImage: "arrow.down") { perform(.moveDown, on: piece.id) }
                Button(L("Duplicate"), systemImage: "plus.square.on.square") { perform(.duplicate, on: piece.id) }
                Button(L("Delete"), systemImage: "trash", role: .destructive) { perform(.delete, on: piece.id) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 26, height: 30).contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .frame(width: 26, height: 30)
                .contentShape(Rectangle())
                .draggable(BlockDrag(moveID: piece.id)) {
                    Label(piece.type.title, systemImage: piece.type.icon)
                        .padding(10)
                        .background(.regularMaterial, in: Capsule())
                }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if dropTarget == piece.id {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.brand, lineWidth: 2)
            }
        }
    }

    // MARK: Bar (formatting + blocks)

    private var bar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                formatButton("bold") { wrap("**", "**") }
                formatButton("italic") { wrap("*", "*") }
                formatButton("underline") { wrap("++", "++") }
                formatButton("strikethrough") { wrap("~~", "~~") }
                formatButton("link") { wrap("[", "](https://)") }
                Menu {
                    ForEach(TextTone.allCases) { tone in
                        Button(tone.title) { setTone(tone) }
                    }
                } label: {
                    Image(systemName: "paintpalette")
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)

                Divider().frame(height: 22)

                ForEach(BlockType.allCases.filter { $0 != .paragraph }) { type in
                    Button { insertAtCursor(type) } label: {
                        Label(type.title, systemImage: type.icon)
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .draggable(BlockDrag(newType: type.rawValue)) {
                        Label(type.title, systemImage: type.icon)
                            .padding(10)
                            .background(.regularMaterial, in: Capsule())
                    }
                }
            }
            .font(.callout)
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func formatButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
    }

    // MARK: Bindings

    private func index(_ id: UUID) -> Int? { canvas.firstIndex { $0.id == id } }

    private func textBinding(_ id: UUID) -> Binding<String> {
        Binding(get: { index(id).map { canvas[$0].text } ?? "" },
                set: { if let i = index(id) { canvas[i].text = $0 } })
    }

    private func selectionBinding(_ id: UUID) -> Binding<TextSelection?> {
        Binding(get: { selections[id] }, set: { selections[id] = $0 })
    }

    private func blockBinding(_ id: UUID) -> Binding<EmailBlock> {
        Binding(get: { index(id).map { canvas[$0] } ?? EmailBlock(type: .divider) },
                set: { if let i = index(id) { canvas[i] = $0 } })
    }

    /// Cursor position (characters) in a text piece, if known.
    private func cursor(in id: UUID) -> Int? {
        guard let i = index(id), let sel = selections[id], case .selection(let range) = sel.indices else { return nil }
        let text = canvas[i].text
        guard range.upperBound >= text.startIndex, range.upperBound <= text.endIndex else { return nil }
        return text.distance(from: text.startIndex, to: range.upperBound)
    }

    // MARK: Actions

    private func insertAtCursor(_ type: BlockType) {
        let target = lastText.flatMap(index) != nil ? lastText! : canvas.last!.id
        guard let i = index(target) else { return }
        place(.template(type), text: target, offset: cursor(in: target) ?? canvas[i].text.count)
    }

    private func place(_ block: EmailBlock, text id: UUID, offset: Int) {
        guard let i = index(id) else { return }
        selections[id] = nil
        withAnimation(.snappy) { Canvas.insert(block, in: &canvas, text: i, at: offset) }
        if [.heading, .quote].contains(block.type) {
            focus = block.id
        } else if !Self.inlineTypes.contains(block.type) {
            editing = block.id
        }
    }

    private func move(_ id: UUID, toText target: UUID, offset: Int) {
        guard let bi = index(id), bi > 0, bi < canvas.count - 1 else { return }
        let previousID = canvas[bi - 1].id, nextID = canvas[bi + 1].id
        withAnimation(.snappy) {
            let (block, join) = Canvas.remove(at: bi, in: &canvas)
            var t = target, o = offset
            if t == nextID { t = previousID; o += join }
            guard let ti = index(t) else { return }
            Canvas.insert(block, in: &canvas, text: ti, at: o)
        }
    }

    private func perform(_ action: BlockEditor.Action, on id: UUID) {
        guard let bi = index(id), bi > 0, bi < canvas.count - 1 else { return }
        switch action {
        case .moveUp:
            if bi >= 3 { move(id, toText: canvas[bi - 3].id, offset: canvas[bi - 3].text.count) }
            else { move(id, toText: canvas[0].id, offset: 0) }
        case .moveDown:
            if bi + 3 < canvas.count { move(id, toText: canvas[bi + 3].id, offset: 0) }
            else { let last = canvas[canvas.count - 1]; move(id, toText: last.id, offset: last.text.count) }
        case .duplicate:
            var copy = canvas[bi]
            copy.id = UUID()
            withAnimation(.snappy) { Canvas.insert(copy, in: &canvas, text: bi + 1, at: 0) }
        case .delete:
            withAnimation(.snappy) { _ = Canvas.remove(at: bi, in: &canvas) }
        }
    }

    private func drop(_ items: [BlockDrag], on id: UUID, at location: CGPoint) -> Bool {
        dropTarget = nil
        guard let item = items.first, let i = index(id) else { return false }
        let fraction = max(0, min(1, location.y / max(heights[id] ?? 1, 1)))
        let target: (UUID, Int)
        if canvas[i].type == .paragraph {
            target = (id, Canvas.snap(canvas[i].text, fraction: fraction))
        } else if fraction < 0.5 {
            target = (canvas[i - 1].id, canvas[i - 1].text.count)
        } else {
            target = (canvas[i + 1].id, 0)
        }
        if let raw = item.newType, let type = BlockType(rawValue: raw) {
            place(.template(type), text: target.0, offset: target.1)
            return true
        }
        if let moving = item.moveID, moving != id {
            move(moving, toText: target.0, offset: target.1)
            return true
        }
        return false
    }

    private func wrap(_ open: String, _ close: String) {
        guard let id = lastText ?? canvas.last?.id, let i = index(id) else { return }
        var text = canvas[i].text
        if let sel = selections[id], case .selection(let range) = sel.indices, !range.isEmpty,
           range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex {
            text.replaceSubrange(range, with: open + String(text[range]) + close)
        } else {
            let sep = text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") ? "" : " "
            text += sep + open + L("text") + close
        }
        canvas[i].text = text
        selections[id] = nil
        focus = id
    }

    private func setTone(_ tone: TextTone) {
        guard let id = lastText ?? canvas.last?.id, let i = index(id) else { return }
        canvas[i].tone = tone
    }
}

private extension TextTone {
    var editorColor: Color {
        switch self {
        case .normal: .primary
        case .secondary, .small: .secondary
        case .success: .green
        case .error: .red
        case .warning: .orange
        }
    }
}

/// How a rich block looks inside the text sheet (tap to edit).
struct BlockPreview: View {
    let block: EmailBlock

    var body: some View {
        switch block.type {
        case .button:
            Text((block.emoji.isEmpty ? "" : block.emoji + " ") + (block.text.isEmpty ? L("Button") : block.text))
                .font(.callout.weight(.semibold))
                .foregroundStyle(block.buttonKind == .primary ? Color.white : Color.brand)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(block.buttonKind == .primary ? Color.brand : Color.brand.opacity(0.12), in: Capsule())
        default:
            HStack(alignment: .top, spacing: 10) {
                if !block.emoji.isEmpty {
                    Text(block.emoji).font(.title2)
                } else {
                    Image(systemName: block.type.icon).font(.title3).foregroundStyle(Color.brand).frame(width: 28)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(block.type.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(block.summary.isEmpty ? L("Tap to edit") : block.summary)
                        .font(.callout)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
    }
}
