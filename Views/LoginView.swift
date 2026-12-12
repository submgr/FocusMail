import SwiftUI

struct LoginView: View {
    @Environment(MailStore.self) private var store

    @State private var email = ""
    @State private var password = ""
    @State private var server = ""
    @State private var username = ""
    @State private var showAdvanced = false
    @State private var isConnecting = false
    @State private var error: String?

    private var suggestedServer: String {
        guard let domain = email.split(separator: "@").last, email.contains("@"), !domain.isEmpty else {
            return "mail.company.com"
        }
        return "mail.\(domain)"
    }

    private var canSubmit: Bool {
        email.contains("@") && !password.isEmpty && !server.trimmingCharacters(in: .whitespaces).isEmpty && !isConnecting
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 40)
                AppLogo(size: 56)
                VStack(spacing: 6) {
                    Text(L("Welcome to Focus Mail")).font(.title.weight(.bold))
                    Text(L("Connect your Exchange mailbox")).foregroundStyle(.secondary)
                }

                VStack(spacing: 12) {
                    input("Email", systemImage: "envelope", text: $email)
                    HStack(spacing: 10) {
                        Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 20)
                        SecureField(L("Password"), text: $password)
                    }
                    .inputStyle()
                    input("Server, e.g. \(suggestedServer)", systemImage: "server.rack", text: $server)

                    DisclosureGroup(L("Advanced"), isExpanded: $showAdvanced) {
                        VStack(alignment: .leading, spacing: 8) {
                            input("Username (DOMAIN\\user)", systemImage: "person", text: $username)
                            Text(L("Leave empty to log in with your email. If login fails, try DOMAIN\\username. You can also paste the full EWS address as the server, e.g. https://mail.company.com/EWS/Exchange.asmx"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 8)
                    }
                    .font(.subheadline)
                    .tint(.primary)
                }

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                    DisclosureGroup(L("Show connection details")) {
                        let lines = store.log.suffix(15).map(\.text).joined(separator: "\n")
                        VStack(alignment: .leading, spacing: 8) {
                            Text(lines)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button(L("Copy details")) { Clipboard.copy(lines) }
                                .font(.caption.weight(.medium))
                        }
                        .padding(.top, 6)
                    }
                    .font(.footnote)
                    .tint(.primary)
                }

                Button(action: connect) {
                    ZStack {
                        Text(L("Continue")).opacity(isConnecting ? 0 : 1)
                        if isConnecting { ProgressView().tint(.white) }
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.background)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Color.primary.opacity(canSubmit || isConnecting ? 1 : 0.3), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)

                Text(L("Your password stays in this device's Keychain and is sent only to your Exchange server."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func input(_ placeholder: String, systemImage: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage).foregroundStyle(.secondary).frame(width: 20)
            TextField(placeholder, text: text).plainInput()
        }
        .inputStyle()
    }

    private func connect() {
        error = nil
        isConnecting = true
        Task {
            do {
                try await store.signIn(email: email, username: username, server: server, password: password)
            } catch {
                self.error = error.localizedDescription
            }
            isConnecting = false
        }
    }
}

private extension View {
    func inputStyle() -> some View {
        self
            .padding(.horizontal, 14)
            .frame(height: 50)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.15)))
    }
}
