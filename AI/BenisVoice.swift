import Foundation

enum BenisTone {
    case professional, kind, playful
    init(_ level: Double) { self = level < 0.34 ? .professional : level < 0.67 ? .kind : .playful }

    /// Instruction for the AI's chat personality.
    var prompt: String {
        switch self {
        case .professional: "Be concise and professional. No jokes."
        case .kind: "Be calm, warm and supportive. Gentle, no sarcasm."
        case .playful: "Be warm, observant and slightly sarcastic, occasionally funny (never mean, never at the user's expense). Never sound like a corporate assistant: no \"Certainly!\", no \"I'd be happy to help\"."
        }
    }
}

/// Benis's little comments. Templates filled with real numbers: zero AI calls.
enum BenisVoice {
    private static var ru: Bool { AppLanguage.shared.isRussian }

    /// Same line all day (no flicker on every refresh), different tomorrow.
    private static func pick(_ options: [String], _ seed: String) -> String {
        let day = Calendar.current.ordinality(of: .day, in: .era, for: .now) ?? 0
        let hash = seed.unicodeScalars.reduce(day) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return options[hash % options.count]
    }

    private static func things(_ n: Int) -> String { countText(n, ("thing", "things"), ("дело", "дела", "дел")) }

    static func greeting(needs: Int, waiting: Int, promised: Int, tone: BenisTone) -> String {
        let weekend = Calendar.current.isDateInWeekend(.now)
        let hour = Calendar.current.component(.hour, from: .now)
        let seed = "\(needs)-\(waiting)-\(promised)"
        switch tone {
        case .professional:
            if needs == 0 { return ru ? "Действий не требуется." : "Nothing requires your action." }
            return ru ? "Требуют действия: \(needs)." : "\(needs) item\(needs == 1 ? "" : "s") need\(needs == 1 ? "s" : "") your action."
        case .kind:
            if needs == 0 {
                if ru { return weekend ? "Сегодня ничего не нужно. Хороших выходных 🌿" : "Ничего срочного. Ты молодец." }
                return weekend ? "Nothing needs you today. Enjoy your weekend 🌿" : "Nothing urgent. You're doing great."
            }
            if needs <= 2 { return ru ? "Всего \(things(needs)) для тебя. По одному." : "Just \(things(needs)) for you. One at a time." }
            return ru ? "Есть несколько дел. Начнём с первого." : "A few things need you. Let's start with the first one."
        case .playful:
            if ru {
                if needs == 0 && weekend { return pick(["Выходные. Почта тебя не ждёт. Кыш.", "В ящике тихо. Иди потрогай траву."], seed) }
                if needs == 0 && hour >= 21 { return "Вечером ничего не нужно. Закрывай, я посторожу." }
                if needs == 0 { return pick(["Ничего не нужно. Подозрительно, но ладно.", "Почти inbox zero. Смотри-ка."], seed) }
                if promised > 0 { return pick(["Ты кое-что пообещал(а): \(things(promised)). Не волнуйся, я помню. Это моя работа.",
                                               "Помнишь, что обещал(а)? Конечно, нет. Поэтому я здесь."], seed) }
                if needs == 1 { return "Тебя ждёт всего одно дело. Одно. Ты справишься." }
                if needs > 6 { return "Тебя ждут \(things(needs)). Сделаем по порядку, не всё сразу." }
                return pick(["Тебя ждут \(things(needs)). Остальное подождёт, я проверил.",
                             "\(things(needs).capitalized) требуют твоего мозга. Скучное я разобрал."], seed)
            }
            if needs == 0 && weekend { return pick(["It's the weekend. Nothing in your inbox needs you. Shoo.", "Inbox is quiet. Go touch grass."], seed) }
            if needs == 0 && hour >= 21 { return "Nothing needs you tonight. Close the app, I've got this." }
            if needs == 0 { return pick(["Nothing needs you. Suspicious, but I'll allow it.", "Inbox zero-ish. Look at you."], seed) }
            if promised > 0 { return pick(["You promised \(things(promised)). Don't worry, I remember. That's my whole job.",
                                           "Remember what you promised? Of course you don't. That's why I'm here."], seed) }
            if needs == 1 { return "Just one thing needs you. One. You can do one." }
            if needs > 6 { return "\(things(needs)) want you. We'll do them in order, not all at once." }
            return pick(["\(things(needs)) need you. The rest can wait, I checked.",
                         "\(things(needs)) need your brain. I handled the boring stuff."], seed)
        }
    }

    /// Above the reply box when you keep opening an email without answering.
    static func opened(_ count: Int, name: String, tone: BenisTone) -> String? {
        guard count >= 3 else { return nil }
        if ru {
            switch tone {
            case .professional: return "Открыто \(count) раз(а) без ответа."
            case .kind: return "Ты возвращаешься к этому письму уже \(count)-й раз. Набросать ответ?"
            case .playful: return count >= 5
                ? "Открыто \(count) раз. \(name) уже чувствует. Написать что-нибудь?"
                : "Ты открыл(а) это \(count) раза и не ответил(а). Помочь?"
            }
        }
        switch tone {
        case .professional: return "Opened \(count) times without a reply."
        case .kind: return "You've come back to this \(count) times. Want me to draft a reply?"
        case .playful: return count >= 5
            ? "Opened \(count) times. \(name) can feel it. Want me to write something?"
            : "You opened this \(count) times without replying. Want me to help?"
        }
    }

    static func handled(_ count: Int, tone: BenisTone) -> String {
        let letters = countText(count, ("email", "emails"), ("письмо", "письма", "писем"))
        if ru {
            switch tone {
            case .professional: return "Автоматических писем убрано: \(count)."
            case .kind: return "Я отложил рассылки и уведомления: \(letters)."
            case .playful: return pick(["\(letters.capitalized) от рассылок и уведомлений. Сэкономил тебе скроллинг.",
                                        "Очередная рассылка о продуктивности. Иронично, но я сэкономил тебе время, убрав её.",
                                        "Тебе написали роботы: \(letters). Я никому не ответил от твоего имени."], "\(count)")
            }
        }
        switch tone {
        case .professional: return "\(count) automated emails filed."
        case .kind: return "I put \(count) newsletters and notifications aside for you."
        case .playful: return pick(["\(count) newsletters and notifications. I saved you the scrolling.",
                                    "Another productivity newsletter. Ironically, I saved you time by putting it away.",
                                    "\(count) robots emailed you. I answered none of them on your behalf."], "\(count)")
        }
    }

    static func calendar(meetings: Int, busy: TimeInterval, tone: BenisTone) -> String? {
        let hours = busy / 3600
        let m = countText(meetings, ("meeting", "meetings"), ("встреча", "встречи", "встреч"))
        switch tone {
        case .professional:
            return nil
        case .kind:
            if meetings == 0 { return ru ? "День без встреч. Самое время для глубокой работы." : "A meeting-free day. Use it for deep work." }
            return hours >= 5 ? (ru ? "Насыщенный день. Делай короткие перерывы между встречами." : "A full day. Take short breaks between meetings.") : nil
        case .playful:
            if meetings == 0 { return ru ? "Ноль встреч. Редкость. Защищай этот день любой ценой." : "Zero meetings. Rare. Protect this day with your life." }
            if hours >= 6 { return ru ? "\(m). Пей воду. Ешь. Моргай." : "\(m). Drink water. Eat something. Blink." }
            if meetings >= 5 { return ru ? "\(m) подряд. Кто тебя так обидел?" : "\(m) back to back. Who hurt you?" }
            return nil
        }
    }
}
