import AVFoundation
import AppKit
import Speech
import SwiftUI

enum PermissionKind: String, CaseIterable, Identifiable {
    case accessibility, screen, microphone, speech
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .accessibility: "Accessibility"
        case .screen: "Screen Recording"
        case .microphone: "Microphone"
        case .speech: "Speech Recognition"
        }
    }
    var detail: LocalizedStringKey {
        switch self {
        case .accessibility: "Read the current selection when you use a shortcut."
        case .screen: "Recognize text in a region you select."
        case .microphone: "Capture your voice for dictation and captions."
        case .speech: "Transcribe speech on this Mac when available."
        }
    }
    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .screen: "viewfinder"
        case .microphone: "mic"
        case .speech: "waveform"
        }
    }
    var granted: Bool {
        switch self {
        case .accessibility: AccessibilityGuard.isTrusted
        case .screen: ScreenCaptureGuard.isTrusted
        case .microphone: MicrophoneGuard.isTrusted
        case .speech: SpeechRecognitionGuard.isTrusted
        }
    }
    var canRequest: Bool {
        switch self {
        case .accessibility, .screen: !UserDefaults.standard.bool(forKey: "richer.requested." + rawValue)
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        case .speech: SFSpeechRecognizer.authorizationStatus() == .notDetermined
        }
    }
    func openSettings() {
        switch self {
        case .accessibility: AccessibilityGuard.openSystemPrivacySettings()
        case .screen: ScreenCaptureGuard.openSystemPrivacySettings()
        case .microphone: MicrophoneGuard.openSystemPrivacySettings()
        case .speech: SpeechRecognitionGuard.openSystemPrivacySettings()
        }
    }
    @MainActor func request() async {
        if granted || !canRequest {
            openSettings()
            return
        }
        switch self {
        case .accessibility, .screen:
            UserDefaults.standard.set(true, forKey: "richer.requested." + rawValue)
            if self == .screen { ScreenCaptureGuard.requestTrust() } else { AccessibilityGuard.requestTrust() }
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speech:
            await withCheckedContinuation { done in SpeechRecognitionGuard.requestTrust { _ in done.resume() } }
        }
    }
}

struct PermissionButton: View {
    let kind: PermissionKind
    @State private var granted = false
    @State private var canRequest = false
    @State private var requesting = false

    private func refresh() {
        granted = kind.granted
        canRequest = kind.canRequest
    }

    var body: some View {
        Button {
            requesting = true
            Task {
                await kind.request()
                refresh()
                requesting = false
            }
        } label: {
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text(canRequest ? "Allow" : "Open Settings")
            }
        }
        .disabled(requesting)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
    }
}

struct PrivacySettingsView: View {
    @State private var revision = 0
    var body: some View {
        Form {
            Section {
                Label("Enable only the features you use", systemImage: "hand.raised.fill")
                    .interfaceFont(.headline).foregroundStyle(.tint)
                Text("Typing, pasting and attaching files work without these permissions.")
                    .foregroundStyle(.secondary)
            }
            Section("Permissions") {
                ForEach(PermissionKind.allCases) { kind in
                    HStack(spacing: 12) {
                        Image(systemName: kind.symbol).interfaceFont(.title2).foregroundStyle(.tint).frame(width: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kind.title).fontWeight(.medium)
                            Text(kind.detail).foregroundStyle(.secondary).interfaceFont(.callout)
                        }
                        Spacer()
                        PermissionButton(kind: kind).id(revision)
                    }.padding(.vertical, 5)
                }
            }
            Section {
                SpeechCheck()
            }
            Section {
                Button("Re-check") { revision += 1 }
                Text("If macOS asks you to reopen Richer, save your draft first.")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

private struct SpeechCheck: View {
    @State private var recognizer = SpeechRecognizer()
    @State private var check: Task<Void, Never>?
    @State private var message: LocalizedStringKey = "Speak for five seconds. Audio and text stay in memory only."
    @State private var detected = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Label("On-device speech test", systemImage: "waveform").fontWeight(.medium)
                Text(message).interfaceFont(.callout).foregroundStyle(.secondary)
                if let error = recognizer.lastError { Text(error).interfaceFont(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            Button(check == nil ? "Test for 5 seconds" : "Stop") {
                if check != nil {
                    stop()
                    return
                }
                guard MicrophoneGuard.isTrusted, SpeechRecognitionGuard.isTrusted else {
                    message = "Allow Microphone and Speech Recognition above, then try again."
                    return
                }
                detected = false
                message = "Listening…"
                recognizer.start(
                    locale: Locale.current.identifier, localOnly: true,
                    onPartial: { if !$0.isEmpty { detected = true } },
                    onFinal: { if !$0.isEmpty { detected = true } })
                guard recognizer.isRecording else {
                    message = "Could not start speech recognition."
                    return
                }
                check = Task {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    stop()
                }
            }
        }.onDisappear { if check != nil { stop() } }
    }

    private func stop() {
        check?.cancel()
        check = nil
        recognizer.stop()
        message = detected ? "Speech detected. Microphone released." : "No speech detected. Microphone released."
    }
}
