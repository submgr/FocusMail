import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Top bar (ChatGPT-style: menu · title · action)

struct TopBar<Center: View, Trailing: View>: View {
    var showMenu: Bool
    var onMenu: () -> Void
    var menuIcon = "line.3.horizontal"
    @ViewBuilder var center: Center
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ZStack {
            center.frame(maxWidth: 220)
            HStack {
                if showMenu {
                    IconButton(systemName: menuIcon, action: onMenu)
                }
                Spacer()
                trailing
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
    }
}

struct IconButton: View {
    let systemName: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Composer (rounded input with send button)

struct ComposerBar: View {
    @Binding var text: String
    var placeholder: String
    var leadingIcon: String
    var leadingAction: () -> Void
    var isBusy = false
    /// The AI is writing/rewriting the text: glowing border, pulsing ✨ and a status line.
    var aiWorking = false
    var aiStatus = ""
    var onStop: (() -> Void)? = nil
    var focus: FocusState<Bool>.Binding
    /// Replaces the leading button (e.g. an attach menu).
    var leadingMenu: AnyView? = nil
    var attachments: [ChatAttachment] = []
    var isPreparingAttachment = false
    var onRemoveAttachment: (UUID) -> Void = { _ in }
    var onSend: () -> Void

    private var canSend: Bool {
        (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty) && !isPreparingAttachment
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if aiWorking {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                    Text(aiStatus.isEmpty ? L("Writing…") : aiStatus)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AIGlow.linear)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if !attachments.isEmpty || isPreparingAttachment {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { a in
                            AttachmentChip(attachment: a) { onRemoveAttachment(a.id) }
                        }
                        if isPreparingAttachment {
                            ProgressView().frame(width: 56, height: 56)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                }
            }
            inputRow
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Color.primary.opacity(0.12)))
        .overlay {
            if aiWorking {
                AIGlowStroke(cornerRadius: 26)
                    .transition(.opacity)
            }
        }
        .shadow(color: .black.opacity(0.06), radius: 10, y: 2)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .animation(.easeInOut(duration: 0.3), value: aiWorking)
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let leadingMenu {
                leadingMenu
            } else {
                Button(action: leadingAction) {
                    if aiWorking {
                        Image(systemName: leadingIcon)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(AIGlow.linear)
                            .symbolEffect(.pulse, options: .repeating)
                            .frame(width: 36, height: 36)
                            .background(AIGlow.colors[0].opacity(0.15), in: Circle())
                    } else {
                        CircleIcon(systemName: leadingIcon)
                    }
                }
                .buttonStyle(.plain)
                .disabled(aiWorking)
            }

            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...8)
                .focused(focus)
                .padding(.vertical, 8)
                .opacity(aiWorking ? 0.4 : 1)
                .disabled(aiWorking)
                .contentTransition(.opacity)

            if !isBusy {
                DictationButton(text: $text)
            }

            Button {
                if isBusy { onStop?() } else if canSend { onSend() }
            } label: {
                Image(systemName: isBusy ? "stop.fill" : "arrow.up")
                    .font(.system(size: isBusy ? 13 : 16, weight: .bold))
                    .foregroundStyle(.background)
                    .frame(width: 36, height: 36)
                    .background(Color.primary.opacity(isBusy || canSend ? 1 : 0.25), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!isBusy && !canSend)
        }
    }
}

struct CircleIcon: View {
    let systemName: String
    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 17, weight: .medium))
            .frame(width: 36, height: 36)
            .background(Color.primary.opacity(0.06), in: Circle())
    }
}

// MARK: - Attachments

struct AttachmentThumbnail: View {
    let attachment: ChatAttachment
    var size: CGFloat = 56

    var body: some View {
        Group {
            if let data = attachment.thumbnail, let cg = AttachmentBuilder.cgImage(data) {
                Image(decorative: cg, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: attachment.kind == .pdf ? "doc.richtext" : "photo")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.06))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if attachment.kind == .pdf {
                Text(L("PDF"))
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
                    .padding(4)
            }
        }
    }
}

struct AttachmentChip: View {
    let attachment: ChatAttachment
    let onRemove: () -> Void

    var body: some View {
        AttachmentThumbnail(attachment: attachment)
            .overlay(alignment: .topTrailing) {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.background)
                        .frame(width: 20, height: 20)
                        .background(Color.primary, in: Circle())
                }
                .buttonStyle(.plain)
                .offset(x: 6, y: -6)
            }
            .padding([.top, .trailing], 6)
    }
}

// MARK: - Small pieces

/// Photo from Contacts / Exchange if there is one, otherwise colored initials.
/// Company logo for brands (newsletters, services), photo or initials for people.
struct SenderLogo: View {
    @Environment(ContactsStore.self) private var contacts
    let address: MailAddress?
    var size: CGFloat = 40

