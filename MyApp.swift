import SwiftUI

@main
struct MyApp: App {
    @State private var store: MailStore
    @State private var contacts: ContactsStore
    @State private var planner: PlannerStore
    @State private var triage: TriageStore
    @State private var chats: ChatStore

    init() {
        let store = MailStore()
        _store = State(initialValue: store)
        _contacts = State(initialValue: ContactsStore(mail: store))
        _planner = State(initialValue: PlannerStore(mail: store))
        _triage = State(initialValue: TriageStore(mail: store))
        _chats = State(initialValue: ChatStore(mail: store))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .environment(contacts)
                .environment(planner)
                .environment(triage)
                .environment(chats)
                .tint(.primary)
                .task { await contacts.loadDeviceContacts() }
        }
    }
}
