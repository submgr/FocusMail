import SwiftUI

/// "To / Cc" field: chosen people as chips with avatars, live suggestions from
/// recent people, device Contacts and the company directory.
struct RecipientField: View {
    @Environment(ContactsStore.self) private var contacts
    let label: String
    @Binding var recipients: [MailAddress]
    /// Text being typed (the parent also sends it if it's a valid address).
    @Binding var pending: String

    @State private var remote: [ContactSuggestion] = []
    @State private var searching = false
    @FocusState private var focused: Bool

    private var chosen: Set<String> { Set(recipients.map { $0.email.lowercased() }) }

    private var suggestions: [ContactSuggestion] {
        let local = contacts.localMatches(pending, excluding: chosen)
        let localIDs = Set(local.map(\.id))
        return Array((local + remote.filter { !localIDs.contains($0.id) }).prefix(8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 52, alignment: .leading)
                FlowLayout(spacing: 6) {
                    ForEach(recipients, id: \.email) { person in
                        chip(person)
                    }
                    TextField(recipients.isEmpty ? L("Name or email") : "", text: $pending)
                        .plainInput()
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        #endif
                        .focused($focused)
                        .frame(minWidth: 120)
                        .onSubmit { commitPending() }
                        .onChange(of: pending) {
                            if let last = pending.last, ",; ".contains(last) { commitPending() }
                        }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if focused && !suggestions.isEmpty {
                suggestionList
            }
        }
        .onChange(of: focused) { if !focused { commitPending() } }
        .task(id: pending) {
            // Company directory search, debounced.
            let query = pending.trimmingCharacters(in: .whitespaces)
            guard query.count >= 2 else { remote = []; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            searching = true
            let found = await contacts.directoryMatches(query, excluding: chosen)
            if !Task.isCancelled { remote = found }
            searching = false
        }
    }

    private func chip(_ person: MailAddress) -> some View {
        Button {
            recipients.removeAll { $0.email.lowercased() == person.email.lowercased() }
        } label: {
            HStack(spacing: 6) {
                Avatar(address: person, size: 22)
                Text(person.name.isEmpty ? person.email : person.name)
                    .font(.subheadline)
                    .lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .padding(.leading, 3)
            .padding(.trailing, 10)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.07), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var suggestionList: some View {
        VStack(spacing: 0) {
            ForEach(suggestions) { s in
                Button { add(s.address) } label: {
                    HStack(spacing: 12) {
                        Avatar(address: s.address, size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.address.name.isEmpty ? s.address.email : s.address.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            if !s.address.name.isEmpty {
                                Text(s.address.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text(L(s.source.rawValue))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if searching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("Searching company directory…")).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
        }
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.03))
    }

    private func add(_ person: MailAddress) {
        if !chosen.contains(person.email.lowercased()) {
            recipients.append(person)
        }
        pending = ""
        remote = []
    }

    /// Typed "anna@corp.com," → chip.
    private func commitPending() {
        let parts = pending.split(whereSeparator: { ",; \n".contains($0) }).map(String.init)
        var leftover: [String] = []
        for p in parts {
            if p.contains("@"), p.contains(".") {
                // Use the known name if we have this person.
                let known = contacts.localMatches(p, excluding: chosen).first { $0.address.email.lowercased() == p.lowercased() }
                add(known?.address ?? MailAddress(name: "", email: p))
            } else {
                leftover.append(p)
            }
        }
        pending = leftover.joined(separator: " ")
    }
}

/// Wraps children onto new lines (for recipient chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            // The text field (last) stretches to fill the rest of the line.
            if index == subviews.count - 1 {
                if x > bounds.minX && x + size.width > bounds.maxX {
                    x = bounds.minX; y += rowHeight + spacing; rowHeight = 0
                }
                size.width = bounds.maxX - x
            } else if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX; y += rowHeight + spacing; rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
