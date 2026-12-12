import SwiftUI

/// Block-based email editor: text, headings, cards, buttons, charts, timelines…
/// with live light/dark preview and AI "Improve" / "Make it beautiful" (reviewed change by change).
struct RichComposeView: View {
    enum Mode {
        case new
        case reply(id: String, name: String, replyAll: Bool)
    }

    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    var initialText = ""
    var initialTo: [MailAddress] = []
    var initialSubject = ""
    /// The initial text was written by AI (don't learn style from it).
    var fromAI = false

    @State private var to = ""      // text being typed
    @State private var cc = ""
    @State private var bcc = ""
    @State private var toList: [MailAddress] = []
    @State private var ccList: [MailAddress] = []
    @State private var bccList: [MailAddress] = []
    @State private var showBcc = false
    @State private var subject = ""
    @State private var blocks: [EmailBlock] = []
    @State private var tab: Tab = .edit
    @State private var previewDark = false
    @State private var previewDesktop = false
    @State private var previewHTML = ""
    @State private var review: [BlockChange]?
    @State private var aiBusy: EmailEditMode?
    @State private var isSending = false
    @State private var error: String?
    @State private var spoken = ""
    /// AI wrote/changed text → don't learn the user's style from it.
    @State private var aiTouched = false

    enum Tab: String, CaseIterable { case edit = "Edit", preview = "Preview" }

    private var replyID: String? { if case .reply(let id, _, _) = mode { id } else { nil } }
    private var replyAll: Bool { if case .reply(_, _, let all) = mode { all } else { false } }