    var body: some View {
        Group {
            if contacts.photo(for: address?.email) == nil, let logo = contacts.logo(for: address?.email) {
                Image(decorative: logo, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(size * 0.2)
                    .frame(width: size, height: size)
                    .background(Color.white, in: Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.1)))
                    .transition(.opacity)
            } else {
                Avatar(address: address, size: size)
            }
        }
        .task(id: address?.email) { await contacts.loadLogo(for: address?.email) }
    }
}

struct Avatar: View {
    @Environment(ContactsStore.self) private var contacts
    let address: MailAddress?
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let photo = contacts.photo(for: address?.email) {
                Image(decorative: photo, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .transition(.opacity)
            } else {
                let seed = (address?.email ?? "?").unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
                Circle()
                    .fill(Color(hue: Double(seed % 360) / 360, saturation: 0.35, brightness: 0.85))
                    .frame(width: size, height: size)
                    .overlay(
                        Text(address?.initials ?? "?")
                            .font(.system(size: size * 0.38, weight: .semibold))
                            .foregroundStyle(.white)
                    )
            }
        }
        .animation(.easeOut(duration: 0.2), value: contacts.photo(for: address?.email) != nil)
        .task(id: address?.email) { await contacts.loadPhoto(for: address?.email) }
    }
}

struct AppLogo: View {
    var size: CGFloat = 28
    var body: some View {
        Circle()
            .fill(Color.primary)
            .frame(width: size, height: size)
            .overlay(Image(systemName: "sparkles").font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.background))
    }
}

struct PriorityChip: View {
    let priority: MailPriority
    var body: some View {
        Label(priority.title, systemImage: priority.icon)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(priority.tint)
            .background(priority.tint.opacity(0.12), in: Capsule())
    }
}

struct PlaceholderBadge: View {
    @Environment(MailStore.self) private var store
    var body: some View {
        if store.assistant.isPlaceholder { badge }
    }
    private var badge: some View {
        Text(L("Placeholder AI"))
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(Capsule().stroke(Color.primary.opacity(0.15)))
    }
}

struct TypingDot: View {
    @State private var pulse = false
    var body: some View {
        Circle()
            .fill(Color.primary)
            .frame(width: 12, height: 12)
            .scaleEffect(pulse ? 1 : 0.6)
            .animation(.easeInOut(duration: 0.6).repeatForever(), value: pulse)
            .onAppear { pulse = true }
    }
}

extension MailPriority {
    var tint: Color {
        switch self {
        case .urgent: .red
        case .normal: .blue
        case .later: .gray
        }
    }
}

/// Renders **bold** / _italic_ while keeping line breaks.
func markdown(_ s: String) -> AttributedString {
    (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(s)
}

enum Clipboard {
    /// An image or PDF on the clipboard, if any.
    static func pastedFile() -> (data: Data, name: String, type: UTType)? {
        #if os(iOS)
        let pb = UIPasteboard.general
        if let pdf = pb.data(forPasteboardType: UTType.pdf.identifier) { return (pdf, "Pasted.pdf", .pdf) }
        for type in [UTType.png, .jpeg, .heic, .image] {
            if let data = pb.data(forPasteboardType: type.identifier) { return (data, "Pasted image", type) }
        }
        if let image = pb.image, let data = image.pngData() { return (data, "Pasted image", .png) }
        #elseif os(macOS)
        let pb = NSPasteboard.general
        if let pdf = pb.data(forType: .pdf) { return (pdf, "Pasted.pdf", .pdf) }
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) { return (data, "Pasted image", .image) }
        #endif
        return nil
    }

    static func copy(_ s: String) {
        #if os(iOS)
        UIPasteboard.general.string = s
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #endif
    }
}

extension View {
    /// No auto-capitalization / autocorrect (for emails, usernames, servers).
    func plainInput() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        self.autocorrectionDisabled()
        #endif
    }

    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

extension Color {
    /// Filled buttons with white text. Not `accentColor`: the app tint is `.primary`,
    /// which turns white in dark mode (white text on white).
    static let brand = Color(red: 0.04, green: 0.52, blue: 1.0)
}

// MARK: - Soft scroll edges

extension View {
    /// Content fades out near the edges instead of being cut off (like iOS system bars).
    func softEdges(top: CGFloat = 0, bottom: CGFloat = 0, leading: CGFloat = 0, trailing: CGFloat = 0) -> some View {
        mask {
            ZStack {
                VStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.35), location: 0.4), .init(color: .black, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: top)
                    Rectangle()
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.35), location: 0.6), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: bottom)
                }
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: leading)
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: trailing)
                    }
                }
            }
            .ignoresSafeArea()
        }
    }
}
