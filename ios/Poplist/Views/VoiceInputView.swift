import SwiftUI

struct VoiceInputView: View {
    @EnvironmentObject private var voice: VoiceService
    @Environment(\.dismiss) private var dismiss

    let onCommit: ([ClassifiedTask]) async -> Void

    @State private var hasPermission = false
    @State private var isProcessing = false
    @State private var committedTranscript = ""
    @State private var pulseScale: CGFloat = 1.0

    var body: some View {
        VStack(spacing: 0) {
            // Drag handle
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(.systemFill))
                .frame(width: 36, height: 5)
                .padding(.top, 12)
                .padding(.bottom, 24)

            // Status label
            Text(statusText)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .animation(.easeInOut, value: voice.isListening)
                .padding(.bottom, 16)

            // Live transcript
            if !displayTranscript.isEmpty {
                Text(displayTranscript)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 24)
                    .animation(.easeInOut, value: displayTranscript)
            } else {
                Spacer().frame(height: 24)
            }

            // Mic button
            ZStack {
                if voice.isListening {
                    Circle()
                        .stroke(Color.secondary.opacity(0.35), lineWidth: 2)
                        .frame(width: 68, height: 68)
                        .scaleEffect(pulseScale)
                }

                Button(action: toggleListening) {
                    Image(systemName: voice.isListening ? "stop.fill" : "mic.fill")
                        .font(.title2)
                        .frame(width: 56, height: 56)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProcessing)
            }
            .frame(height: 96)

            if let error = voice.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.top, 8)
            }

            Spacer()

            // Confirm button — shown after recording stops
            if !voice.isListening && !committedTranscript.isEmpty && !isProcessing {
                Button {
                    Task { await commitTasks() }
                } label: {
                    Text(String(localized: "add_tasks"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Spacer().frame(height: 86)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .task {
            hasPermission = await voice.requestPermissions()
            if !hasPermission {
                voice.error = String(localized: "mic_permission")
            }
        }
        .onChange(of: voice.isListening) { _, listening in
            if listening {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulseScale = 1.12
                }
            } else {
                withAnimation { pulseScale = 1.0 }
            }
        }
        .onDisappear {
            if voice.isListening { voice.stopListening() }
        }
    }

    // MARK: - Computed

    private var statusText: String {
        if isProcessing { return String(localized: "adding_tasks") }
        if voice.isListening { return String(localized: "listening") }
        if !committedTranscript.isEmpty { return String(localized: "ready_to_add") }
        return String(localized: "tap_to_speak")
    }

    private var displayTranscript: String {
        voice.isListening ? voice.transcript : committedTranscript
    }

    // MARK: - Actions

    private func toggleListening() {
        if voice.isListening {
            committedTranscript = voice.transcript
            voice.stopListening()
        } else {
            guard hasPermission else {
                voice.error = String(localized: "mic_permission_short")
                return
            }
            committedTranscript = ""
            voice.startListening()
        }
    }

    private func commitTasks() async {
        guard !committedTranscript.isEmpty else { return }
        isProcessing = true
        let lang = Locale.preferredLanguages.first?.hasPrefix("ja") == true ? "ja" : "en"
        let classified = await ClassifierService.shared.classify(transcript: committedTranscript, lang: lang)
        await onCommit(classified)
        isProcessing = false
        dismiss()
    }
}
