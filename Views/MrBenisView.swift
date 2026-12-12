import SwiftUI

/// Settings → Mr. Benis: the AI's name, the user's writing style, facts and instructions.
struct MrBenisView: View {
    @Environment(MailStore.self) private var store
    @State private var showOnboarding = false
    @State private var newFact = ""

    private var memory: Binding<AIMemory> {
        Binding(get: { store.memory }, set: { store.memory = $0 })
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Text(L("🎩")).font(.system(size: 52))
                    TextField(L("Name"), text: memory.assistantName)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .plainInput()
                    Text(L("Your email sidekick. Learns how you write, so replies sound like you, not like a robot."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                Button {
                    showOnboarding = true
                } label: {
                    HStack {
                        Label(L(store.memory.onboardingDone ? "Teach my style again" : "Teach my writing style"),
                              systemImage: "wand.and.stars")
                        Spacer()
                        if !store.memory.onboardingDone {
                            Text(L("2 min")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text(L("You'll answer two short emails: one official, one from a colleague you're friends with."))
            }

            Section {
                TextField(L("e.g. Always reply in Russian to Russian emails. Never use “Dear”. Keep it short."),
                          text: memory.instructions, axis: .vertical)
                    .lineLimit(3...10)
            } header: {
                Text(L("Instructions"))
            } footer: {
                Text(LF("%@ always follows these.", store.memory.assistantName))
            }

            Section {
                ForEach(store.memory.facts) { fact in
                    HStack(alignment: .firstTextBaseline) {
                        Text(fact.text)
                        Spacer()
                        if fact.learned {
                            Text(L("learned")).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { store.memory.facts.remove(atOffsets: $0) }
                HStack {
                    TextField(L("Add a fact (e.g. My manager is Anna)"), text: $newFact)
                        .onSubmit(addFact)
                    Button(L("Add"), action: addFact).disabled(newFact.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Toggle(L("Learn facts from chats"), isOn: memory.learnFacts)
            } header: {
                Text(LF("What %@ knows", store.memory.assistantName))
            } footer: {
                Text(L("Things like your role, team, projects and who's who. Swipe to delete."))
            }

            Section {
                if store.memory.samples.isEmpty {
                    Text(L("No samples yet")).foregroundStyle(.secondary)
                }
                ForEach(store.memory.samples.sorted { $0.date > $1.date }) { s in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(s.style.emoji) \(s.style.title)").font(.caption.weight(.semibold))
                            if s.pinned { Image(systemName: "pin.fill").font(.caption2) }
                            Spacer()
                            Text(s.date.text(date: .abbreviated, time: .omitted)).font(.caption2)
                        }
                        .foregroundStyle(.secondary)
                        Text(s.text).font(.subheadline).lineLimit(4)
                    }
                    .swipeActions {
                        Button(L("Delete"), role: .destructive) { store.memory.samples.removeAll { $0.id == s.id } }
                    }
                }
                Toggle(L("Learn from emails I send"), isOn: memory.learnFromSentEmails)
            } header: {
                Text(L("My writing"))
            } footer: {
                Text(L("Only text you wrote yourself is saved, never AI drafts. Stored on this device."))
            }

            Section {
                let people = Array(store.recentPeople.prefix(15))
                if people.isEmpty {
                    Text(L("People you email will show up here.")).foregroundStyle(.secondary)
                }
                ForEach(people, id: \.email) { person in
                    HStack(spacing: 10) {
                        Avatar(address: person, size: 30)
                        Text(person.name.isEmpty ? person.email : person.name).lineLimit(1)
                        Spacer()
                        Picker("", selection: styleBinding(for: person.email)) {
                            Text(L("Auto")).tag(WritingStyle?.none)
                            ForEach(WritingStyle.allCases) { Text("\($0.emoji) \($0.title)").tag(WritingStyle?.some($0)) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            } header: {
                Text(L("How I talk to people"))
            } footer: {
                Text(LF("Auto: %@ picks official or friendly based on how they write to you.", store.memory.assistantName))
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Slider(value: memory.playfulness, in: 0...1)
                    HStack {
                        Text(L("Professional")); Spacer(); Text(L("Kind")); Spacer(); Text(L("Playful"))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text("“\(BenisVoice.greeting(needs: 2, waiting: 1, promised: 1, tone: store.memory.tone))”")
                        .font(.subheadline)
                        .italic()
                        .padding(.top, 4)
                }
                .padding(.vertical, 4)
            } header: {
                Text(L("Personality"))
            }

            Section(L("Dictation")) {
                Picker(L("Language"), selection: memory.dictationLocale) {
                    Text(L("Same as app")).tag("")
                    Text(L("English")).tag("en-US")
                    Text(L("Русский")).tag("ru-RU")
                }
            }
        }
        .navigationTitle(store.memory.assistantName)
        .inlineNavigationTitle()
        .sheet(isPresented: $showOnboarding) {
            StyleOnboardingView()
        }
    }

    private func addFact() {
        store.memory.remember(newFact, learned: false)
        newFact = ""
    }

    private func styleBinding(for email: String) -> Binding<WritingStyle?> {
        Binding(get: { store.memory.contactStyles[email.lowercased()] },
                set: { store.memory.contactStyles[email.lowercased()] = $0 })
    }
}

// MARK: - Onboarding

/// "Reply to two emails" so the AI learns how the user really writes.
struct StyleOnboardingView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    enum Step: Int, CaseIterable { case intro, formal, casual, about, done }
    @State private var step: Step = .intro
    @State private var russian = AppLanguage.shared.isRussian
    @State private var formalReply = ""
    @State private var casualReply = ""
    @State private var about = ""
    @FocusState private var focused: Bool

    private struct Sample { let name, role, subject, body: String }

    private var formalSample: Sample {
        russian
            ? Sample(name: "Елена Иванова", role: "Руководитель отдела закупок", subject: "Подтверждение сроков поставки",
                     body: "Добрый день!\n\nПрошу подтвердить, что поставка по договору № 47/2 будет выполнена до 15 числа. Нам необходимо согласовать график приёмки.\n\nС уважением,\nЕлена Иванова")
            : Sample(name: "Elena Ivanova", role: "Head of Procurement", subject: "Delivery date confirmation",
                     body: "Good afternoon,\n\nCould you please confirm that the delivery under contract No. 47/2 will be completed by the 15th? We need to agree on the acceptance schedule.\n\nKind regards,\nElena Ivanova")
    }

    private var casualSample: Sample {
        russian
            ? Sample(name: "Макс", role: "Коллега", subject: "обед?",
                     body: "Йо! Идём сегодня на обед в 13? И скинь плиз ту презу со вчерашней встречи 🙏")
            : Sample(name: "Max", role: "Colleague", subject: "lunch?",
                     body: "yo! lunch at 1 today? also pls send me that deck from yesterday's meeting 🙏")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: Double(step.rawValue), total: Double(Step.allCases.count - 1))
                    .tint(.primary)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                ScrollView {
                    content
                        .padding(20)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                footer
            }
            .navigationTitle("")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Close")) { dismiss() } }
                if step == .formal || step == .casual {
                    ToolbarItem(placement: .primaryAction) {
                        Picker(L("Language"), selection: $russian) {
                            Text(L("EN")).tag(false)
                            Text(L("RU")).tag(true)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .intro:
            VStack(spacing: 14) {
                Text(L("🎩")).font(.system(size: 64)).padding(.top, 30)
                Text(LF("Hi, I'm %@", store.memory.assistantName)).font(.title.weight(.bold))
                Text(L("I'll write emails for you. To make them sound like **you**, not like AI, reply to two short emails the way you normally would.\n\nNo need to be perfect. Typos are fine, they're you. 😉"))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        case .formal:
            replyPage(title: L("👔 An official email"), hint: L("Reply like you would to someone important you don't know well."),
                      sample: formalSample, text: $formalReply)
        case .casual:
            replyPage(title: L("😎 A friendly colleague"), hint: L("Reply like you would to a work friend."),
                      sample: casualSample, text: $casualReply)
        case .about:
            VStack(alignment: .leading, spacing: 12) {
                Text(L("A bit about you")).font(.title2.weight(.bold))
                Text(L("Your role, team, what you work on, people you email a lot. Optional, but it helps me answer better."))
                    .foregroundStyle(.secondary)
                editor($about, placeholder: russian ? "Я менеджер проектов в …, руковожу командой из 5 человек…" : "I'm a project manager at …, I lead a team of 5…")
            }
        case .done:
            VStack(spacing: 14) {
                Text(L("🎉")).font(.system(size: 64)).padding(.top, 30)
                Text(L("Got it!")).font(.title.weight(.bold))
                Text(LF("I'll keep learning from emails you write yourself. You can change everything in Settings → %@.", store.memory.assistantName))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func replyPage(title: String, hint: String, sample: Sample, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.weight(.bold))
            Text(hint).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Avatar(address: MailAddress(name: sample.name, email: ""), size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(sample.name).font(.subheadline.weight(.semibold))
                        Text(sample.role).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(sample.subject).font(.subheadline.weight(.semibold))
                Text(sample.body).font(.subheadline)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            editor(text, placeholder: russian ? "Ваш ответ…" : "Your reply…")
        }
    }

    private func editor(_ text: Binding<String>, placeholder: String) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(placeholder, text: text, axis: .vertical)
                .lineLimit(4...12)
                .focused($focused)
                .plainInput()
            DictationButton(text: text, size: 34)
        }
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.primary.opacity(0.15)))
    }

    private var canContinue: Bool {
        switch step {
        case .formal: formalReply.trimmingCharacters(in: .whitespacesAndNewlines).count >= 5
        case .casual: casualReply.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
        default: true
        }
    }

    private var footer: some View {
        HStack {
            if step != .intro && step != .done {
                Button(L("Back")) { withAnimation { step = Step(rawValue: step.rawValue - 1)! } }
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                next()
            } label: {
                Text(L(step == .done ? "Done" : step == .intro ? "Let's go" : step == .about && about.isEmpty ? "Skip" : "Continue"))
                    .font(.headline)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .foregroundStyle(.background)
                    .background(Color.primary.opacity(canContinue ? 1 : 0.3), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canContinue)
        }
        .padding(20)
    }

    private func next() {
        focused = false
        switch step {
        case .about: save()
        case .done: dismiss(); return
        default: break
        }
        withAnimation { step = Step(rawValue: step.rawValue + 1)! }
    }

    private func save() {
        var memory = store.memory
        // Replace earlier onboarding answers.
        memory.samples.removeAll { $0.pinned }
        let f = formalSample, c = casualSample
        memory.samples.append(WritingSample(style: .formal, context: "\(f.name), \(f.role): \(f.body.snippet(150))",
                                            text: formalReply.trimmingCharacters(in: .whitespacesAndNewlines), pinned: true))
        memory.samples.append(WritingSample(style: .casual, context: "\(c.name), \(c.role): \(c.body.snippet(150))",
                                            text: casualReply.trimmingCharacters(in: .whitespacesAndNewlines), pinned: true))
        let aboutText = about.trimmingCharacters(in: .whitespacesAndNewlines)
        if !aboutText.isEmpty { memory.remember(aboutText, learned: false) }
        memory.onboardingDone = true
        store.memory = memory
    }
}
