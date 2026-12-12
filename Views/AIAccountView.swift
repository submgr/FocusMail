import SwiftUI

/// Settings → AI → Account: connect to your private AI server (PrivateServer/Chat.php).
struct AIAccountView: View {
    @Environment(MailStore.self) private var store

    @State private var url = ""
    @State private var token = ""
    @State private var streaming = true
    @State private var isConnecting = false
    @State private var error: String?

    var body: some View {
        Form {
            if let account = store.aiAccount {
                Section {
                    LabeledContent(L("Status")) {
                        Label(L("Connected"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    LabeledContent(L("Server"), value: account.url.host ?? account.url.absoluteString)
                    if let model = account.model {
                        LabeledContent(L("Model"), value: model)
                    }
                    Toggle(L("Stream replies"), isOn: Binding(
                        get: { account.streaming },
                        set: { store.setAIStreaming($0) }
                    ))
                } footer: {
                    Text(L("Turn streaming off if replies arrive broken or all at once. Some hosts buffer streams."))
                }
                Section {
                    LabeledContent(L("Sorting")) {
                        TextField(L("qwen/qwen3.8-flash"), text: Binding(get: { store.sortingModel }, set: { store.sortingModel = $0 }))
                            .multilineTextAlignment(.trailing)
                            .plainInput()
                    }
                    LabeledContent(L("Writing")) {
                        TextField(L("google/gemini-3.8-flash"), text: Binding(get: { store.writingModel }, set: { store.writingModel = $0 }))
                            .multilineTextAlignment(.trailing)
                            .plainInput()
                    }
                } header: {
                    Text(L("Models"))
                } footer: {
                    Text(L("Sorting runs in the background for every new email, so use a cheap model. Writing is for drafts and chat. Add both names to allowed_models in Config.php, otherwise your server uses its default model."))
                }
                Section {
                    Button(L("Disconnect"), role: .destructive) { store.disconnectAI() }
                }
            } else {
                Section {
                    TextField(L("https://example.com/PrivateServer/Chat.php"), text: $url)
                        .plainInput()
                        #if os(iOS)
                        .keyboardType(.URL)
                        #endif
                    SecureField(L("Token"), text: $token)
                    Toggle(L("Stream replies"), isOn: $streaming)
                } header: {
                    Text(L("Your AI server"))
                } footer: {
                    Text(L("Upload PrivateServer/Chat.php to your PHP host, set the token and API key at the top of the file, then enter its URL and token here. Emails you ask about are sent to your server and the AI provider it uses."))
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }

                Section {
                    Button(action: connect) {
                        HStack {
                            Text(L("Connect"))
                            if isConnecting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(url.isEmpty || token.isEmpty || isConnecting)
                }
            }
        }
        .navigationTitle(L("AI Account"))
        .inlineNavigationTitle()
    }

    private func connect() {
        error = nil
        isConnecting = true
        Task {
            do {
                try await store.connectAI(url: url, token: token, streaming: streaming)
                token = ""
            } catch {
                self.error = error.localizedDescription
            }
            isConnecting = false
        }
    }
}
