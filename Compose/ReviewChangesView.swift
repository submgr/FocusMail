import SwiftUI

/// Shows AI edits block by block. For each change: ✓ accept, ✕ reject, ✎ ask for a different version.
/// Undecided changes count as accepted when applying.
struct ReviewChangesView: View {
    @Environment(MailStore.self) private var store
    @Binding var changes: [BlockChange]
    let email: [EmailBlock]
    let onApply: () -> Void
    let onCancel: () -> Void

    @State private var askingFor: UUID?
    @State private var instruction = ""
    @State private var revising: UUID?

    private var editCount: Int { changes.filter { $0.kind != .same }.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(AIGlow.linear)
                Text(countText(editCount, ("suggested change", "suggested changes"), ("предложенная правка", "предложенные правки", "предложенных правок"))).font(.headline)
                Spacer()
                Button(L("Accept all")) { setAll(.accepted) }.font(.footnote.weight(.medium))
                Button(L("Reject all")) { setAll(.rejected) }.font(.footnote.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()

            ScrollView {
                VStack(spacing: 10) {
                    ForEach($changes) { $change in
                        row($change)
                    }
                }
                .padding(16)
            }

            HStack(spacing: 10) {
                Button(role: .cancel, action: onCancel) {
                    Text(L("Discard")).frame(maxWidth: .infinity).padding(.vertical, 12)
                        .overlay(Capsule().stroke(Color.primary.opacity(0.2)))
                }
                Button(action: onApply) {
                    Text(L("Apply")).font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                        .foregroundStyle(.background)
                        .background(Color.primary, in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .padding(16)
            .background(.bar)
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ change: Binding<BlockChange>) -> some View {
        let c = change.wrappedValue
        if c.kind == .same, let block = c.old {
            Text(markdown(block.summary))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(label(c), systemImage: (c.new ?? c.old)?.type.icon ?? "pencil")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    decisionButtons(change)
                }
                if let old = c.old, c.kind != .added {
                    blockText(old, removed: true, dimmed: c.decision == .accepted)
                }
                if let new = c.new, c.kind != .removed {
                    blockText(new, removed: false, dimmed: c.decision == .rejected)
                }
                if revising == c.id {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L("Rewriting…")).font(.caption).foregroundStyle(.secondary)
                    }
                } else if askingFor == c.id {
                    HStack(spacing: 8) {
                        TextField(L("What should change? e.g. shorter, more formal"), text: $instruction)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { revise(change) }
                        Button { revise(change) } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.title2)
                        }
                        .buttonStyle(.plain)
                        .disabled(instruction.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(borderColor(c), lineWidth: 1.2))
        }
    }

    private func label(_ c: BlockChange) -> String {
        let type = (c.new ?? c.old)?.type.title ?? ""
        switch c.kind {
        case .modified: return "Changed · \(type)"
        case .added: return "Added · \(type)"
        case .removed: return "Removed · \(type)"
        case .same: return type
        }
    }

    private func borderColor(_ c: BlockChange) -> Color {
        switch c.decision {
        case .accepted: .green.opacity(0.6)
        case .rejected: .red.opacity(0.5)
        case .pending: Color.primary.opacity(0.1)
        }
    }

    private func blockText(_ block: EmailBlock, removed: Bool, dimmed: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: removed ? "minus" : "plus")
                .font(.caption.weight(.bold))
                .foregroundStyle(removed ? .red : .green)
                .padding(.top, 3)
            Text(markdown(block.summary.isEmpty ? "(empty)" : block.summary))
                .font(.callout)
                .strikethrough(removed, color: .red.opacity(0.6))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background((removed ? Color.red : Color.green).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .opacity(dimmed ? 0.4 : 1)
    }

    private func decisionButtons(_ change: Binding<BlockChange>) -> some View {
        let c = change.wrappedValue
        return HStack(spacing: 6) {
            circleButton("checkmark", tint: .green, active: c.decision == .accepted) {
                change.wrappedValue.decision = c.decision == .accepted ? .pending : .accepted
            }
            circleButton("xmark", tint: .red, active: c.decision == .rejected) {
                change.wrappedValue.decision = c.decision == .rejected ? .pending : .rejected
            }
            if c.kind != .removed {
                circleButton("pencil", tint: .orange, active: askingFor == c.id) {
                    askingFor = askingFor == c.id ? nil : c.id
                    instruction = ""
                }
            }
        }
    }

    private func circleButton(_ icon: String, tint: Color, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(active ? .white : tint)
                .frame(width: 30, height: 30)
                .background(active ? tint : tint.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Actions

    private func setAll(_ decision: BlockChange.Decision) {
        for i in changes.indices where changes[i].kind != .same {
            changes[i].decision = decision
        }
    }

    private func revise(_ change: Binding<BlockChange>) {
        let c = change.wrappedValue
        guard let block = c.new ?? c.old else { return }
        let text = instruction
        revising = c.id
        askingFor = nil
        Task {
            do {
                let replacement = try await store.assistant.reviseBlock(block, instruction: text, email: email)
                guard let i = changes.firstIndex(where: { $0.id == c.id }), let first = replacement.first else { return }
                changes[i].new = first
                changes[i].kind = changes[i].old == nil ? .added : .modified
                changes[i].decision = .pending
                // Extra blocks become separate "added" changes right after.
                for (offset, extra) in replacement.dropFirst().enumerated() {
                    changes.insert(BlockChange(kind: .added, new: extra), at: i + 1 + offset)
                }
            } catch {
                store.banner = error.localizedDescription
            }
            revising = nil
        }
    }
}
