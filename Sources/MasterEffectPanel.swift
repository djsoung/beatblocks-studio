import SwiftUI

struct MasterEffectPanel: View {
    @ObservedObject var model: SessionModel
    @AppStorage("beatblocks.language") private var language: AppLanguage = .traditionalChinese
    @State private var effects: [MasterEffect] = []
    @State private var parameters: [MasterEffectParameter] = []
    @State private var draft: [UInt64: Double] = [:]
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        let selected = model.session.masterEffect
        VStack(alignment: .leading, spacing: 12) {
            Text("Main Out 主輸出效果").font(.headline)
            Picker("Audio Unit", selection: Binding(
                get: { model.session.masterEffect?.id },
                set: { id in
                    if id == nil { model.setMasterEffect(nil) }
                    else if let effect = effects.first(where: { $0.id == id }) { model.setMasterEffect(effect) }
                }
            )) {
                Text("無效果").tag(nil as String?)
                if let selected, !effects.contains(where: { $0.id == selected.id }) {
                    Text(selected.name).tag(Optional(selected.id))
                }
                ForEach(effects) { effect in
                    Text(effect.name).tag(Optional(effect.id))
                }
            }
            .disabled(model.busy != nil)

            if let selected {
                Toggle("旁通", isOn: Binding(
                    get: { model.session.masterEffect?.bypassed ?? false },
                    set: { value in
                        var updated = selected
                        updated.bypassed = value
                        model.setMasterEffect(updated)
                    }
                ))
                .toggleStyle(.checkbox)
                .disabled(model.busy != nil)

                if let error {
                    Text(error).foregroundStyle(.orange).font(.callout)
                } else if loading {
                    ProgressView().controlSize(.small)
                } else if !parameters.isEmpty {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(parameters) { parameter in
                                parameterRow(parameter)
                            }
                        }
                    }
                    .frame(maxHeight: 240)
                    Button("套用參數") {
                        var updated = selected
                        for (address, value) in draft { updated.parameterValues[address] = value }
                        model.setMasterEffect(updated)
                        draft = [:]
                    }
                    .disabled(draft.isEmpty || model.busy != nil)
                }
            }
            Text("效果會用於多軌預聽及混音匯出。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 320)
        .padding(14)
        .onAppear { effects = MasterAudioUnit.availableEffects() }
        .task(id: selected) { await loadParameters(selected) }
        .environment(\.locale, language.locale)
    }

    private func parameterRow(_ parameter: MasterEffectParameter) -> some View {
        let value = draft[parameter.address] ?? parameter.value
        return VStack(spacing: 1) {
            HStack {
                Text(parameter.name).lineLimit(1)
                Spacer(minLength: 4)
                Text(value, format: .number.precision(.fractionLength(0...2))).monospacedDigit()
                if let unit = parameter.unitName { Text(unit) }
            }
            Slider(value: Binding(
                get: { draft[parameter.address] ?? parameter.value },
                set: { draft[parameter.address] = $0 }
            ), in: parameter.minValue...parameter.maxValue)
            .accessibilityLabel(parameter.name)
        }
        .font(.caption)
    }

    private func loadParameters(_ effect: MasterEffect?) async {
        parameters = []
        draft = [:]
        error = nil
        loading = false
        guard let effect, !effect.bypassed else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let values = try await MasterAudioUnit.parameters(for: effect)
            guard !Task.isCancelled else { return }
            parameters = values
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}
