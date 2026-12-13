import OatsCore
import SwiftUI

/// Settings: General, AI, Advanced.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TabView {
            GeneralTab(model: model).tabItem { Label("General", systemImage: "gearshape") }
            AITab(model: model).tabItem { Label("AI", systemImage: "sparkles") }
            AdvancedTab(model: model).tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
        }
        .accessibilityIdentifier("settings.tabView")
        .frame(width: 540, height: 480)
    }
}

struct GeneralTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            LabeledContent("Notes folder") {
                HStack {
                    Text(model.settings.notesFolder.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                    Button("Choose…", action: model.chooseNotesFolder)
                }
            }
            Picker("Language", selection: model.language) {
                Text("System (\(SettingsModel.languageName(OatsCore.Settings().meetingLanguage)))").tag("")
                ForEach(model.languages, id: \.self) { Text(SettingsModel.languageName($0)).tag($0) }
            }
            LabeledContent("Hotkey") {
                HStack {
                    Text(model.recordingHotkey ? "Press a shortcut…" : model.hotkey?.label ?? "Off").foregroundStyle(.secondary)
                    Button(model.recordingHotkey ? "Cancel" : "Change…") {
                        model.recordingHotkey ? model.endHotkeyRecording() : model.recordHotkey()
                    }
                    if model.hotkey != nil, !model.recordingHotkey { Button("Turn Off") { model.hotkey = nil } }
                }
            }
            Section {
                Toggle("Ask to record when a call starts", isOn: $model.settings.askToRecordCalls)
                    .accessibilityIdentifier("settings.askToRecordCalls")
                ForEach(model.settings.ignoredCallApps, id: \.self) { id in
                    LabeledContent("Not asking for \(CallApp.named(id)?.name ?? id)") {
                        Button("Ask Again") { model.settings.ignoredCallApps.removeAll { $0 == id } }
                    }
                }
            } header: { Text("Meeting detection") } footer: {
                Text("Asks when Zoom, Teams, FaceTime, Slack, a browser tab or another call app uses your microphone along with your speakers or camera. "
                    + "A recording started from the prompt stops when the call ends.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Name Meetings after calendar events", isOn: model.calendarTitles)
                    .accessibilityIdentifier("settings.titleFromCalendar")
                if model.calendarDenied {
                    LabeledContent("OpenOats isn't allowed to read your calendar.") {
                        Button("Open System Settings") { NSWorkspace.shared.open(CalendarTitles.privacySettings) }
                    }
                }
            } header: { Text("Calendar") } footer: {
                Text("Optional. After a recording, OpenOats titles the Meeting after the event you were in, one with other people "
                    + "or a call link. Your calendar is read on this Mac and isn't sent anywhere.")
                    .foregroundStyle(.secondary)
            }
            if GoogleOAuthClient.configured { GoogleSection(model: model) }
            Section {
                TextEditor(text: $model.vocabulary).font(.body).frame(height: 110)
            } header: { Text("Vocabulary") } footer: {
                Text("Names and terms, one per line. They fix misheard words in the Transcript when a Notes backend is set.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: model.refreshCalendarAccess)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshCalendarAccess() }
    }
}

/// Connect, the two features (each needing its own scope), and the Drive folder.
struct GoogleSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let google = model.settings.google
        Section {
            if google.connected {
                LabeledContent(google.email ?? "Connected") { Button("Disconnect", action: model.disconnectGoogle) }
            } else if model.googleConnecting != nil {
                LabeledContent("Finish signing in in your browser…") { Button("Cancel", action: model.cancelGoogle) }
            } else {
                LabeledContent("Google account") { Button("Connect…", action: model.connectGoogle) }
            }
            if let problem = model.googleProblem { Text(problem).foregroundStyle(.secondary) }
            Toggle("Name Meetings after Google Calendar events", isOn: $model.settings.google.calendarTitles)
                .disabled(!google.scopes.contains(.calendar))
            if google.connected, !google.scopes.contains(.calendar) {
                Text("Calendar access wasn't allowed. Disconnect and connect again to allow it.").foregroundStyle(.secondary)
            }
            Toggle("Copy Meetings to Google Drive", isOn: $model.settings.google.driveCopy)
                .disabled(!google.scopes.contains(.drive))
            if google.connected, !google.scopes.contains(.drive) {
                Text("Drive access wasn't allowed. Disconnect and connect again to allow it.").foregroundStyle(.secondary)
            }
            if google.copiesToDrive {
                if let id = google.driveFolderID {
                    LabeledContent("Drive folder") { Link("Open in Drive", destination: URL(string: "https://drive.google.com/drive/folders/\(id)")!) }
                } else {
                    TextField("Drive folder", text: $model.settings.google.driveFolderName)
                }
                if let problem = model.driveProblem { Text(problem).foregroundStyle(.secondary) }
            }
        } header: { Text("Google account") } footer: {
            Text("Optional. Event titles come from your primary Google Calendar when a recording stops. Each finished Meeting "
                + "file, and its audio if kept, is copied to a Drive folder OpenOats creates; OpenOats can't see your other files.")
                .foregroundStyle(.secondary)
        }
    }
}

