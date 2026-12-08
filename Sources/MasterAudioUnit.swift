import AppKit
import AVFoundation
import AudioToolbox
import CoreAudioKit
import Darwin
import Foundation

struct MasterEffect: Codable, Sendable, Hashable, Identifiable {
    let type: UInt32
    let subtype: UInt32
    let manufacturer: UInt32
    let name: String
    var parameterValues: [UInt64: Double] = [:]
    var bypassed = false
    var nativeState: Data?

    var id: String { "\(type):\(subtype):\(manufacturer)" }

    fileprivate var componentDescription: AudioComponentDescription {
        AudioComponentDescription(componentType: type, componentSubType: subtype,
            componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0)
    }
}

struct MasterEffectParameter: Sendable, Identifiable {
    let address: UInt64
    let name: String
    let minValue: Double
    let maxValue: Double
    let value: Double
    let unitName: String?

    var id: UInt64 { address }
}

enum MasterAudioUnit {
    private static let sampleRate = 48_000.0
    private static let blockSize: AVAudioFrameCount = 4_096

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    final class Editor {
        let originalEffect: MasterEffect
        let viewController: NSViewController
        private let unit: AVAudioUnit

        fileprivate init(effect: MasterEffect, unit: AVAudioUnit, viewController: NSViewController) {
            originalEffect = effect
            self.unit = unit
            self.viewController = viewController
        }

        var preferredSize: NSSize {
            let sizes = [viewController.preferredContentSize, viewController.view.frame.size,
                         viewController.view.fittingSize]
            return sizes.first { $0.width.isFinite && $0.height.isFinite && $0.width > 10 && $0.height > 10 }
                ?? NSSize(width: 880, height: 560)
        }

        func storedEffect() throws -> MasterEffect {
            try MasterAudioUnit.snapshot(originalEffect, from: unit)
        }
    }

    @MainActor
    static func openEditor(for effect: MasterEffect) async throws -> Editor {
        let unit = try await makeUnit(effect)
        try Task.checkCancellation()
        let prepared = try prepareEditorUnit(unit, for: effect)
        var opened = false
        defer {
            if prepared, !opened { unit.auAudioUnit.deallocateRenderResources() }
        }

        let modernController = await unit.auAudioUnit.requestViewController()
        try Task.checkCancellation()
        if let controller = modernController ?? cocoaViewController(for: unit) {
            opened = true
            return Editor(effect: effect, unit: unit, viewController: controller)
        }
        throw Failure(message: "「\(effect.name)」沒有提供可開啟的原生 AU 介面。可以使用下方的通用參數。")
    }

