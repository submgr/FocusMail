import SwiftUI

/// English / Russian inline (Wrapped has lots of one-off playful lines).
private func tr(_ en: String, _ ru: String) -> String { AppLanguage.shared.isRussian ? ru : en }

// MARK: - Stats (computed on the device, no AI)

struct WrappedStats {
    var from: Date
    var to: Date
    var received = 0
    var sent = 0
    var handledForYou = 0
    var resolved = 0
    var needsYou = 0
    var topPerson: MailAddress?
    var topPersonCount = 0
    var busiestDay: Date?
    var busiestDayCount = 0
    /// Median minutes from their email to your reply.
    var replyMinutes: Int?
    var nightEmails = 0
    var mostOpenedSubject: String?
    var mostOpenedCount = 0
    var meetings = 0
    var meetingHours = 0.0
    var chatMessages = 0
    var isSample = false

    @MainActor
    static func make(triage: TriageStore, planner: PlannerStore, chats: ChatStore, now: Date = .now) -> WrappedStats {
        let cal = Calendar.current
        let from = cal.date(byAdding: .day, value: -7, to: now)!
        var s = WrappedStats(from: from, to: now)
        let inWeek = { (d: Date) in d > from && d <= now }

        let sentIDs = Set(triage.sent.map(\.id))
        let incoming = triage.inbox.filter { inWeek($0.received) && !sentIDs.contains($0.id) }
        let sent = triage.sent.filter { inWeek($0.received) }
        s.received = incoming.count
        s.sent = sent.count
        s.handledForYou = triage.handled.filter { inWeek($0.received) }.count
        s.resolved = triage.items(.resolved).filter { inWeek($0.message.received) }.count
        s.needsYou = triage.items(.decision).count

        // Who wrote to you most (people only, not robots).
        let robots = Set(triage.handled.map(\.id))
        var byPerson: [String: (MailAddress, Int)] = [:]
        for m in incoming where !robots.contains(m.id) {
            guard let f = m.from, !f.email.isEmpty else { continue }
            let key = f.email.lowercased()
            byPerson[key] = (f, (byPerson[key]?.1 ?? 0) + 1)
        }
        if let top = byPerson.values.max(by: { $0.1 < $1.1 }) { s.topPerson = top.0; s.topPersonCount = top.1 }

        // Busiest day.
        let byDay = Dictionary(grouping: incoming) { cal.startOfDay(for: $0.received) }
        if let busiest = byDay.max(by: { $0.value.count < $1.value.count }) {
            s.busiestDay = busiest.key; s.busiestDayCount = busiest.value.count
        }

        // Reply speed: their last email before your reply, same conversation.
        var delays: [Double] = []
        for reply in sent where !reply.conversationId.isEmpty {
            if let theirs = triage.inbox
                .filter({ $0.conversationId == reply.conversationId && $0.received < reply.received && !sentIDs.contains($0.id) })
                .max(by: { $0.received < $1.received }) {
                let minutes = reply.received.timeIntervalSince(theirs.received) / 60
                if minutes < 7 * 24 * 60 { delays.append(minutes) }
            }
        }
        if !delays.isEmpty { s.replyMinutes = Int(delays.sorted()[delays.count / 2].rounded()) }

        s.nightEmails = sent.filter { let h = cal.component(.hour, from: $0.received); return h >= 22 || h < 6 }.count

        // The email you kept opening.
        let all = Dictionary((triage.inbox + triage.sent).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let most = triage.openCounts.filter({ all[$0.key] != nil }).max(by: { $0.value < $1.value }), most.value >= 2 {
            s.mostOpenedSubject = all[most.key]?.displaySubject
            s.mostOpenedCount = most.value
        }

        let meetings = planner.events.filter { !$0.isAllDay && $0.blocksTime && inWeek($0.start) }
        s.meetings = meetings.count
        s.meetingHours = DayPlan.busyTime(meetings) / 3600
        s.chatMessages = chats.lines.filter { $0.mine && inWeek($0.date) }.count
        return s
    }

    /// For demos and empty mailboxes.
    static func sample(now: Date = .now) -> WrappedStats {
        let cal = Calendar.current
        var s = WrappedStats(from: cal.date(byAdding: .day, value: -7, to: now)!, to: now)
        s.received = 214; s.sent = 37; s.handledForYou = 96; s.resolved = 18; s.needsYou = 3
        s.topPerson = MailAddress(name: tr("Anna Petrova", "Анна Петрова"), email: "anna@example.com"); s.topPersonCount = 23
        s.busiestDay = cal.date(byAdding: .day, value: -3, to: now); s.busiestDayCount = 58
        s.replyMinutes = 47; s.nightEmails = 4
        s.mostOpenedSubject = tr("Q3 budget — need your decision", "Бюджет на Q3 — нужно ваше решение"); s.mostOpenedCount = 7
        s.meetings = 14; s.meetingHours = 11.5; s.chatMessages = 52
        s.isSample = true
        return s
    }

    // MARK: Persona

    struct Persona { let emoji: String; let title: String; let line: String }

    func persona(_ tone: BenisTone) -> Persona {
        let playful = tone == .playful
        if received > 0 && sent == 0 {
            return Persona(emoji: "👻", title: tr("The Ghost", "Призрак"),
                           line: playful ? tr("Read everything. Answered nothing. Mysterious.", "Всё прочитал. Ни на что не ответил. Загадочно.")
                                         : tr("A quiet week: lots read, nothing sent.", "Тихая неделя: много прочитано, ничего не отправлено."))
        }
        if mostOpenedCount >= 5 {
            return Persona(emoji: "🌀", title: tr("The Overthinker", "Перечитыватель"),
                           line: playful ? tr("You opened one email \(mostOpenedCount) times. It's still there. Waiting.", "Одно письмо ты открыл \(mostOpenedCount) раз. Оно всё ещё ждёт.")
                                         : tr("One email got a lot of attention. Maybe answer it today?", "Одно письмо получило много внимания. Может, ответить сегодня?"))
        }
        if nightEmails >= 3 {
            return Persona(emoji: "🦉", title: tr("Night Owl", "Сова"),
                           line: playful ? tr("Your best emails happen after 10 pm. Your sleep disagrees.", "Лучшие письма ты пишешь после 22:00. Сон с этим не согласен.")
                                         : tr("Several emails sent late at night. Try scheduling them.", "Несколько писем отправлено поздно ночью. Попробуй отложенную отправку."))
        }
        if meetings >= 12 {
            return Persona(emoji: "🎤", title: tr("Meeting Survivor", "Выживший на встречах"),
                           line: playful ? tr("\(meetings) meetings. You deserve a medal and a nap.", "\(meetings) встреч. Тебе положена медаль и сон.")
                                         : tr("A meeting-heavy week. Protect some focus time.", "Неделя, полная встреч. Защити время для фокуса."))
        }
        if let replyMinutes, replyMinutes <= 30, sent >= 3 {
            return Persona(emoji: "⚡️", title: tr("Speed Replier", "Молния"),
                           line: playful ? tr("Faster than people expect. Sometimes faster than you think.", "Быстрее, чем от тебя ждут. Иногда быстрее, чем ты думаешь.")
                                         : tr("Quick replies all week. People notice.", "Быстрые ответы всю неделю. Это замечают."))
        }
        if needsYou == 0 {
            return Persona(emoji: "🧘", title: tr("Inbox Zen", "Дзен входящих"),
                           line: playful ? tr("Nothing needs you. Suspiciously calm.", "Ничего от тебя не ждут. Подозрительно спокойно.")
                                         : tr("Nothing is waiting for you. Well done.", "Ничего не ждёт твоего ответа. Отлично."))
        }
        return Persona(emoji: "🛠️", title: tr("Steady Operator", "Надёжный оператор"),
                       line: playful ? tr("Not flashy. Gets it done. Respect.", "Без лишнего шума. Просто делаешь. Уважение.")
                                     : tr("A solid, steady week.", "Ровная, надёжная неделя."))
    }

    var replyText: String? {
        guard let m = replyMinutes else { return nil }
        if m < 60 { return tr("\(m) min", "\(m) мин") }
        let h = Double(m) / 60
        return h < 24 ? tr("\(h.formatted(.number.precision(.fractionLength(0...1)))) h", "\(h.formatted(.number.precision(.fractionLength(0...1)))) ч")
                      : tr("\(Int(h / 24)) d", "\(Int(h / 24)) дн")
    }

    var rangeText: String {
        "\(from.formatted(.dateTime.locale(AppLanguage.shared.locale).day().month(.abbreviated))) – \(to.formatted(.dateTime.locale(AppLanguage.shared.locale).day().month(.abbreviated)))"
    }
}

// MARK: - Look: palettes, warp streaks, grain

struct WrapPalette {
    /// Glow at the edges (the centre stays dark).
    var base: Color
    var streaks: [Color]
    /// Text color.
    var ink: Color

