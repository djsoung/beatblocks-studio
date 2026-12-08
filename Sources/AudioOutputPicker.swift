import CoreAudio
import SwiftUI

struct AudioOutputDevice: Identifiable {
    let id: String
    let name: String

    static let preferenceKey = "beatblocks.audioOutputUID"

    static var selectedUID: String? {
        guard let uid = UserDefaults.standard.string(forKey: preferenceKey), !uid.isEmpty,
              available().contains(where: { $0.id == uid }) else { return nil }
        return uid
    }

    static func available() -> [Self] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        guard !ids.isEmpty,
              AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var output = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                   mScope: kAudioDevicePropertyScopeOutput,
                                                   mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &output, 0, nil, &size) == noErr, size > 0,
                  let uid = string(kAudioDevicePropertyDeviceUID, on: id),
                  let name = string(kAudioObjectPropertyName, on: id) else { return nil }
            return Self(id: uid, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func string(_ selector: AudioObjectPropertySelector, on device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let result = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard result == noErr, let value else { return nil }
        return value as String
    }
}

struct AudioOutputPicker: View {
    let model: SessionModel
    @AppStorage(AudioOutputDevice.preferenceKey) private var selection = ""
    @State private var devices: [AudioOutputDevice] = []

    var body: some View {
        HStack(spacing: 8) {
            Picker("聲音輸出裝置", selection: $selection) {
                Text("系統預設").tag("")
                if !selection.isEmpty, !devices.contains(where: { $0.id == selection }) {
                    Text("上次選取的裝置未連線").tag(selection)
                }
                ForEach(devices) { device in
                    Text(verbatim: device.name).tag(device.id)
                }
            }
            Button("重新整理輸出裝置", systemImage: "arrow.clockwise") { refresh() }
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .help("重新整理輸出裝置")
        }
        .onAppear { refresh() }
        .onChange(of: selection) { _, _ in model.applyAudioOutputSelection() }
    }

    private func refresh() {
        devices = AudioOutputDevice.available()
        model.applyAudioOutputSelection()
    }
}