    @MainActor
    private static func prepareEditorUnit(_ unit: AVAudioUnit, for effect: MasterEffect) throws -> Bool {
        let au = unit.auAudioUnit
        guard effect.manufacturer != kAudioUnitManufacturer_Apple, !au.renderResourcesAllocated,
              au.isLoadedInProcess || cocoaViewInfoLength(unit.audioUnit) != nil else { return false }

        do {
            guard au.inputBusses.count > 0, au.outputBusses.count > 0,
                  let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
                throw Failure(message: AppText.label("外掛沒有可用的音訊輸入或輸出。"))
            }
            let input = au.inputBusses[0]
            let output = au.outputBusses[0]
            let originalInput = input.format
            let originalOutput = output.format
            do {
                try input.setFormat(stereo)
                try output.setFormat(stereo)
            } catch {
                // Some editors only support the component's default channel configuration.
                if input.format != originalInput { try input.setFormat(originalInput) }
                if output.format != originalOutput { try output.setFormat(originalOutput) }
            }
            au.maximumFramesToRender = blockSize
            // Legacy Cocoa editors may read processor state on their first AppKit window attachment.
            try au.allocateRenderResources()
            return true
        } catch {
            if au.renderResourcesAllocated { au.deallocateRenderResources() }
            throw Failure(message: AppText.format("無法準備 AU「%@」的原生介面。可以使用下方的通用參數。\n%@",
                                                  effect.name, error.localizedDescription))
        }
    }

    private static func cocoaViewInfoLength(_ au: AudioUnit) -> UInt32? {
        var length: UInt32 = 0
        guard AudioUnitGetPropertyInfo(au, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &length, nil) == noErr,
              length >= MemoryLayout<AudioUnitCocoaViewInfo>.size else { return nil }
        return length
    }

    @MainActor
    private static func cocoaViewController(for unit: AVAudioUnit) -> NSViewController? {
        let au = unit.audioUnit
        guard var length = cocoaViewInfoLength(au),
              let nameOffset = MemoryLayout<AudioUnitCocoaViewInfo>.offset(of: \.mCocoaAUViewClass) else { return nil }
        let property = kAudioUnitProperty_CocoaUI
        let scope = kAudioUnitScope_Global
        let capacity = length
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(capacity),
                                                        alignment: MemoryLayout<AudioUnitCocoaViewInfo>.alignment)
        defer { storage.deallocate() }
        guard AudioUnitGetProperty(au, property, scope, 0, storage, &length) == noErr,
              length <= capacity,
              length >= MemoryLayout<AudioUnitCocoaViewInfo>.size else { return nil }
        let bundleReference = storage.load(as: Unmanaged<CFURL>?.self)
        let names = storage.advanced(by: nameOffset).assumingMemoryBound(to: Unmanaged<CFString>?.self)
        let count = (Int(length) - nameOffset) / MemoryLayout<Unmanaged<CFString>?>.stride
        let candidates = (0..<count).compactMap { names[$0]?.takeRetainedValue() as String? }
        guard let bundleLocation = bundleReference?.takeRetainedValue(),
              let bundle = Bundle(url: bundleLocation as URL) else { return nil }
        let selector = NSSelectorFromString("uiViewForAudioUnit:withSize:")
        for name in candidates {
            guard let factoryType = bundle.classNamed(name) as? NSObject.Type,
                  let method = class_getInstanceMethod(factoryType, selector),
                  let factory = (factoryType as AnyObject).perform(NSSelectorFromString("new"))?
                    .takeRetainedValue() as? NSObject else { continue }
            // The legacy factory protocol isn't imported into Swift by the SDK's AudioToolbox module.
            typealias CreateView = @convention(c) (NSObject, Selector, AudioUnit, NSSize) -> Unmanaged<NSView>?
            let makeView = unsafeBitCast(method_getImplementation(method), to: CreateView.self)
            guard let view = makeView(factory, selector, au, NSSize(width: 880, height: 560))?
                .takeUnretainedValue() else { continue }
            let controller = NSViewController()
            controller.view = view
            controller.preferredContentSize = view.frame.size
            return controller
        }
        return nil
    }

    static func availableEffects() -> [MasterEffect] {
        let description = AudioComponentDescription(componentType: kAudioUnitType_Effect,
            componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        let registered = AVAudioUnitComponentManager.shared().components(matching: description)
        var seen: Set<String> = []
        return registered.compactMap { component in
            let found = component.audioComponentDescription
            let effect = MasterEffect(type: found.componentType, subtype: found.componentSubType,
                                      manufacturer: found.componentManufacturer, name: component.name)
            return seen.insert(effect.id).inserted ? effect : nil
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func parameters(for effect: MasterEffect) async throws -> [MasterEffectParameter] {
        let unit = try await makeUnit(effect)
        return parameters(on: unit)
    }

    private static func parameters(on unit: AVAudioUnit) -> [MasterEffectParameter] {
        return (unit.auAudioUnit.parameterTree?.allParameters ?? []).compactMap { parameter in
            guard parameter.flags.contains(.flag_IsWritable), parameter.minValue.isFinite,
                  parameter.maxValue.isFinite, parameter.maxValue > parameter.minValue,
                  parameter.value.isFinite else { return nil }
            return MasterEffectParameter(address: parameter.address, name: parameter.displayName,
                                         minValue: Double(parameter.minValue), maxValue: Double(parameter.maxValue),
                                         value: Double(parameter.value), unitName: parameter.unitName)
        }
    }

    private static func snapshot(_ effect: MasterEffect, from unit: AVAudioUnit) throws -> MasterEffect {
        var updated = effect
        if let state = unit.auAudioUnit.fullStateForDocument ?? unit.auAudioUnit.fullState {
            do {
                updated.nativeState = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
                updated.parameterValues = [:]
            } catch {
                throw Failure(message: "無法儲存 AU「\(effect.name)」的完整設定。\(error.localizedDescription)")
            }
        } else {
            let values = parameters(on: unit)
            guard effect.nativeState == nil, !values.isEmpty else {
                throw Failure(message: "AU「\(effect.name)」沒有提供可儲存的設定。")
            }
            updated.parameterValues = Dictionary(values.map { ($0.address, $0.value) }, uniquingKeysWith: { _, value in value })
        }
        return updated
    }

    // The dry mix establishes the duration. Effect tails beyond the session end are excluded.
    static func render(source: URL, to destination: URL, effect: MasterEffect,
                       floatingPointOutput: Bool = false, includeTail: Bool = false) async throws -> Double {
        guard source.isFileURL, destination.isFileURL, destination.pathExtension.lowercased() == "wav",
              source.resolvingSymlinksInPath().standardizedFileURL != destination.resolvingSymlinksInPath().standardizedFileURL else {
            throw Failure(message: "請選擇和原始混音不同的 WAV 輸出位置。")
        }
        let worker = Task.detached(priority: .userInitiated) {
            let stage = destination.deletingLastPathComponent()
                .appendingPathComponent(".拍點剪歌主輸出-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: stage) }
            do {
                let unit = effect.bypassed ? nil : try await makeUnit(effect)
                try Task.checkCancellation()
                let frames = try renderOffline(source: source, to: stage, unit: unit,
                                               floatingPointOutput: floatingPointOutput, includeTail: includeTail)
                try Task.checkCancellation()
                try commit(stage, to: destination)
                return Double(frames) / sampleRate
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as Failure {
                throw failure
            } catch {
                throw Failure(message: "無法離線處理主輸出效果「\(effect.name)」。\(error.localizedDescription)")
            }
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func makeUnit(_ effect: MasterEffect) async throws -> AVAudioUnit {
        guard effect.type == kAudioUnitType_Effect,
              !AVAudioUnitComponentManager.shared().components(matching: effect.componentDescription).isEmpty else {
            throw Failure(message: "這台 Mac 找不到主輸出 AU「\(effect.name)」。請重新選擇效果或旁通。")
        }
        do {
            let unit = try await AVAudioUnit.instantiate(with: effect.componentDescription, options: [])
            if let data = effect.nativeState {
                let contents = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                guard let state = contents as? [String: Any] else {
                    throw Failure(message: "AU 已儲存的設定格式無法讀取。")
                }
                unit.auAudioUnit.fullStateForDocument = state
            }
            let tree = unit.auAudioUnit.parameterTree
            for (address, value) in effect.parameterValues {
                guard value.isFinite, let parameter = tree?.parameter(withAddress: address),
                      parameter.flags.contains(.flag_IsWritable), parameter.minValue.isFinite,
                      parameter.maxValue.isFinite else { continue }
                parameter.value = AUValue(min(Double(parameter.maxValue), max(Double(parameter.minValue), value)))
            }
            return unit
        } catch {
            throw Failure(message: "無法載入 AU「\(effect.name)」。\(error.localizedDescription)")
        }
    }

    private static func renderOffline(source: URL, to destination: URL, unit: AVAudioUnit?,
                                      floatingPointOutput: Bool, includeTail: Bool) throws -> AVAudioFramePosition {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let inputFormat = input.processingFormat
        let exactFrames = Double(input.length) / inputFormat.sampleRate * sampleRate
        guard exactFrames.isFinite, exactFrames >= 0.5, exactFrames < Double(AVAudioFramePosition.max),
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw Failure(message: "原始混音長度或格式無法用於主輸出效果。")
        }
        let target = AVAudioFramePosition(exactFrames.rounded())
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let inputMixer = AVAudioMixerNode()
        engine.attach(player)
        engine.attach(inputMixer)
        engine.connect(player, to: inputMixer, format: inputFormat)
        if let unit {
            let audioUnit = unit.auAudioUnit
            guard audioUnit.inputBusses.count > 0, audioUnit.outputBusses.count > 0 else {
                throw Failure(message: "這個 AU 缺少主輸出所需的音訊輸入或輸出。")
            }
            do {
                try audioUnit.inputBusses[0].setFormat(format)
                try audioUnit.outputBusses[0].setFormat(format)
            } catch {
                throw Failure(message: "這個 AU 無法接上 48 kHz 立體聲主輸出。請試著旁通或換一個效果。")
            }
            engine.attach(unit)
            engine.connect(inputMixer, to: unit, format: format)
            engine.connect(unit, to: engine.mainMixerNode, format: format)
        } else {
            engine.connect(inputMixer, to: engine.mainMixerNode, format: format)
        }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: blockSize)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: blockSize),
              let channels = buffer.floatChannelData else {
            throw Failure(message: "無法配置主輸出的離線音訊緩衝區。")
        }

        let output = try AVAudioFile(forWriting: destination, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: floatingPointOutput ? 32 : 24,
            AVLinearPCMIsFloatKey: floatingPointOutput
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        player.scheduleFile(input, at: nil)
        try engine.start()
        defer {
            player.stop()
            engine.stop()
        }
        player.play()

        var written: AVAudioFramePosition = 0
        var stalls = 0
        let reportedTail = includeTail ? (unit?.auAudioUnit.tailTime ?? 0) : 0
        let allowedTail = min(10, max(0, reportedTail.isNaN ? 0 : reportedTail))
        let tailFrames = min(AVAudioFramePosition((allowedTail * sampleRate).rounded()), max(0, 32_000_000 - target))
        var leftTail: [Float] = []
        var rightTail: [Float] = []
        leftTail.reserveCapacity(Int(tailFrames))
        rightTail.reserveCapacity(Int(tailFrames))
        render: while written < target + tailFrames {
            try Task.checkCancellation()
            let nextBoundary = written < target ? target : target + tailFrames
            let request = AVAudioFrameCount(min(AVAudioFramePosition(blockSize), nextBoundary - written))
            switch try engine.renderOffline(request, to: buffer) {
            case .success where buffer.frameLength > 0:
                guard buffer.frameLength <= request else {
                    throw Failure(message: "主輸出效果傳回的音訊長度不符。")
                }
                if written < target {
                    try output.write(from: buffer)
                } else {
                    let count = Int(buffer.frameLength)
                    leftTail.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: count))
                    rightTail.append(contentsOf: UnsafeBufferPointer(start: channels[1], count: count))
                }
                written += AVAudioFramePosition(buffer.frameLength)
                stalls = 0
            case .success, .cannotDoInCurrentContext, .insufficientDataFromInputNode:
                stalls += 1
                if stalls >= 32 {
                    if written >= target { break render }
                    throw Failure(message: "主輸出效果未能繼續離線處理。請試著旁通或換一個 AU。")
                }
            case .error:
                throw Failure(message: "主輸出 AU 無法離線運算。請試著旁通或換一個效果。")
            @unknown default:
                throw Failure(message: "主輸出效果傳回未知的離線運算狀態。")
            }
        }
        var heard = leftTail.count
        while heard > 0, max(abs(leftTail[heard - 1]), abs(rightTail[heard - 1])) < 0.00001 { heard -= 1 }
        let taper = heard == leftTail.count ? min(heard, 480) : 0
        for start in stride(from: 0, to: heard, by: Int(blockSize)) {
            let count = min(Int(blockSize), heard - start)
            for frame in 0..<count {
                let index = start + frame
                let gain: Float = taper == 0 ? 1 : min(1, Float(heard - index - 1) / Float(taper))
                channels[0][frame] = leftTail[index] * gain
                channels[1][frame] = rightTail[index] * gain
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try output.write(from: buffer)
        }
        return target + AVAudioFramePosition(heard)
    }

    private static func commit(_ temporary: URL, to destination: URL) throws {
        let result = temporary.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return Int32(-1) }
                return Darwin.rename(from, to)
            }
        }
        guard result == 0 else { throw Failure(message: "無法將主輸出 WAV 寫到選擇的位置。") }
    }
}