    static let violet = WrapPalette(base: Color(red: 0.22, green: 0.16, blue: 0.52),
                                    streaks: [Color(red: 0.48, green: 0.42, blue: 1.0), Color(red: 0.62, green: 0.9, blue: 0.42)],
                                    ink: Color(red: 0.70, green: 0.66, blue: 1.0))
    static let ember = WrapPalette(base: Color(red: 0.45, green: 0.12, blue: 0.06),
                                   streaks: [Color(red: 1.0, green: 0.55, blue: 0.2), Color(red: 1.0, green: 0.3, blue: 0.5)],
                                   ink: Color(red: 1.0, green: 0.74, blue: 0.58))
    static let ocean = WrapPalette(base: Color(red: 0.03, green: 0.2, blue: 0.38),
                                   streaks: [Color(red: 0.3, green: 0.85, blue: 1.0), Color(red: 0.35, green: 0.45, blue: 1.0)],
                                   ink: Color(red: 0.6, green: 0.88, blue: 1.0))
    static let lime = WrapPalette(base: Color(red: 0.07, green: 0.3, blue: 0.16),
                                  streaks: [Color(red: 0.75, green: 1.0, blue: 0.3), Color(red: 0.2, green: 0.85, blue: 0.7)],
                                  ink: Color(red: 0.8, green: 1.0, blue: 0.55))
    static let rose = WrapPalette(base: Color(red: 0.4, green: 0.06, blue: 0.3),
                                  streaks: [Color(red: 1.0, green: 0.38, blue: 0.72), Color(red: 0.6, green: 0.4, blue: 1.0)],
                                  ink: Color(red: 1.0, green: 0.7, blue: 0.88))
    static let gold = WrapPalette(base: Color(red: 0.38, green: 0.24, blue: 0.04),
                                  streaks: [Color(red: 1.0, green: 0.82, blue: 0.3), Color(red: 1.0, green: 0.5, blue: 0.25)],
                                  ink: Color(red: 1.0, green: 0.87, blue: 0.5))
}

/// Tiny deterministic random generator (same streaks every launch).
private struct SplitMix {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(UInt64(1) << 53)
    }
}

