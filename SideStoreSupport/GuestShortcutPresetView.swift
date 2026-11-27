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

    private struct ActionOption: Identifiable {
        let id: String
        let label: String
    }

    private var fields: [GuestShortcutField] {
        GuestShortcuts.fields(for: actionID) ?? []
    }

    var body: some View {
        Form {
            if let store = GuestShortcuts.presetStore {
                Section {
                    let actions = GuestShortcuts.apps().flatMap { app in
                        app.actions.compactMap { action -> ActionOption? in
                            guard GuestShortcuts.fields(for: action.id)?.isEmpty == false else { return nil }
                            return ActionOption(id: action.id, label: "\(app.name) · \(action.name)")
                        }
                    }
                    Picker("Action", selection: $actionID) {
                        Text("Choose an Action").tag("")
                        ForEach(actions) { action in
                            Text(action.label).tag(action.id)
                        }
                    }
                    .onChange(of: actionID) { _, _ in options = [:] }
                    if !fields.isEmpty {
                        TextField("Preset Name", text: $name)
                        ForEach(fields, id: \.id) { field in
                            input(for: field)
                        }
                        Button("Save Preset") { save(to: store) }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
        .onAppear { presets = GuestShortcuts.presetStore?.list() ?? [] }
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
        switch field.kind {
        case .text:
            TextField(field.label, text: value)
        case .integer:
            TextField(field.label, text: value, prompt: field.defaultValue.map { Text($0) })
                .keyboardType(.numbersAndPunctuation)
        case .boolean:
            fieldPicker(field, choices: ["true", "false"], value: value)
        case .choice(let choices):
            fieldPicker(field, choices: choices, value: value)
        }
    }

    private func fieldPicker(_ field: GuestShortcutField, choices: [String], value: Binding<String>) -> some View {
        Picker(field.label, selection: value) {
            Text(field.defaultValue.map { "Default (\($0))" } ?? "Unset").tag("")
            ForEach(choices, id: \.self) { choice in Text(choice).tag(choice) }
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
