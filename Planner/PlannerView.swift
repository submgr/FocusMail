import SwiftUI

/// Calendar tab, styled like a paper day planner: week strip, "Top 3 today",
/// and an hour grid with your meetings and free time.
struct PlannerView: View {
    @Environment(PlannerStore.self) private var planner
    @Environment(MailStore.self) private var store
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var selected: CalendarEvent?
    @State private var emailTo: CalendarEvent?

    private let cal = Calendar.current

    var body: some View {
        VStack(spacing: 0) {
            header
            WeekStrip(day: $day)
                .padding(.bottom, 4)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        dayTitle
                        DayBrief(day: day, events: planner.events(on: day))
                        FocusList(day: day)
                        schedule
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 30)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .contentMargins(.top, 6, for: .scrollContent)
                .softEdges(top: 26, bottom: 30)
                .refreshable { await planner.reload(day) }
                .onChange(of: day) { proxy.scrollTo("top", anchor: .top) }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 30).onEnded { v in
                    let dx = v.translation.width, dy = v.translation.height
                    guard abs(dx) > abs(dy) * 1.8, abs(dx) > 80 else { return }
                    move(days: dx < 0 ? 1 : -1)
                }
            )
        }
        .task(id: planner.weekStart(day)) {
            await planner.load(weekOf: day)
            // Prefetch next week so swiping feels instant.
            if let next = cal.date(byAdding: .day, value: 7, to: day) { await planner.load(weekOf: next) }
        }
        .sheet(item: $selected) { e in
            EventDetailView(event: e) { selected = nil; emailTo = e }
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $emailTo) { e in
            RichComposeView(mode: .new, initialTo: e.organizer.map { [$0] } ?? [], initialSubject: e.title)
        }
    }

    private func move(days n: Int) {
        withAnimation(.snappy) { day = cal.date(byAdding: .day, value: n, to: day) ?? day }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            Text(day.formatted(.dateTime.locale(AppLanguage.shared.locale).month(.wide).year()))
                .font(.title3.weight(.bold))
            if planner.loading { ProgressView().controlSize(.small).padding(.leading, 6) }
            Spacer()
            if !cal.isDateInToday(day) {
                Button(L("Today")) { withAnimation(.snappy) { day = cal.startOfDay(for: .now) } }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .buttonStyle(.plain)
            }
            IconButton(systemName: "chevron.left") { move(days: -7) }
            IconButton(systemName: "chevron.right") { move(days: 7) }
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .frame(height: 52)
    }

    private var dayTitle: some View {
        HStack(alignment: .center) {
        // "Сегодня" sits on the 8's baseline, "вторник" reaches its top.
        HStack(alignment: .lastTextBaseline, spacing: 10) {
            Text(day.formatted(.dateTime.locale(AppLanguage.shared.locale).day()))
                .font(.system(size: 52, weight: .heavy))
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 0) {
                Text(day.formatted(.dateTime.locale(AppLanguage.shared.locale).weekday(.wide))).font(.title2.weight(.semibold))
                Text(relativeDay).font(.subheadline).foregroundStyle(.secondary)
            }
        }
            Spacer()
            DayLoadRing(events: planner.events(on: day))
        }
        .id("top")
    }

    private var relativeDay: String {
        if cal.isDateInToday(day) { return L("Today") }
        if cal.isDateInTomorrow(day) { return L("Tomorrow") }
        if cal.isDateInYesterday(day) { return L("Yesterday") }
        return day.formatted(.dateTime.locale(AppLanguage.shared.locale).month(.wide).day())
    }

    // MARK: Schedule

    @ViewBuilder
    private var schedule: some View {
        let events = planner.events(on: day)
        let allDay = events.filter(\.isAllDay)
        let timed = events.filter { !$0.isAllDay }
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(icon: "calendar", title: L("Schedule"))
            if let error = planner.error, events.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !allDay.isEmpty {
                VStack(spacing: 6) {
                    ForEach(allDay) { e in
                        Button { selected = e } label: {
                            HStack {
                                Text(e.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Spacer()
                                Text(L("All day")).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(EventColors(color: e.color).fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            TimelineView(.everyMinute) { context in
                DayGrid(day: day, events: timed, now: context.date) { selected = $0 }
            }
        }
    }
}

// MARK: - Week strip

struct WeekStrip: View {
    @Environment(PlannerStore.self) private var planner
    @Binding var day: Date
    private let cal = Calendar.current

    var body: some View {
        HStack(spacing: 0) {
            ForEach(planner.days(ofWeek: day), id: \.self) { d in
                let isSelected = cal.isDate(d, inSameDayAs: day)
                let isToday = cal.isDateInToday(d)
                let busy = planner.events(on: d).filter { $0.blocksTime }
                Button {
                    withAnimation(.snappy) { day = d }
                } label: {
                    VStack(spacing: 5) {
                        Text(d.formatted(.dateTime.locale(AppLanguage.shared.locale).weekday(.abbreviated)).uppercased())
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isToday ? Color.orange : .secondary)
                        Text(d.formatted(.dateTime.locale(AppLanguage.shared.locale).day()))
                            .font(.system(size: 17, weight: isSelected || isToday ? .bold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? AnyShapeStyle(.background) : isToday ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.primary))
                            .frame(width: 36, height: 36)
                            .background {
                                if isSelected { Circle().fill(isToday ? Color.orange : Color.primary) }
                            }
                        HStack(spacing: 3) {
                            ForEach(busy.prefix(3)) { e in
                                Circle().fill(EventColors(color: e.color).accent).frame(width: 5, height: 5)
                            }
                        }
                        .frame(height: 5)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
    }
}

// MARK: - Day brief

/// A friendly one-glance summary: how full the day is, what's next, when to focus.
struct DayBrief: View {
    @Environment(MailStore.self) private var store
    let day: Date
    let events: [CalendarEvent]

    var body: some View {
        let timed = events.filter { !$0.isAllDay && !$0.isDeclined }
        let meetings = timed.filter(\.blocksTime)
        let busy = DayPlan.busyTime(timed)
        let free = DayPlan.freeSlots(timed, on: day)
        let best = free.max { $0.duration < $1.duration }
        let invites = events.filter(\.needsAnswer).count
        let next = Calendar.current.isDateInToday(day) ? timed.first { $0.end > .now } : nil

        VStack(alignment: .leading, spacing: 8) {
            if meetings.isEmpty {
                Text(L("No meetings. The whole day is yours.")).font(.subheadline.weight(.semibold))
            } else {
                Text(.init("**\(countText(meetings.count, ("meeting", "meetings"), ("встреча", "встречи", "встреч")))** · " + LF("%@ busy", DayPlan.durationText(busy))))
                    .font(.subheadline)
            }
            if let next {
                line("arrow.right.circle", next.start <= .now
                     ? LF("Now: **%@** until %@", next.title, next.end.text(date: .omitted, time: .shortened))
                     : LF("Next: **%@** %@", next.title, next.start.formatted(.relative(presentation: .named).locale(AppLanguage.shared.locale))))
            }
            if let best, best.duration >= 45 * 60 {
                line("brain.head.profile", LF("Best focus time: **%@–%@** (%@)", best.start.text(date: .omitted, time: .shortened),
                                              best.end.text(date: .omitted, time: .shortened), DayPlan.durationText(best.duration)))
            }
            if let quip = BenisVoice.calendar(meetings: meetings.count, busy: busy, tone: store.memory.tone) {
                Text(quip).font(.footnote).italic().foregroundStyle(.secondary)
            }
            if invites > 0 {
                line("questionmark.circle", LF("Waiting for your answer: %@", countText(invites, ("invite", "invites"), ("приглашение", "приглашения", "приглашений"))))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func line(_ icon: String, _ text: String) -> some View {
        Label { Text(.init(text)) } icon: { Image(systemName: icon).foregroundStyle(.secondary) }
            .font(.subheadline)
    }
}

// MARK: - Day load

/// How full the working day (9–18) is with meetings.
struct DayLoadRing: View {
    let events: [CalendarEvent]

    var body: some View {
        let busy = DayPlan.busyTime(events.filter { !$0.isAllDay && $0.blocksTime })
        let load = min(1, busy / (9 * 3600))
        let color: Color = load >= 0.7 ? .red : load >= 0.4 ? .orange : .green
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.1), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: max(load, 0.001))
                    .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int((load * 100).rounded()))%")
                    .font(.system(size: 13, weight: .bold))
                    .monospacedDigit()
            }
            .frame(width: 52, height: 52)
            Text(L("Day load")).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        }
        .animation(.snappy, value: load)
    }
}

// MARK: - Top 3

struct SectionTitle: View {
    let icon: String
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.caption.weight(.bold))
            Text(title.uppercased()).font(.caption.weight(.bold)).kerning(0.8)
        }
        .foregroundStyle(.secondary)
    }
}

/// "Top 3 today": like the priorities box in a paper planner.
struct FocusList: View {
    @Environment(PlannerStore.self) private var planner
    let day: Date
    @State private var items: [FocusItem] = []
    @FocusState private var focused: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionTitle(icon: "target", title: L("Top 3 today"))
                Spacer()
                let done = items.filter { $0.done && !$0.text.isEmpty }.count
                let total = items.filter { !$0.text.isEmpty }.count
                if total > 0 {
                    Text("\(done)/\(total)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 4)
            ForEach($items) { $item in
                let index = items.firstIndex(of: item) ?? 0
                HStack(alignment: .top, spacing: 12) {
                    Button {
                        withAnimation(.snappy) { item.done.toggle() }
                    } label: {
                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 21))
                            .foregroundStyle(item.done ? Color.green : Color.primary.opacity(0.35))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .disabled(item.text.isEmpty)
                    TextField(placeholder(index), text: $item.text, axis: .vertical)
                        .font(.body)
                        .textFieldStyle(.plain)
                        .focused($focused, equals: item.id)
                        .strikethrough(item.done)
                        .foregroundStyle(item.done ? .secondary : .primary)
                        .frame(minHeight: 24, alignment: .leading)
                }
                .padding(.vertical, 10)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).padding(.leading, 36)
                }
            }
            if items.count < 6 && items.allSatisfy({ !$0.text.isEmpty }) {
                Button {
                    let new = FocusItem()
                    items.append(new)
                    focused = new.id
                } label: {
                    Label(L("Add"), systemImage: "plus").font(.subheadline).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
        }
        .onAppear { items = planner.focusItems(day) }
        .onChange(of: day) { items = planner.focusItems(day) }
        .onChange(of: items) { planner.setFocus(items, for: day) }
    }

    private func placeholder(_ i: Int) -> String {
        [L("The one thing that matters most"), L("Second thing"), L("Nice to finish")][safe: i] ?? L("Another thing")
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Hour grid

struct EventColors {
    let color: EmailColor
    var accent: Color { Color(hex: color.light) }
    var fill: Color { Color(hex: color.light).opacity(0.16) }
}

struct DayGrid: View {
    let day: Date
    let events: [CalendarEvent]
    let now: Date
    let onSelect: (CalendarEvent) -> Void

    private let hourHeight: CGFloat = 58
    private let labelWidth: CGFloat = 46
    private let cal = Calendar.current

    private var startHour: Int {
        let first = events.map { cal.component(.hour, from: max($0.start, cal.startOfDay(for: day))) }.min() ?? 8
        return min(8, first)
    }
    private var endHour: Int {
        let last = events.map { e -> Int in
            let end = min(e.end, cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: day))!)
            let h = cal.component(.hour, from: end), m = cal.component(.minute, from: end)
            return cal.isDate(end, inSameDayAs: day) ? h + (m > 0 ? 1 : 0) : 24
        }.max() ?? 19
        return min(24, max(19, last))
    }

    private func y(_ date: Date) -> CGFloat {
        let dayStart = cal.startOfDay(for: day)
        let clamped = min(max(date, dayStart), cal.date(byAdding: .day, value: 1, to: dayStart)!)
        let minutes = clamped.timeIntervalSince(dayStart) / 60 - Double(startHour * 60)
        return CGFloat(minutes / 60) * hourHeight
    }

    var body: some View {
        let hours = Array(startHour...endHour)
        let columns = DayPlan.columns(events)
        let free = DayPlan.freeSlots(events, on: day)
        let height = CGFloat(endHour - startHour) * hourHeight

        GeometryReader { geo in
            let width = geo.size.width - labelWidth - 4
            ZStack(alignment: .topLeading) {
                // Paper lines: solid on the hour, dotted on the half hour.
                ForEach(hours, id: \.self) { h in
                    let top = CGFloat(h - startHour) * hourHeight
                    HStack(alignment: .center, spacing: 6) {
                        Text(hourLabel(h))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: labelWidth - 6, alignment: .trailing)
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                    }
                    .offset(y: top - 7)
                    if h < endHour {
                        DottedLine()
                            .stroke(Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                            .frame(height: 1)
                            .padding(.leading, labelWidth)
                            .offset(y: top + hourHeight / 2)
                    }
                }

                // Free time (in working hours).
                ForEach(free, id: \.start) { slot in
                    let top = y(slot.start), h = y(slot.end) - top
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.green.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .background(Color.green.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            if h >= 26 {
                                Text(LF("Free · %@", DayPlan.durationText(slot.duration)))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.green)
                                    .padding(.horizontal, 8).padding(.top, 5)
                            }
                        }
                        .frame(width: width, height: max(h - 8, 0))
                        .offset(x: labelWidth + 2, y: top + 4)
                }

                // Meetings.
                ForEach(events) { e in
                    let (col, count) = columns[e.id] ?? (0, 1)
                    let colWidth = width / CGFloat(count)
                    let top = y(e.start)
                    let h = max(y(e.end) - top, 20)
                    Button { onSelect(e) } label: {
                        EventBlock(event: e, height: h)
                    }
                    .buttonStyle(.plain)
                    .frame(width: colWidth - 3, height: h - 2)
                    .offset(x: labelWidth + 2 + CGFloat(col) * colWidth, y: top + 1)
                }

                // Now.
                if cal.isDate(now, inSameDayAs: day), y(now) >= 0, y(now) <= height {
                    HStack(spacing: 0) {
                        Circle().fill(Color.red).frame(width: 9, height: 9)
                        Rectangle().fill(Color.red).frame(height: 2)
                    }
                    .frame(width: width + 6)
                    .offset(x: labelWidth - 4, y: y(now) - 4.5)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: height + 8)
        .padding(.top, 8)
    }

    private func hourLabel(_ h: Int) -> String {
        let date = cal.date(bySettingHour: h % 24, minute: 0, second: 0, of: day) ?? day
        return h == 24 ? "" : date.formatted(.dateTime.locale(AppLanguage.shared.locale).hour())
    }
}

private struct DottedLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: 0, y: rect.midY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
    }
}

struct EventBlock: View {
    let event: CalendarEvent
    let height: CGFloat

    var body: some View {
        let colors = EventColors(color: event.color)
        HStack(spacing: 0) {
            Rectangle().fill(colors.accent).frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(event.title)
                        .font(.system(size: 13, weight: .semibold))
                        .strikethrough(event.isDeclined)
                        .lineLimit(height > 60 ? 2 : 1)
                    if event.needsAnswer {
                        Image(systemName: "questionmark.circle.fill").font(.caption2).foregroundStyle(colors.accent)
                    }
                    if event.joinURL != nil {
                        Image(systemName: "video.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if height > 40 {
                    Text(event.location.isEmpty || event.joinURL != nil ? event.timeText : "\(event.timeText) · \(event.location)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, height > 30 ? 5 : 2)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(event.status == .free ? colors.fill.opacity(0.5) : colors.fill)
        .overlay {
            if event.status == .tentative || event.needsAnswer {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(colors.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .opacity(event.isDeclined ? 0.5 : 1)
        .contentShape(Rectangle())
    }
}

// MARK: - Event detail

struct EventDetailView: View {
    let event: CalendarEvent
    let onEmailOrganizer: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 2).fill(EventColors(color: event.color).accent).frame(width: 4, height: 22)
                            Text(event.title).font(.title3.weight(.bold)).strikethrough(event.isDeclined)
                        }
                        Text(event.start.formatted(.dateTime.locale(AppLanguage.shared.locale).weekday(.wide).month(.wide).day()))
                            .foregroundStyle(.secondary)
                        Text(event.isAllDay ? L("All day") : "\(event.timeText) (\(DayPlan.durationText(event.duration)))")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                if let url = event.joinURL {
                    Section {
                        Button { openURL(url) } label: {
                            Label(L("Join online meeting"), systemImage: "video.fill").font(.headline)
                        }
                    }
                }
                if !event.location.isEmpty && event.joinURL == nil {
                    Section(L("Where")) { Text(event.location) }
                }
                if let organizer = event.organizer, !organizer.email.isEmpty || !organizer.name.isEmpty {
                    Section(L("Organizer")) {
                        HStack(spacing: 10) {
                            Avatar(address: organizer, size: 32)
                            Text(organizer.display)
                        }
                        if event.response != "Organizer" {
                            Button(LF("Email %@", organizer.firstName), systemImage: "envelope", action: onEmailOrganizer)
                        }
                    }
                }
                Section(L("Status")) {
                    Label(statusText.text, systemImage: statusText.icon)
                        .foregroundStyle(statusText.color)
                }
            }
            .navigationTitle("")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } }
            }
        }
    }

    private var statusText: (text: String, icon: String, color: Color) {
        if event.isCancelled { return (L("Cancelled"), "xmark.circle.fill", .red) }
        switch event.response {
        case "Organizer": return (L("You're the organizer"), "person.crop.circle.badge.checkmark", .primary)
        case "Accept": return (L("You accepted"), "checkmark.circle.fill", .green)
        case "Tentative": return (L("Maybe"), "questionmark.circle", .orange)
        case "Decline": return (L("You declined"), "xmark.circle", .red)
        case "NoResponseReceived": return (L("You haven't answered yet (answer in Outlook for now)"), "questionmark.circle.fill", .orange)
        default: return (L(event.status == .free ? "Shown as free" : "Busy"), event.status == .free ? "circle.dashed" : "circle.fill", .secondary)
        }
    }
}