/// Light streaks flying out of a dark centre ("warp speed"), with film grain.
struct WarpBackground: View {
    var palette: WrapPalette
    var speed = 1.0
    /// Fixed moment (for still images).
    var frozen: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Streak { let angle, speed, phase, length, width: Double; let flip: Bool }
    /// Fewer, wider, softer streaks (comets rather than laser lines).
    private static let streaks: [Streak] = {
        var g = SplitMix(state: 2024)
        return (0..<22).map { i in
            Streak(angle: g.next() * 2 * .pi, speed: 0.05 + g.next() * 0.07, phase: g.next(),
                   length: 0.18 + g.next() * 0.3, width: 6 + g.next() * 11, flip: i % 2 == 0)
        }
    }()

    private static func paint(_ g: inout GraphicsContext, size: CGSize, t: Double, palette: WrapPalette, speed: Double) {
        let rect = CGRect(origin: .zero, size: size)
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let maxR = hypot(size.width, size.height) / 2
        g.fill(Path(rect), with: .color(Color(white: 0.07)))
        g.fill(Path(rect), with: .radialGradient(Gradient(colors: [.clear, palette.base.opacity(0.5), palette.base]),
                                                 center: c, startRadius: maxR * 0.2, endRadius: maxR * 1.05))
        // Wide haze around each comet…
        g.drawLayer { haze in
            haze.addFilter(.blur(radius: 18))
            strokes(&haze, c: c, maxR: maxR, t: t, palette: palette, speed: speed, widthScale: 2.4, alpha: 0.5)
        }
        // …and a soft body (still blurred, no hard edges, no white core).
        g.drawLayer { body in
            body.addFilter(.blur(radius: 3))
            strokes(&body, c: c, maxR: maxR, t: t, palette: palette, speed: speed, widthScale: 1.1, alpha: 1.0)
        }
    }

