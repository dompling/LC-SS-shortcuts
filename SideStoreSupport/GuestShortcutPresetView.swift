import SwiftUI
import UIKit

@available(iOS 17.0, *)
@objc(LCGuestShortcutPresetController)
final class GuestShortcutPresetController: NSObject {
    @MainActor @objc static func makeViewController() -> UIViewController {
        UIHostingController(rootView: GuestShortcutPresetView())
    }
}

@available(iOS 17.0, *)
private struct GuestShortcutPresetView: View {
    @State private var presets: [GuestShortcutPreset] = []
    @State private var options: [String: String] = [:]
    @State private var actionID = ""
    @State private var name = ""
    @State private var error: String?

    @State private var apps: [GuestShortcutCatalog.App] = []
    @State private var appID = ""

    private var actions: [GuestShortcutCatalog.Action] {
        apps.first { $0.id == appID }?.actions ?? []
    }

    private var fields: [GuestShortcutField] {
        actions.first { $0.id == actionID }?.fields ?? []
    }

    var body: some View {
        Form {
            if let store = GuestShortcuts.presetStore {
                Section {
                    Picker("App", selection: $appID) {
                        Text("Choose an App").tag("")
                        ForEach(apps, id: \.id) { app in
                            Text(app.name).tag(app.id)
                        }
                    }
                    .onChange(of: appID) { _, _ in
                        actionID = ""
                        options = [:]
                        name = ""
                    }
                    if !appID.isEmpty {
                        Picker("Action", selection: $actionID) {
                            Text("Choose an Action").tag("")
                            ForEach(actions, id: \.id) { action in
                                Text(action.name).tag(action.id)
                            }
                        }
                        .onChange(of: actionID) { _, _ in
                            options = [:]
                            name = ""
                        }
                    }
                    if !actionID.isEmpty && fields.isEmpty {
                        Text("This action declares no parameters.")
                            .foregroundStyle(.secondary)
                    }
                    if !fields.isEmpty {
                        ForEach(fields, id: \.id) { field in
                            input(for: field)
                        }
                        if fields.contains(where: { $0.kind.isEditable }) {
                            TextField("Preset Name", text: $name)
                            Button("Save Preset") { save(to: store) }
                                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if !GuestShortcuts.supportsBackground(actionID) {
                            Text("Parameters are available. This action still needs a background adapter.")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("New Preset")
                } footer: {
                    Text("Leave fields empty to use their defaults or pass values from Shortcuts.")
                }
                if !presets.isEmpty {
                    Section("Saved Presets") {
                        ForEach(presets) { preset in
                            Text(preset.name)
                        }
                        .onDelete { offsets in
                            do {
                                for index in offsets { try store.remove(presets[index].id) }
                            } catch {
                                self.error = error.localizedDescription
                            }
                            presets = store.list()
                        }
                    }
                }
            } else {
                Text("The shared App Group is unavailable.")
            }
        }
        .onAppear {
            apps = GuestShortcuts.apps()
            presets = GuestShortcuts.presetStore?.list() ?? []
        }
        .alert("Shortcut Presets", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder private func input(for field: GuestShortcutField) -> some View {
        let value = Binding<String>(
            get: { options[field.id] ?? "" },
            set: { options[field.id] = $0.isEmpty ? nil : $0 }
        )
        let choices = field.kind.choices
        let defaultLabel = choices.first { $0.id == field.defaultValue }?.label ?? field.defaultValue
        switch field.kind {
        case .text, .integer, .decimal, .url:
            TextField(field.label, text: value, prompt: defaultLabel.map { Text($0) })
                .keyboardType(keyboardType(for: field.kind))
        case .boolean, .choice:
            Picker(field.label, selection: value) {
                Text(defaultLabel.map { "Default (\($0))" } ?? "Unset").tag("")
                ForEach(choices) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
        case .unavailable(let reason):
            LabeledContent(field.label, value: reason)
        }
    }

    private func keyboardType(for kind: GuestShortcutField.Kind) -> UIKeyboardType {
        switch kind {
        case .integer, .decimal: return .numbersAndPunctuation
        case .url: return .URL
        default: return .default
        }
    }

    private func save(to store: GuestShortcutPresetStore) {
        do {
            _ = try GuestShortcutParameters.resolve(fields: fields, preset: options, requireComplete: false)
            try store.save(GuestShortcutPreset(actionID: actionID, name: name.trimmingCharacters(in: .whitespacesAndNewlines), values: options))
            presets = store.list()
            name = ""
            options = [:]
        } catch {
            self.error = error.localizedDescription
        }
    }
}
