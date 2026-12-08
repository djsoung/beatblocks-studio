import SwiftUI

struct TrackEffectPanel: View {
    @ObservedObject var model: SessionModel
    let trackID: UUID

    var body: some View {
        InsertEffectPanel(title: "音軌效果", selected: Binding(
            get: { model.session.tracks.first { $0.id == trackID }?.effect },
            set: { model.setTrackEffect($0, on: trackID) }
        ), disabled: model.busy != nil)
    }
}

struct InsertEffectPanel: View {
    let title: String
    @Binding var selected: TrackEffect?
    let disabled: Bool

    @State private var effects: [TrackEffect] = []
    @State private var parameters: [MasterEffectParameter] = []
    @State private var draft: [UInt64: Double] = [:]
    @State private var loading = false
    @State private var loadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AppText.label(title)).font(.headline)
            Picker(AppText.label("外掛"), selection: Binding(
                get: { selected?.id },
                set: { id in
                    guard id != selected?.id else { return }
                    if let id {
                        guard let effect = effects.first(where: { $0.id == id }) else { return }
                        selected = effect
                    } else {
                        selected = nil
                    }
                }
            )) {
                Text(AppText.label("無效果")).tag(nil as String?)
                if let selected, !effects.contains(where: { $0.id == selected.id }) {
                    Text(verbatim: effectLabel(selected)).tag(Optional(selected.id))
                }
                ForEach(effects) { effect in
                    Text(verbatim: effectLabel(effect)).tag(Optional(effect.id))
                }
            }
            if let effect = selected {
                Toggle(AppText.label("旁通"), isOn: Binding(
                    get: { self.selected?.bypassed ?? false },
                    set: { value in
                        guard var current = selected, current.id == effect.id else { return }
                        current.bypassed = value
                        selected = current
                    }
                )).toggleStyle(.checkbox)
                if loading {
                    ProgressView().controlSize(.small)
                } else if let loadError {
                    Text(verbatim: loadError).font(.caption).foregroundStyle(.orange)
                } else if !parameters.isEmpty {
                    parameterControls(effect)
                }
            }
        }
        .disabled(disabled)
        .frame(width: 330)
        .padding(14)
        .onAppear { effects = TrackEffect.availableEffects() }
        .task(id: selected) { await loadParameters(selected) }
    }

    private func effectLabel(_ effect: TrackEffect) -> String {
        let format = effect.isBundled ? AppText.label("內建 VST3") : effect.formatName
        return "\(effect.name) · \(format)"
    }

    private func parameterControls(_ effect: TrackEffect) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(parameters) { parameter in
                        let value = draft[parameter.address] ?? parameter.value
                        VStack(spacing: 2) {
                            HStack {
                                Text(verbatim: parameter.name).lineLimit(1)
                                Spacer(minLength: 4)
                                if effect.formatName == "VST3" {
                                    Text(value, format: .percent.precision(.fractionLength(0)))
                                } else {
                                    Text(value, format: .number.precision(.fractionLength(0...2)))
                                    if let unit = parameter.unitName { Text(verbatim: unit) }
                                }
                            }.monospacedDigit()
                            Slider(value: Binding(
                                get: { draft[parameter.address] ?? parameter.value },
                                set: { draft[parameter.address] = $0 }
                            ), in: parameter.minValue...parameter.maxValue)
                            .accessibilityLabel(parameter.name)
                        }.font(.caption)
                    }
                }
            }.frame(maxHeight: 240)
            Button(AppText.label("套用參數")) {
                guard var current = selected, current == effect else { return }
                current.setParameters(draft)
                selected = current
                draft = [:]
            }.disabled(draft.isEmpty)
        }
    }

    private func loadParameters(_ effect: TrackEffect?) async {
        guard !Task.isCancelled, selected == effect else { return }
        parameters = []
        draft = [:]
        loadError = nil
        loading = false
        guard let effect, !effect.bypassed else { return }
        loading = true
        do {
            let values = try await effect.parameters()
            guard !Task.isCancelled, selected == effect else { return }
            parameters = values
        } catch {
            guard !Task.isCancelled, selected == effect else { return }
            loadError = error.localizedDescription
        }
        loading = false
    }
}