    private static func strokes(_ layer: inout GraphicsContext, c: CGPoint, maxR: Double, t: Double,
                                palette: WrapPalette, speed: Double, widthScale: Double, alpha: Double) {
        let first = palette.streaks[0], second = palette.streaks[palette.streaks.count > 1 ? 1 : 0]
        for s in streaks {
            let p = (t * s.speed * speed + s.phase).truncatingRemainder(dividingBy: 1)
            let r0 = pow(p, 1.8) * maxR * 1.2 + maxR * 0.05
            let r1 = r0 + s.length * maxR * (0.3 + p)
            let a = CGPoint(x: c.x + cos(s.angle) * r0, y: c.y + sin(s.angle) * r0)
            let b = CGPoint(x: c.x + cos(s.angle) * r1, y: c.y + sin(s.angle) * r1)
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            // Fade in from the centre, out near the very edge.
            let fade = min(1, p * 2.5) * min(1, (1 - p) * 4)
            let o = alpha * fade
            let (tail, head) = s.flip ? (first, second) : (second, first)
            layer.stroke(path, with: .linearGradient(
                Gradient(stops: [.init(color: tail.opacity(0), location: 0),
                                 .init(color: tail.opacity(o * 0.7), location: 0.45),
                                 .init(color: head.opacity(o), location: 0.85),
                                 .init(color: head.opacity(0), location: 1)]),
                startPoint: a, endPoint: b),
                style: StrokeStyle(lineWidth: s.width * (0.4 + p * 1.4) * widthScale, lineCap: .round))
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: frozen != nil || reduceMotion)) { (context: TimelineViewDefaultContext) in
            SwiftUI.Canvas { (g: inout GraphicsContext, size: CGSize) in
                let t: Double = frozen ?? (reduceMotion ? 8 : context.date.timeIntervalSinceReferenceDate)
                Self.paint(&g, size: size, t: t, palette: palette, speed: speed)
            }
        }
        .overlay(GrainOverlay())
        .drawingGroup()
    }
}

