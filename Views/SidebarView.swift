import SwiftUI

/// Like ChatGPT's chat history, but the "chats" are your emails.
struct SidebarView: View {
    @Environment(MailStore.self) private var store
    let route: Route
    let onSelect: (Route) -> Void
    let onCompose: () -> Void
    let onSettings: () -> Void

    enum Filter: String, CaseIterable { case all = "All", unread = "Unread", urgent = "Urgent" }
    @State private var filter: Filter = .all
    @State private var search = ""

    @State private var showSearch = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                header
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        filterChips.padding(.top, 4).padding(.bottom, 6)
                        if store.messages.isEmpty {
                            emptyState
                        }
                        ForEach(sections, id: \.title) { section in
                            Text(L(section.title))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.top, 16)
                                .padding(.bottom, 2)
                            ForEach(section.items) { row in
                                mailRow(row)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 96)   // room for the floating buttons
                }
                .scrollDismissesKeyboard(.interactively)
                .contentMargins(.top, 10, for: .scrollContent)
                .softEdges(top: 26, bottom: 90)
                .refreshable { await store.refresh() }
            }
            bottomBar
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                folderMenu
                Spacer()
                if store.isRefreshing { ProgressView().controlSize(.small) }
            }
            if showSearch {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("Search mail"), text: $search)
                        .plainInput()
                        .focused($searchFocused)
                    Button {
                        search = ""
                        withAnimation(.snappy) { showSearch = false }
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var folderMenu: some View {
        Menu {
            ForEach(MailFolder.allCases) { f in
                Button {
                    Task { await store.selectFolder(f) }
                } label: {
                    Label(f.title, systemImage: f.icon)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(store.folder.title).font(.largeTitle.weight(.bold))
                Image(systemName: "chevron.down").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                if store.folder == .inbox, store.unreadInbox > 0 {
                    Text("\(store.unreadInbox)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 2)
                }
            }
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }

    /// Floating "New" button + search / settings pill, like ChatGPT.
    private var bottomBar: some View {
        HStack {
            Button(action: onCompose) {
                Label(L("New"), systemImage: "square.and.pencil")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .foregroundStyle(.white)
                    .background(Color.brand.gradient, in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            Spacer()
            HStack(spacing: 4) {
                IconButton(systemName: "magnifyingglass") {
                    withAnimation(.snappy) { showSearch.toggle() }
                    searchFocused = showSearch
                    if !showSearch { search = "" }
                }
                IconButton(systemName: "gearshape", action: onSettings)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private var filterChips: some View {
        HStack(spacing: 6) {
            ForEach(Filter.allCases, id: \.self) { f in
                Button { filter = f } label: {
                    Text(L(f.rawValue))
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(filter == f ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
                        .background(filter == f ? Color.primary : Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
    }

    private var emptyState: some View {
        Text(L(store.isRefreshing ? "Loading…" : "No messages"))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
    }

    // MARK: Rows

    private func mailRow(_ row: ConversationRow) -> some View {
        let m = row.message
        let selected = route == .mail(m.id)
        let priority = store.priority(of: m)
        let person = store.folder.showsRecipients ? m.to.first : m.from
        let who = store.folder.showsRecipients ? "To: \(m.displayTo)" : m.senderName
        let preview = m.preview   // already plain text; cleaning here would run on every redraw

        return Button { onSelect(.mail(m.id)) } label: {
            HStack(alignment: .top, spacing: 12) {
                SenderLogo(address: person, size: 40)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(who)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if row.count > 1 {
                            Text("· \(row.count)").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        if m.hasAttachments {
                            Image(systemName: "paperclip").font(.caption2).foregroundStyle(.secondary)
                        }
                        if priority == .urgent {
                            Image(systemName: "flame.fill").font(.caption2).foregroundStyle(.red)
                        }
                        Text(m.received.mailTimestamp).font(.footnote).foregroundStyle(.secondary)
                        if row.hasUnread {
                            Circle().fill(Color.blue).frame(width: 8, height: 8)
                        }
                    }
                    Text(m.displaySubject)
                        .font(.body.weight(row.hasUnread ? .semibold : .regular))
                        .lineLimit(1)
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(selectedBackground(selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(L(m.isRead ? "Mark as unread" : "Mark as read"),
                   systemImage: m.isRead ? "envelope.badge" : "envelope.open") {
                Task { await store.setRead(!m.isRead, id: m.id) }
            }
            Button(L("Delete"), systemImage: "trash", role: .destructive) {
                Task { await store.delete(m.id) }
            }
        }
    }

    private func selectedBackground(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(selected ? Color.primary.opacity(0.08) : .clear)
    }

    // MARK: Grouping

    private var filtered: [MailMessage] {
        store.messages.filter { m in
            switch filter {
            case .all: true
            case .unread: !m.isRead
            case .urgent: store.priority(of: m) == .urgent
            }
        }.filter { m in
            search.isEmpty
                || m.subject.localizedCaseInsensitiveContains(search)
                || m.senderName.localizedCaseInsensitiveContains(search)
                || m.preview.localizedCaseInsensitiveContains(search)
        }
    }

    struct ConversationRow: Identifiable {
        var message: MailMessage   // newest email of the conversation
        var count: Int
        var hasUnread: Bool
        var id: String { message.id }
    }

    /// One row per conversation (messages are already newest-first).
    private var conversations: [ConversationRow] {
        var rows: [ConversationRow] = []
        var index: [String: Int] = [:]
        for m in filtered {
            if !m.conversationId.isEmpty, let i = index[m.conversationId] {
                rows[i].count += 1
                if !m.isRead { rows[i].hasUnread = true }
            } else {
                if !m.conversationId.isEmpty { index[m.conversationId] = rows.count }
                rows.append(ConversationRow(message: m, count: 1, hasUnread: !m.isRead))
            }
        }
        return rows
    }

    private var sections: [(title: String, items: [ConversationRow])] {
        let cal = Calendar.current
        let now = Date()
        let order = ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"]
        var groups: [String: [ConversationRow]] = [:]
        for row in conversations {
            let m = row.message
            let key: String
            if cal.isDateInToday(m.received) { key = "Today" }
            else if cal.isDateInYesterday(m.received) { key = "Yesterday" }
            else if m.received > now.addingTimeInterval(-7 * 86400) { key = "Previous 7 days" }
            else if m.received > now.addingTimeInterval(-30 * 86400) { key = "Previous 30 days" }
            else { key = "Older" }
            groups[key, default: []].append(row)
        }
        return order.compactMap { key in groups[key].map { (key, $0) } }
    }
}
