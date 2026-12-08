import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showKey = false
    @State private var fetchedModels: [String] = []
    @State private var isLoadingModels = false
    @State private var modelFetchMessage: String? = nil
    @State private var newOverrideKey = ""
    @State private var newOverrideType = ""

    private var modelOptions: [String] {
        let base = fetchedModels.isEmpty ? AppSettings.availableGeminiModels : fetchedModels
        let current = store.workspace.settings.geminiModel
        if !current.isEmpty && !base.contains(current) {
            return [current] + base
        }
        return base
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        if showKey {
                            TextField("AIza...", text: $store.workspace.settings.geminiApiKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("AIza...", text: $store.workspace.settings.geminiApiKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Button(showKey ? "Hide" : "Show") {
                            showKey.toggle()
                        }
                        .font(.caption)
                    }

                    Picker("Gemini Model", selection: $store.workspace.settings.geminiModel) {
                        ForEach(modelOptions, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }

                    HStack {
                        Text("Custom Model ID")
                            .font(.subheadline)
                        TextField("gemini-3.8-flash", text: $store.workspace.settings.geminiModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .font(.caption.monospaced())
                    }

                    Button {
                        Task { await loadModelsForKey() }
                    } label: {
                        HStack {
                            Label("Fetch Available Models for API Key", systemImage: "arrow.clockwise")
                            if isLoadingModels {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(store.workspace.settings.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoadingModels)

                    if let modelFetchMessage {
                        Text(modelFetchMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Toggle(isOn: $store.workspace.settings.preferGeminiWhenKeyPresent) {
                        Label {
                            Text("Use Gemini Vision when key is set")
                        } icon: {
                            SettingIconBadge(systemName: "sparkles", color: Color(red: 0.31, green: 0.34, blue: 0.82))
                        }
                    }
                } header: {
                    Text("Vision AI Engine")
                } footer: {
                    Text("Offline scanning reads each block's QR code for the exact From number and uses CoreImage-enhanced Apple Vision on the cropped back ticket for the To number. Optionally add a Gemini API key above to use Gemini Vision first.")
                }

                Section {
                    Toggle(isOn: $store.workspace.settings.blockOutOfStockEntries) {
                        Label {
                            Text("Block Saving Entries Not in Stock")
                        } icon: {
                            SettingIconBadge(systemName: "exclamationmark.shield.fill", color: .orange)
                        }
                    }
                    HStack {
                        Label {
                            Text("Overlap Barrier")
                        } icon: {
                            SettingIconBadge(systemName: "hand.raised.fill", color: .red)
                        }
                        Spacer()
                        Text("Always Active")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.14))
                            .foregroundColor(.green)
                            .clipShape(Capsule())
                    }
                } header: {
                    Text("Stock & Overlap Barriers")
                }

                Section {
                    endOffsetStepper(seriesCount: 5, label: "5-Same Tickets (e.g. M5, E5, D5)")
                    endOffsetStepper(seriesCount: 10, label: "10-Same Tickets (e.g. M10, E10, D10)")
                } header: {
                    Text("End-Digit Photo Rules")
                } footer: {
                    Text("Automatically adds +4 to the peeking last ticket number for 5-same bundles and +1 for 10-same bundles.")
                }

                Section {
                    seriesSuffixField(seriesCount: 5, label: "5 series suffix")
                    seriesSuffixField(seriesCount: 10, label: "10 series suffix")
                    seriesSuffixField(seriesCount: 30, label: "30 series suffix")
                    seriesSuffixField(seriesCount: 50, label: "50 series suffix")
                    seriesSuffixField(seriesCount: 100, label: "100 series suffix")
                    seriesSuffixField(seriesCount: 200, label: "200 series suffix")
                } header: {
                    Text("Type Mapping (Time + Series)")
                } footer: {
                    Text("Combined with Draw Time (M / E / D), e.g., M + 501 = M501, E + 504 = E504.")
                }

                Section("Custom Group Overrides") {
                    ForEach(store.workspace.settings.typeMapping.groupOverrides.keys.sorted(), id: \.self) { key in
                        HStack {
                            Text(key)
                                .font(.subheadline.monospaced())
                            Spacer()
                            Text(store.workspace.settings.typeMapping.groupOverrides[key] ?? "")
                                .font(.subheadline.weight(.semibold).monospaced())
                        }
                    }
                    .onDelete { offsets in
                        let keys = store.workspace.settings.typeMapping.groupOverrides.keys.sorted()
                        for idx in offsets {
                            store.workspace.settings.typeMapping.groupOverrides.removeValue(forKey: keys[idx])
                        }
                        store.revalidateAllEntries()
                        store.save()
                    }

                    HStack {
                        TextField("M:50A:100", text: $newOverrideKey)
                            .textInputAutocapitalization(.characters)
                            .font(.caption.monospaced())
                        TextField("M502", text: $newOverrideType)
                            .textInputAutocapitalization(.characters)
                            .font(.caption.monospaced())
                        Button("Add") {
                            let k = newOverrideKey.trimmingCharacters(in: .whitespaces).uppercased()
                            let v = newOverrideType.trimmingCharacters(in: .whitespaces).uppercased()
                            guard !k.isEmpty, !v.isEmpty else { return }
                            store.workspace.settings.typeMapping.groupOverrides[k] = v
                            newOverrideKey = ""
                            newOverrideType = ""
                            store.revalidateAllEntries()
                            store.save()
                        }
                        .disabled(newOverrideKey.isEmpty || newOverrideType.isEmpty)
                    }
                }
            }
            .navigationTitle("Settings")
            .onChange(of: store.workspace.settings) { _ in
                store.save()
            }
        }
    }

    private func endOffsetStepper(seriesCount: Int, label: String) -> some View {
        let current = store.workspace.settings.typeMapping.endDigitOffsets[seriesCount] ?? 0
        return Stepper(value: Binding(
            get: { current },
            set: { newVal in
                store.workspace.settings.typeMapping.endDigitOffsets[seriesCount] = newVal
                store.revalidateAllEntries()
                store.save()
            }
        ), in: 0...9) {
            HStack {
                Text(label)
                    .font(.subheadline)
                Spacer()
                Text("+\(current)")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundColor(AppTheme.accent)
            }
        }
    }

    private func seriesSuffixField(seriesCount: Int, label: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("Suffix", text: Binding(
                get: { store.workspace.settings.typeMapping.seriesSuffixMap[seriesCount] ?? "\(seriesCount)" },
                set: { newVal in
                    store.workspace.settings.typeMapping.seriesSuffixMap[seriesCount] = newVal.trimmingCharacters(in: .whitespaces)
                    store.revalidateAllEntries()
                    store.save()
                }
            ))
            .multilineTextAlignment(.trailing)
            .frame(width: 90)
            .textFieldStyle(.roundedBorder)
        }
    }

    private func loadModelsForKey() async {
        isLoadingModels = true
        modelFetchMessage = nil
        defer { isLoadingModels = false }

        do {
            let service = GeminiVisionService()
            let models = try await service.fetchAvailableModels(apiKey: store.workspace.settings.geminiApiKey)
            if models.isEmpty {
                modelFetchMessage = "No generateContent Gemini models returned for this key."
            } else {
                fetchedModels = models
                if !models.contains(store.workspace.settings.geminiModel) {
                    store.workspace.settings.geminiModel = models.first ?? AppSettings.defaultGeminiModel
                }
                modelFetchMessage = "Loaded \(models.count) active models from your API key."
            }
        } catch {
            modelFetchMessage = error.localizedDescription
        }
    }
}