/// Static film grain on top of everything.
struct GrainOverlay: View {
    private static let noise: CGImage? = {
        let w = 160
        var g = SplitMix(state: 7)
        var bytes = [UInt8](repeating: 255, count: w * w * 4)
        for i in 0..<(w * w) {
            let v = UInt8(g.next() * 255)
            bytes[i * 4] = v; bytes[i * 4 + 1] = v; bytes[i * 4 + 2] = v
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: w, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    var body: some View {
        if let noise = Self.noise {
            Image(decorative: noise, scale: 2)
                .resizable(resizingMode: .tile)
                .blendMode(.overlay)
                .opacity(0.44)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Wide, heavy display type.
    func wrapTitle(_ size: CGFloat) -> some View {
        font(.system(size: size, weight: .black)).fontWidth(.expanded).minimumScaleFactor(0.5)
    }
}

// MARK: - Story

struct WrappedView: View {
    @Environment(TriageStore.self) private var triage
    @Environment(PlannerStore.self) private var planner
    @Environment(ChatStore.self) private var chats
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var useSample = false
    @State private var music = WrappedMusic()
    @AppStorage("wrappedMusicMuted") private var musicMuted = false
    @State private var page: Int? = 0
    /// Fractional story index that follows the finger (1.5 = halfway between 2nd and 3rd).
    @State private var progress: Double = 0
    @State private var height: CGFloat = 800
    @State private var shareImage: Image?

    private var stats: WrappedStats {
        let real = WrappedStats.make(triage: triage, planner: planner, chats: chats)
        return useSample || real.received == 0 ? .sample() : real
    }

    var body: some View {
        let s = stats
        let tone = store.memory.tone
        let slides = slides(s, tone)
        ZStack(alignment: .top) {
            // One background for the whole story: it morphs between slides as you swipe.
            StoryBackground(slides: slides, progress: progress)

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(slides.indices, id: \.self) { i in
                        slides[i].view
                            .environment(\.storyActive, page == i)
                            .containerRelativeFrame([.horizontal, .vertical])
                            .contentShape(Rectangle())
                            .onTapGesture(coordinateSpace: .local) { p in
                                // Tap top quarter → back, anywhere else → next.
                                let back = p.y < height / 4
                                guard i < slides.count - 1 || back else { return }
                                withAnimation(.smooth(duration: 0.6)) {
                                    page = max(0, min(slides.count - 1, i + (back ? -1 : 1)))
                                }
                            }
                            .scrollTransition(.interactive, axis: .vertical) { c, phase in
                                c.opacity(1 - abs(phase.value) * 0.9)
                                    .scaleEffect(1 - abs(phase.value) * 0.12)
                                    .blur(radius: abs(phase.value) * 10)
                            }
                            .id(i)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Double.self) { g in
                g.containerSize.height > 0 ? g.contentOffset.y / g.containerSize.height : 0
            } action: { _, value in
                progress = value
                // The music follows the finger between stories.
                music.update(progress: value, count: slides.count)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .ignoresSafeArea()

            topBar(count: slides.count, sample: s.isSample)

            if (page ?? 0) < slides.count - 1 {
                VStack {
                    Spacer()
                    SwipeUpHint()
                        .padding(.bottom, 20)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.impact(weight: .light), trigger: page)
        .onAppear {
            music.update(progress: Double(page ?? 0), count: slides.count)
            music.start(muted: musicMuted)
        }
        .onDisappear { music.stop() }
        .onChange(of: musicMuted) { music.setMuted(musicMuted) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { music.resume() } else if phase == .background { music.pause() }
        }
        .task(id: useSample) {
            await planner.load(weekOf: .now)
            if let prev = Calendar.current.date(byAdding: .day, value: -7, to: .now) { await planner.load(weekOf: prev) }
            render(stats, tone)
        }
    }

    private func topBar(count: Int, sample: Bool) -> some View {
        VStack(spacing: 10) {
            // Segments fill smoothly as you swipe.
            HStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { i in
                    let fill = min(1, max(0, progress - Double(i) + 1))
                    Capsule().fill(.white.opacity(0.22))
                        .overlay(alignment: .leading) {
                            GeometryReader { g in
                                Capsule().fill(.white.opacity(0.9)).frame(width: g.size.width * fill)
                            }
                        }
                        .frame(height: 3)
                }
            }
            HStack {
                Text("Inbox Wrapped").font(.subheadline.weight(.heavy)).fontWidth(.expanded)
                if sample {
                    Text(tr("SAMPLE", "ПРИМЕР")).font(.caption2.weight(.bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.18), in: Capsule())
                }
                Spacer()
                Menu {
                    Toggle(tr("Sample data", "Пример данных"), isOn: $useSample)
                } label: {
                    circleIcon("ellipsis")
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                Button { musicMuted.toggle() } label: {
                    circleIcon(musicMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(musicMuted ? "Turn music on" : "Mute music",
                                       musicMuted ? "Включить музыку" : "Выключить музыку"))
                Button { dismiss() } label: {
                    circleIcon("xmark")
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func circleIcon(_ name: String) -> some View {
        Image(systemName: name).font(.headline)
            .frame(width: 40, height: 40)
            .background(.white.opacity(0.12), in: Circle())
    }

    private func slides(_ s: WrappedStats, _ tone: BenisTone) -> [WrapSlide] {
        let playful = tone == .playful
        let locale = AppLanguage.shared.locale
        var list: [WrapSlide] = []
        list.append(WrapSlide(palette: .violet, speed: 1.6) {
            Text(s.rangeText.uppercased()).font(.footnote.weight(.bold)).kerning(2).opacity(0.7)
            Text(tr("Your week\nin email", "Твоя неделя\nв почте")).wrapTitle(44)
            Text(tr("Let's see what happened.", "Посмотрим, что было.")).font(.title3).opacity(0.85)
        })
        list.append(WrapSlide(palette: .ember) {
            Text(tr("Emails landed in your inbox", "Писем пришло во входящие")).font(.title3.weight(.semibold))
            BigNumber(value: s.received)
            Text(tr("\(store.memory.assistantName) quietly sorted away \(s.handledForYou) newsletters and notifications.",
                    "\(store.memory.assistantName) тихо убрал \(s.handledForYou) рассылок и уведомлений."))
                .font(.title3).opacity(0.9)
            if playful {
                Text(tr("You're welcome.", "Не благодари.")).wrapTitle(22).padding(.top, 6)
            }
        })
        if let person = s.topPerson {
            list.append(WrapSlide(palette: .ocean) {
                Text(tr("Your #1 pen pal", "Твой главный собеседник")).font(.title3.weight(.semibold))
                Avatar(address: person, size: 104)
                    .overlay(Circle().stroke(.white.opacity(0.6), lineWidth: 3))
                    .shadow(color: .cyan.opacity(0.6), radius: 24)
                    .padding(.vertical, 8)
                Text(person.display).wrapTitle(34).lineLimit(2)
                Text(tr("\(s.topPersonCount) emails this week", "\(s.topPersonCount) писем за неделю")).font(.title3)
                if let day = s.busiestDay {
                    Text(tr("Busiest day: \(day.formatted(.dateTime.locale(locale).weekday(.wide))) · \(s.busiestDayCount) emails",
                            "Самый загруженный день: \(day.formatted(.dateTime.locale(locale).weekday(.wide))) · \(s.busiestDayCount) писем"))
                        .font(.headline).opacity(0.75).padding(.top, 8)
                }
            })
        }
        list.append(WrapSlide(palette: .lime) {
            Text(tr("You sent", "Ты отправил")).font(.title3.weight(.semibold))
            BigNumber(value: s.sent)
            if let reply = s.replyText {
                Text(.init(tr("Typical reply time: **\(reply)**", "Обычно отвечаешь за **\(reply)**"))).font(.title3)
            }
            if s.nightEmails > 0 {
                Text(tr("\(s.nightEmails) of them after 10 pm 🌙", "\(s.nightEmails) из них — после 22:00 🌙")).font(.headline).opacity(0.8)
            }
        })
        if let subject = s.mostOpenedSubject {
            list.append(WrapSlide(palette: .rose) {
                Text(tr("The email you kept opening", "Письмо, которое ты открывал снова и снова")).font(.title3.weight(.semibold))
                Text("“\(subject)”").wrapTitle(28).lineLimit(4)
                Text(tr("Opened \(s.mostOpenedCount) times", "Открыто \(s.mostOpenedCount) раз")).font(.title2.weight(.bold))
                if playful {
                    Text(tr("It's not going to answer itself.", "Само оно себе не ответит.")).font(.headline).opacity(0.8)
                }
            })
        }
        if s.meetings > 0 || s.chatMessages > 0 {
            list.append(WrapSlide(palette: .ocean, speed: 0.7) {
                if s.meetings > 0 {
                    Text(tr("Meetings survived", "Встреч пережито")).font(.title3.weight(.semibold))
                    BigNumber(value: s.meetings)
                    Text(tr("\(s.meetingHours.formatted(.number.precision(.fractionLength(0...1)))) hours of your life",
                            "\(s.meetingHours.formatted(.number.precision(.fractionLength(0...1)))) часов твоей жизни"))
                        .font(.title3)
                }
                if s.chatMessages > 0 {
                    Text(tr("🔒 \(s.chatMessages) encrypted chat messages", "🔒 \(s.chatMessages) зашифрованных сообщений в чатах"))
                        .font(.headline).opacity(0.85).padding(.top, 14)
                }
            })
        }
        let p = s.persona(tone)
        list.append(WrapSlide(palette: .gold, speed: 1.3) {
            Text(tr("Oh, and one more thing.\nYour email personality is…", "И ещё кое-что.\nТвой почтовый характер —")).font(.title3.weight(.semibold))
            Text(p.emoji).font(.system(size: 96)).shadow(color: .orange.opacity(0.6), radius: 30)
            Text(p.title).wrapTitle(40)
            Text(p.line).font(.title3).opacity(0.9)
        })
        list.append(WrapSlide(palette: .violet, speed: 0.4, dim: 0.45, view: AnyView(
            VStack(spacing: 22) {
                Spacer(minLength: 80)
                WrappedShareCard(stats: s, persona: p, assistant: store.memory.assistantName)
                    .frame(width: 300, height: 533)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .shadow(color: WrapPalette.violet.streaks[0].opacity(0.45), radius: 30, y: 10)
                if let shareImage {
                    ShareLink(item: shareImage, preview: SharePreview("Inbox Wrapped", image: shareImage)) {
                        Label(tr("Share", "Поделиться"), systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .padding(.horizontal, 30).padding(.vertical, 15)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        )))
        return list
    }

    @MainActor
    private func render(_ s: WrappedStats, _ tone: BenisTone) {
        let card = WrappedShareCard(stats: s, persona: s.persona(tone), assistant: store.memory.assistantName)
            .frame(width: 360, height: 640)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        if let cg = renderer.cgImage { shareImage = Image(decorative: cg, scale: 3) }
    }
}

// MARK: - Story pieces

/// One story: its look (used by the shared background) and its content.
private struct WrapSlide {
    let palette: WrapPalette
    var speed = 1.0
    /// Extra darkening of the background (for the share card).
    var dim = 0.0
    let view: AnyView

    init(palette: WrapPalette, speed: Double = 1.0, dim: Double = 0, view: AnyView) {
        self.palette = palette
        self.speed = speed
        self.dim = dim
        self.view = view
    }

    init<Content: View>(palette: WrapPalette, speed: Double = 1.0, @ViewBuilder content: () -> Content) {
        self.init(palette: palette, speed: speed, view: AnyView(Slide(ink: palette.ink, content: content)))
    }
}

private struct StoryActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// The story is the one on screen: its content animates in.
    var storyActive: Bool {
        get { self[StoryActiveKey.self] }
        set { self[StoryActiveKey.self] = newValue }
    }
}

extension WrapPalette {
    func mixed(with o: WrapPalette, _ t: Double) -> WrapPalette {
        WrapPalette(base: base.mix(with: o.base, by: t),
                    streaks: zip(streaks, o.streaks).map { $0.mix(with: $1, by: t) },
                    ink: ink.mix(with: o.ink, by: t))
    }
}

/// Accumulates the warp animation time, so the streaks can speed up mid-swipe without jumping.
private final class WarpClock {
    var last: Date?
    var time: Double = 8

    func advance(to date: Date, speed: Double) -> Double {
        if let last { time += min(date.timeIntervalSince(last), 0.1) * speed }
        last = date
        return time
    }
}

/// The warp background shared by all stories. Between two stories it blends their colors,
/// and the streaks rush faster and zoom in a little, like a jump to the next one.
private struct StoryBackground: View {
    let slides: [WrapSlide]
    let progress: Double
    @State private var clock = WarpClock()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = min(max(progress, 0), Double(max(slides.count - 1, 0)))
        let i = Int(p.rounded(.down))
        let j = min(i + 1, slides.count - 1)
        let f = p - Double(i)
        // 0 on a story, 1 halfway between two.
        let between = min(1, abs(p - p.rounded()) * 2)
        let rush = 1 - pow(1 - between, 2)
        if slides.isEmpty {
            Color.black
        } else {
            let a = slides[i], b = slides[j]
            let palette = a.palette.mixed(with: b.palette, f)
            let speed = a.speed + (b.speed - a.speed) * f
            let dim = a.dim + (b.dim - a.dim) * f
            TimelineView(.animation(paused: reduceMotion)) { ctx in
                let t = reduceMotion ? 8 : clock.advance(to: ctx.date, speed: speed * (1 + 6 * rush))
                WarpBackground(palette: palette, frozen: t)
                    .scaleEffect(1 + 0.15 * rush)
            }
            .overlay(Color.black.opacity(dim))
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }
}

/// "Swipe up" hint with a gently bobbing chevron.
private struct SwipeUpHint: View {
    @State private var up = false

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "chevron.up").font(.footnote.weight(.bold))
                .offset(y: up ? -4 : 2)
            Text(tr("Swipe up", "Листай вверх")).font(.footnote.weight(.medium))
        }
        .foregroundStyle(.white.opacity(0.5))
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { up = true }
        }
    }
}

/// One story's content: centred wide type. Each line drifts in after the previous one.
private struct Slide<Content: View>: View {
    let ink: Color
    @ViewBuilder let content: Content
    @Environment(\.storyActive) private var active
    @State private var shown = false

    /// Seconds between lines appearing.
    private static var stagger: Double { 0.45 }

    var body: some View {
        VStack(spacing: 14) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                    subview
                        .opacity(shown ? 1 : 0)
                        .offset(y: shown ? 0 : 28)
                        .blur(radius: shown ? 0 : 12)
                        .scaleEffect(shown ? 1 : 0.94)
                        .animation(shown ? .spring(duration: 1.3, bounce: 0.15).delay(0.3 + Double(index) * Self.stagger)
                                         : .linear(duration: 0), value: shown)
                        .environment(\.storyRevealDelay, 0.3 + Double(index) * Self.stagger)
                }
            }
        }
        .foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 520)
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if active { shown = true } }
        .onChange(of: active) { if active { shown = true } }
        // Fully off screen: reset, so it plays again when you come back.
        .onDisappear { shown = false }
    }
}

private struct StoryRevealDelayKey: EnvironmentKey {
    static let defaultValue: Double = 0
}

extension EnvironmentValues {
    /// When this line of a story starts appearing (so numbers count up once visible).
    var storyRevealDelay: Double {
        get { self[StoryRevealDelayKey.self] }
        set { self[StoryRevealDelayKey.self] = newValue }
    }
}

private struct BigNumber: View {
    let value: Int
    @Environment(\.storyActive) private var active
    @Environment(\.storyRevealDelay) private var delay
    @State private var shown = 0

    var body: some View {
        Text("\(shown)")
            .font(.system(size: 120, weight: .black))
            .fontWidth(.expanded)
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(shown)))
            .minimumScaleFactor(0.4)
            .lineLimit(1)
            .onAppear { if active { countUp() } }
            .onChange(of: active) { if active { countUp() } }
            .onDisappear { shown = 0 }
    }

    private func countUp() {
        guard shown == 0 else { return }
        withAnimation(.easeOut(duration: 2.0).delay(delay + 0.2)) { shown = value }
    }
}

// MARK: - Share card (rendered to an image)

struct WrappedShareCard: View {
    let stats: WrappedStats
    let persona: WrappedStats.Persona
    let assistant: String
    private let palette = WrapPalette.violet

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("INBOX WRAPPED").font(.system(size: 13, weight: .black)).fontWidth(.expanded).kerning(1)
                Spacer()
                Text(stats.rangeText).font(.system(size: 12, weight: .semibold)).opacity(0.7)
            }
            Spacer(minLength: 0)
            Text(persona.emoji).font(.system(size: 64))
            Text(persona.title).font(.system(size: 32, weight: .black)).fontWidth(.expanded)
                .lineLimit(2).minimumScaleFactor(0.6)
            Text(persona.line).font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(3)
            Spacer(minLength: 0)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                GridRow {
                    stat("\(stats.received)", tr("received", "получено"))
                    stat("\(stats.sent)", tr("sent", "отправлено"))
                }
                GridRow {
                    stat("\(stats.handledForYou)", tr("sorted by \(assistant)", "убрал \(assistant)"))
                    stat(stats.replyText ?? "—", tr("reply time", "время ответа"))
                }
                if stats.meetings > 0 {
                    GridRow {
                        stat("\(stats.meetings)", tr("meetings", "встреч"))
                        stat(stats.topPerson?.firstName ?? "—", tr("top pen pal", "главный собеседник"))
                    }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                Text("Focus Mail").font(.system(size: 13, weight: .bold))
            }
            .foregroundStyle(.white.opacity(0.8))
        }
        .foregroundStyle(palette.ink)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WarpBackground(palette: palette, frozen: 3.7))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 24, weight: .black)).fontWidth(.expanded).lineLimit(1).minimumScaleFactor(0.5)
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Full screen on iPhone/iPad, a big sheet on Mac.
    func wrappedPresentation(isPresented: Binding<Bool>) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented) { WrappedView() }
        #else
        sheet(isPresented: isPresented) { WrappedView().frame(minWidth: 440, idealWidth: 460, minHeight: 760, idealHeight: 800) }
        #endif
    }
}
