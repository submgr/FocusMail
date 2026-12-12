import SwiftUI
import Speech
import AVFoundation

/// Live speech-to-text with Apple's Speech framework (on-device when supported).
@Observable @MainActor
final class Dictation {
    private(set) var isRecording = false
    private(set) var transcript = ""
    private(set) var level: Float = 0
    var error: String?

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?

    /// iOS crashes if these are requested without usage descriptions, so check first.
    private var hasUsageDescriptions: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
            && Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
    }

    func start(localeID: String) async {
        guard !isRecording else { return }
        error = nil
        transcript = ""
        guard hasUsageDescriptions else {
            error = L("Dictation needs the Microphone and Speech Recognition permissions (App Settings → Capabilities).")
            return
        }
        let speechOK = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
        }
        #if os(iOS)
        let micOK = await AVAudioApplication.requestRecordPermission()
        #else
        let micOK = await AVCaptureDevice.requestAccess(for: .audio)
        #endif
        guard speechOK, micOK else {
            error = L("Allow Microphone and Speech Recognition for Focus Mail in Settings.")
            return
        }
        let locale = Locale(identifier: Self.resolvedLocale(localeID))
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            error = L("Speech recognition isn't available right now.")
            return
        }

        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            #endif

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                let level = Self.rms(buffer)
                Task { @MainActor in self?.level = level }
            }
            engine.prepare()
            try engine.start()
            isRecording = true

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let done = error != nil || (result?.isFinal ?? false)
                Task { @MainActor in
                    guard let self else { return }
                    if let text { self.transcript = text }
                    if done { self.stopAudio() }
                }
            }
        } catch {
            self.error = "Couldn't start recording: \(error.localizedDescription)"
            stopAudio()
        }
    }

    /// "" = follow the app language (Русский → ru-RU), otherwise the chosen one.
    static func resolvedLocale(_ id: String) -> String {
        if !id.isEmpty { return id }
        if AppLanguage.shared.isRussian { return "ru-RU" }
        return Locale.current.identifier
    }

    /// Stops listening; the final text arrives a moment later in `transcript`.
    func stop() {
        request?.endAudio()
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        level = 0
        // isRecording turns false when the final result arrives (or after 2 s).
        Task {
            try? await Task.sleep(for: .seconds(2))
            if isRecording { stopAudio() }
        }
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        isRecording = false
        level = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    nonisolated private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        return min(1, sqrt(sum / Float(buffer.frameLength)) * 12)
    }
}

/// Mic button: tap to talk, tap again to stop. Live text is written into `text`
/// (after whatever was already typed). `onFinish` gets the final dictated part.
struct DictationButton: View {
    @Environment(MailStore.self) private var store
    @Binding var text: String
    var size: CGFloat = 36
    var onFinish: ((String) -> Void)? = nil

    @State private var dictation = Dictation()
    @State private var base = ""

    var body: some View {
        Button {
            if dictation.isRecording {
                dictation.stop()
            } else {
                base = text
                Task { await dictation.start(localeID: store.memory.dictationLocale) }
            }
        } label: {
            ZStack {
                if dictation.isRecording {
                    Circle()
                        .fill(Color.red.opacity(0.18))
                        .scaleEffect(1 + CGFloat(dictation.level) * 0.5)
                        .animation(.easeOut(duration: 0.12), value: dictation.level)
                }
                Image(systemName: dictation.isRecording ? "stop.fill" : "mic")
                    .font(.system(size: dictation.isRecording ? 13 : 17, weight: .semibold))
                    .foregroundStyle(dictation.isRecording ? .red : .primary)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            // Small language tag so you know what it will listen for.
            if !dictation.isRecording {
                Text(Dictation.resolvedLocale(store.memory.dictationLocale).hasPrefix("ru") ? "RU" : "EN")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.secondary)
                    .offset(x: -2, y: -2)
                    .allowsHitTesting(false)
            }
        }
        // Long press: switch language on the spot.
        .contextMenu {
            Button { store.memory.dictationLocale = "ru-RU" } label: {
                Label("Русский", systemImage: store.memory.dictationLocale == "ru-RU" ? "checkmark" : "")
            }
            Button { store.memory.dictationLocale = "en-US" } label: {
                Label("English", systemImage: store.memory.dictationLocale == "en-US" ? "checkmark" : "")
            }
            Button { store.memory.dictationLocale = "" } label: {
                Label(L("Same as app"), systemImage: store.memory.dictationLocale.isEmpty ? "checkmark" : "")
            }
        }
        .onChange(of: dictation.transcript) {
            guard !dictation.transcript.isEmpty else { return }
            let sep = base.isEmpty || base.hasSuffix(" ") || base.hasSuffix("\n") ? "" : " "
            text = base + sep + dictation.transcript
        }
        .onChange(of: dictation.isRecording) {
            if !dictation.isRecording, !dictation.transcript.isEmpty {
                onFinish?(dictation.transcript)
            }
        }
        .onChange(of: dictation.error) {
            if let e = dictation.error { store.banner = e }
        }
        .onDisappear { if dictation.isRecording { dictation.stop() } }
    }
}