struct AITab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            BackendSection(
                title: "Notes backend", offName: "None", presets: Preset<NotesBackendType>.all,
                footer: "None: the Meeting file has the Transcript only. A cloud Preset sends the Transcript to its server.",
                choice: model.choice(\.notes, presets: Preset<NotesBackendType>.all, off: .none, custom: .openAICompatible),
                config: $model.settings.notes, key: model.apiKey(\.notes), status: model.notesTest, test: model.testNotes
            )
            .accessibilityIdentifier("settings.notesBackend")
            BackendSection(
                title: "Transcription backend", offName: "On-device", presets: Preset<TranscriptionBackendType>.all,
                footer: "On-device: audio never leaves this Mac. A cloud Preset uploads the audio to its server.",
                choice: model.choice(\.transcription, presets: Preset<TranscriptionBackendType>.all, off: .onDevice, custom: .openAIStyle),
                config: $model.settings.transcription, key: model.apiKey(\.transcription), status: model.transcriptionTest,
                test: model.testTranscription
            )
            .accessibilityIdentifier("settings.transcriptionBackend")
        }
        .formStyle(.grouped)
    }
}

/// One backend slot: off, a Preset (address and model prefilled as placeholders), or a custom server.
struct BackendSection<Kind: Codable & Sendable & Hashable>: View {
    let title: String, offName: String, presets: [Preset<Kind>], footer: String
    @Binding var choice: String
    @Binding var config: BackendConfig<Kind>
    @Binding var key: String
    let status: String?
    let test: () -> Void

    var body: some View {
        Section {
            Picker("Backend", selection: $choice) {
                Text(offName).tag("")
                ForEach(presets, id: \.name) { Text($0.name).tag($0.name) }
                Text("Custom server").tag("custom")
            }
            if !choice.isEmpty {
                let preset = presets.first { $0.name == choice }
                TextField("Address", text: $config.address.orEmpty, prompt: Text(preset?.address ?? "http://localhost:8000/v1"))
                TextField("Model", text: $config.model.orEmpty, prompt: Text(preset?.model ?? "Server default"))
                if preset?.needsKey ?? true { KeyField(key: $key) }
                HStack {
                    Button("Test", action: test)
                    if let status { Text(status).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
        } header: { Text(title) } footer: { Text(footer).foregroundStyle(.secondary) }
    }
}

/// The API key, saved on Return, on leaving the field or after a pause in typing, not per keystroke.
struct KeyField: View {
    @Binding var key: String
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        SecureField("API key", text: Binding { draft ?? key } set: { draft = $0 })
            .focused($focused)
            .onSubmit(save)
            .onChange(of: focused) { if !focused { save() } }
            .task(id: draft) {
                guard draft != nil, (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                save()
            }
            .onDisappear(perform: save)
    }

    private func save() {
        if let draft, draft != key { key = draft }
        draft = nil
    }
}

struct AdvancedTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("Notes prompt") {
                TextEditor(text: model.notesPrompt).font(.body.monospaced()).frame(minHeight: 240)
                Button("Reset to Default") { model.settings.notesPrompt = nil }.disabled(model.settings.notesPrompt == nil)
            }
            Toggle("Delete audio after Processing", isOn: $model.settings.deleteAudioAfterProcessing)
            Section {
                Toggle("Share anonymous usage stats", isOn: $model.settings.shareUsage)
            } footer: {
                Text("How many Meetings are recorded, how long they are and their language, with your Mac's language and region "
                    + "and a random ID. Never audio, text, titles or names.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