    /// Chosen recipients + anything typed but not yet turned into a chip.
    private func addresses(_ list: [MailAddress], _ pending: String) -> [String] {
        list.map(\.email) + pending.split(whereSeparator: { ",; \n".contains($0) }).map(String.init).filter { $0.contains("@") }
    }
    private var hasContent: Bool { blocks.contains { !$0.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.type == .divider } }
    /// What actually gets sent / sent to AI (the editor keeps a text "canvas").
    private var emailBlocks: [EmailBlock] { Canvas.flatten(blocks) }
    private var canSend: Bool { hasContent && !isSending && (replyID != nil || !addresses(toList, to).isEmpty) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if review == nil {
                    header
                    Picker("", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    Divider()
                }

                if review != nil {
                    ReviewChangesView(
                        changes: Binding(get: { review ?? [] }, set: { review = $0 }),
                        email: emailBlocks,
                        onApply: {
                            let result = (review ?? []).compactMap(\.result)
                            if result != emailBlocks { aiTouched = true }
                            blocks = Canvas.make(result)
                            review = nil
                        },
                        onCancel: { review = nil }
                    )
                } else if tab == .edit {
                    editor
                    aiBar
                } else {
                    preview
                }
            }
            .navigationTitle(L(replyID == nil ? "New message" : "Reply"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else {
                        Button(L("Send"), action: send).bold().disabled(!canSend || review != nil)
                    }
                }
            }
            .alert(L("Error"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(L("OK"), role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
            .onAppear {
                if blocks.isEmpty {
                    blocks = Canvas.make([EmailBlock(type: .paragraph, text: initialText)])
                    toList = initialTo
                    subject = initialSubject
                    aiTouched = fromAI
                }
            }
            .onChange(of: tab) { if tab == .preview { renderPreview() } }
        }
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        switch mode {
        case .new:
            VStack(spacing: 0) {
                RecipientField(label: L("To"), recipients: $toList, pending: $to)
                Divider()
                HStack(alignment: .top, spacing: 0) {
                    RecipientField(label: L("Cc"), recipients: $ccList, pending: $cc)
                    if !showBcc {
                        Button(L("Bcc")) { withAnimation(.snappy) { showBcc = true } }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .buttonStyle(.plain)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                }
                Divider()
                if showBcc {
                    RecipientField(label: L("Bcc"), recipients: $bccList, pending: $bcc)
                    Divider()
                }
                TextField(L("Subject"), text: $subject)
                    .font(.body.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                Divider()
            }
        case .reply(_, let name, let all):
            HStack {
                Image(systemName: all ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left")
                Text(all ? "Reply all to \(name)" : "Reply to \(name)")
                Spacer()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    // MARK: Editor

    private var editor: some View {
        CanvasEditor(canvas: $blocks, placeholder: L("Write your email…"))
    }

    // MARK: AI

    private var aiBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !spoken.isEmpty {
                Text(spoken)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                // Say what you want → AI writes the email.
                DictationButton(text: $spoken, size: 44) { said in
                    spoken = ""
                    runAI(.fromSpeech(said))
                }
                .background(Color.primary.opacity(0.06), in: Circle())
                aiButton(L("Improve"), icon: "wand.and.stars", mode: .improve)
                aiButton(L("Make it beautiful"), icon: "sparkles", mode: .beautify)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var mainRecipient: MailAddress? {
        if let replyID { return store.message(replyID)?.from }
        return toList.first
    }

    private func aiButton(_ title: String, icon: String, mode: EmailEditMode) -> some View {
        Button { runAI(mode) } label: {
            HStack(spacing: 6) {
                if aiBusy == mode { ProgressView().controlSize(.small) } else { Image(systemName: icon) }
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .foregroundStyle(AIGlow.linear)
            .aiGlowBorder(cornerRadius: 999)
        }
        .buttonStyle(.plain)
        .disabled(aiBusy != nil || !hasContent)
    }

    private func runAI(_ mode: EmailEditMode) {
        aiBusy = mode
        Task {
            do {
                let base = emailBlocks
                let edited = try await store.assistant.editEmail(base, mode: mode, subject: subject, recipient: mainRecipient)
                let changes = BlockDiff.diff(base, edited)
                if changes.allSatisfy({ $0.kind == .same }) {
                    store.banner = L("The AI didn't suggest any changes.")
                } else {
                    withAnimation(.snappy) { review = changes }
                }
            } catch {
                self.error = error.localizedDescription
            }
            aiBusy = nil
        }
    }

    // MARK: Preview

    private var preview: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $previewDark) {
                    Image(systemName: "sun.max").tag(false)
                    Image(systemName: "moon").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
                Spacer()
                Picker("", selection: $previewDesktop) {
                    Image(systemName: "iphone").tag(false)
                    Image(systemName: "desktopcomputer").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            ScrollView([.vertical, .horizontal]) {
                EmailHTMLView(html: previewHTML, allowRemote: true, raw: true, scheme: previewDark ? .dark : .light)
                    .frame(width: previewDesktop ? 720 : 375)
                    .padding(16)
                    .background(previewDark ? Color(hex: "#1c1c1e") : Color.white,
                                in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(16)
            }
            .background(Color.primary.opacity(0.04))
        }
        .onChange(of: blocks) { renderPreview() }
    }

    private func renderPreview() {
        previewHTML = EmailRenderer.render(emailBlocks, images: .dataURI).html
    }

    // MARK: Send

    private func send() {
        isSending = true
        Task {
            do {
                try await store.sendRich(blocks: emailBlocks, to: addresses(toList, to), cc: addresses(ccList, cc),
                                         bcc: showBcc ? addresses(bccList, bcc) : [], subject: subject,
                                         replyTo: replyID, replyAll: replyAll)
                if !aiTouched {
                    let written = emailBlocks.filter { [.paragraph, .heading, .quote].contains($0.type) }.map(\.text).joined(separator: "\n\n")
                    store.learnFromSent(written, replyingTo: replyID.flatMap(store.message), recipient: mainRecipient?.email)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            isSending = false
        }
    }
}

// MARK: - One block

struct BlockEditor: View {
    enum Action { case moveUp, moveDown, duplicate, delete }

    @Binding var block: EmailBlock
    let onAction: (Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(block.type.title, systemImage: block.type.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button(L("Move up"), systemImage: "arrow.up") { onAction(.moveUp) }
                    Button(L("Move down"), systemImage: "arrow.down") { onAction(.moveDown) }
                    Button(L("Duplicate"), systemImage: "plus.square.on.square") { onAction(.duplicate) }
                    Button(L("Delete"), systemImage: "trash", role: .destructive) { onAction(.delete) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 30, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            content
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var content: some View {
        switch block.type {
        case .paragraph:
            FormattedTextField(text: $block.text, placeholder: L("Write something…"))
            Menu {
                ForEach(TextTone.allCases) { tone in
                    Button(tone.title) { block.tone = tone }
                }
            } label: {
                Label(block.tone.title, systemImage: "paintpalette").font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

        case .heading:
            TextField(L("Heading"), text: $block.text, axis: .vertical)
                .font(.title3.weight(.bold))

        case .quote:
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.3)).frame(width: 3)
                FormattedTextField(text: $block.text, placeholder: L("Quote"))
            }

        case .divider:
            Divider().padding(.vertical, 6)

        case .button:
            TextField(L("Button label"), text: $block.text)
                .font(.body.weight(.medium))
            TextField(L("https://link"), text: $block.url).plainInput().font(.callout)
            HStack {
                TextField(L("Emoji"), text: $block.emoji).frame(width: 60)
                Picker("", selection: $block.buttonKind) {
                    ForEach(ButtonKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

        case .card:
            HStack(alignment: .top, spacing: 10) {
                TextField(L("✉️"), text: $block.emoji)
                    .font(.title2)
                    .multilineTextAlignment(.center)
                    .frame(width: 48, height: 48)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 6) {
                    TextField(L("Title"), text: $block.text).font(.headline)
                    TextField(L("Subtitle"), text: $block.subtitle, axis: .vertical).foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField(L("Badge (optional)"), text: $block.badge)
                ColorMenu(color: Binding(get: { block.badgeColor }, set: { block.badgeColor = $0 ?? .green }))
            }
            Text(L("Stats")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ItemsEditor(items: $block.items, titleLabel: L("Label"), detailLabel: L("Value (e.g. 98%)"), showColor: true,
                        newItem: BlockItem(title: L("Label"), detail: "0"))
            TextField(L("Button label (optional)"), text: $block.buttonTitle)
            if !block.buttonTitle.isEmpty {
                TextField(L("https://link"), text: $block.url).plainInput().font(.callout)
            }

        case .tiles:
            ItemsEditor(items: $block.items, showEmoji: true, newItem: BlockItem(title: L("Title"), detail: "Description", emoji: "⭐️"))

        case .bars:
            TextField(L("Title"), text: $block.text).font(.headline)
            HStack {
                Text(L("100% =")).foregroundStyle(.secondary)
                TextField(L("auto"), value: $block.total, format: .number).frame(width: 80)
            }
            .font(.callout)
            ItemsEditor(items: $block.items, showDetail: false, showValue: true, showColor: true,
                        newItem: BlockItem(title: L("Label"), value: 10))

        case .chart:
            TextField(L("Title"), text: $block.text).font(.headline)
            Picker("", selection: $block.chartKind) {
                Text(L("Donut")).tag(ChartKind.donut)
                Text(L("Pie")).tag(ChartKind.pie)
            }
            .pickerStyle(.segmented)
            ItemsEditor(items: $block.items, showDetail: false, showValue: true, showColor: true,
                        newItem: BlockItem(title: L("Label"), value: 10))
            TextField(L("Caption (optional)"), text: $block.subtitle).font(.callout)

        case .timeline:
            ItemsEditor(items: $block.items, numbered: true, newItem: BlockItem(title: L("Step"), detail: "What happens"))
        }
    }
}

/// Editable list of items (stats, tiles, bars, chart slices, timeline steps).
struct ItemsEditor: View {
    @Binding var items: [BlockItem]
    var showEmoji = false
    var titleLabel = L("Title")
    var showDetail = true
    var detailLabel = L("Description")
    var showValue = false
    var showColor = false
    var numbered = false
    var newItem = BlockItem()

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array($items.enumerated()), id: \.element.id) { index, $item in
                HStack(alignment: .top, spacing: 8) {
                    if numbered {
                        Text("\(index + 1)").font(.callout.weight(.semibold)).frame(width: 18).padding(.top, 2)
                    }
                    if showEmoji {
                        TextField(L("⭐️"), text: $item.emoji).frame(width: 34)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(titleLabel, text: $item.title).font(.callout.weight(.medium))
                        if showDetail {
                            TextField(detailLabel, text: $item.detail, axis: .vertical)
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if showValue {
                        TextField(L("0"), value: $item.value, format: .number)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                    }
                    if showColor {
                        ColorMenu(color: $item.color)
                    }
                    Button {
                        items.removeAll { $0.id == item.id }
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }
            Button {
                var copy = newItem
                copy.id = UUID()
                items.append(copy)
            } label: {
                Label(L("Add"), systemImage: "plus").font(.caption.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ColorMenu: View {
    @Binding var color: EmailColor?

    var body: some View {
        Menu {
            ForEach(EmailColor.allCases) { c in
                Button(L(c.rawValue.capitalized)) { color = c }
            }
        } label: {
            Circle()
                .fill(color?.swiftUI ?? Color.primary.opacity(0.2))
                .frame(width: 22, height: 22)
                .overlay(Circle().stroke(Color.primary.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }
}

/// Multi-line text field with a small formatting bar that wraps the selection
/// in **bold**, *italic*, ++underline++, ~~strike~~, `code` or [link](https://).
struct FormattedTextField: View {
    @Binding var text: String
    var placeholder: String
    @State private var selection: TextSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: $text, selection: $selection, axis: .vertical)
                .lineLimit(1...20)
            HStack(spacing: 14) {
                formatButton("bold") { wrap("**", "**") }
                formatButton("italic") { wrap("*", "*") }
                formatButton("underline") { wrap("++", "++") }
                formatButton("strikethrough") { wrap("~~", "~~") }
                formatButton("chevron.left.forwardslash.chevron.right") { wrap("`", "`") }
                formatButton("link") { wrap("[", "](https://)") }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private func formatButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon) }.buttonStyle(.plain)
    }

    private func wrap(_ open: String, _ close: String) {
        if let selection, case .selection(let range) = selection.indices, !range.isEmpty,
           range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex {
            let inner = String(text[range])
            text.replaceSubrange(range, with: open + inner + close)
        } else {
            let sep = text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") ? "" : " "
            text += sep + open + "text" + close
        }
        selection = nil
    }
}
