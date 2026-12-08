#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>
#include "pluginterfaces/base/ipluginbase.h"
#include "pluginterfaces/vst/ivstaudioprocessor.h"
#include "pluginterfaces/vst/ivsteditcontroller.h"
#include "pluginterfaces/vst/ivsthostapplication.h"
#include "pluginterfaces/vst/ivstmessage.h"
#include "pluginterfaces/vst/ivstparameterchanges.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <map>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <variant>
#include <vector>

using namespace Steinberg;
using namespace Steinberg::Vst;

namespace {
constexpr double sampleRate = 48000;
constexpr int32 blockSize = 1024;

void require(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message);
}

bool sameID(const TUID first, const TUID second) { return std::memcmp(first, second, sizeof(TUID)) == 0; }

template <typename T> struct Releaser {
    void operator()(T* object) const { if (object) object->release(); }
};
template <typename T> using Interface = std::unique_ptr<T, Releaser<T>>;

template <typename T> Interface<T> query(FUnknown* object, const TUID iid) {
    void* result = nullptr;
    if (object) object->queryInterface(iid, &result);
    return Interface<T>(static_cast<T*>(result));
}

struct CFReleaseObject {
    void operator()(const void* object) const { if (object) CFRelease(object); }
};
template <typename T> using CFObject = std::unique_ptr<const T, CFReleaseObject>;

CFObject<__CFURL> fileURL(const char* path, bool directory) {
    return CFObject<__CFURL>(CFURLCreateFromFileSystemRepresentation(nullptr,
        reinterpret_cast<const UInt8*>(path), std::strlen(path), directory));
}

class Module {
    CFBundleRef bundle = nullptr;
    bool (*exit)() = nullptr;
public:
    Interface<IPluginFactory> factory;
    explicit Module(const char* path) {
        const auto url = fileURL(path, true);
        require(bool(url), "Invalid VST3 package path.");
        bundle = CFBundleCreate(nullptr, url.get());
        try {
            require(bundle && CFBundleLoadExecutable(bundle), "VST3 package could not load for Apple silicon.");
            auto entry = symbol<bool (*)(CFBundleRef)>(CFSTR("bundleEntry"));
            auto leave = symbol<bool (*)()>(CFSTR("bundleExit"));
            auto create = symbol<IPluginFactory* (*)()>(CFSTR("GetPluginFactory"));
            require(entry && leave && create, "Missing VST3 bundle entry points.");
            require(entry(bundle), "VST3 initialization was rejected.");
            exit = leave;
            factory.reset(create());
            require(bool(factory), "VST3 package did not supply a factory.");
        } catch (...) { close(); throw; }
    }
    ~Module() { close(); }
    Module(const Module&) = delete;
    Module& operator=(const Module&) = delete;
private:
    template <typename T> T symbol(CFStringRef name) {
        return reinterpret_cast<T>(CFBundleGetFunctionPointerForName(bundle, name));
    }
    void close() {
        factory.reset();
        if (exit) exit();
        if (bundle) CFRelease(bundle);
    }
};

template <typename T> class HostObject : public T {
    const char* interfaceID;
    std::atomic<uint32> references {1};
protected:
    explicit HostObject(const TUID iid) : interfaceID(iid) {}
    virtual ~HostObject() = default;
public:
    tresult PLUGIN_API queryInterface(const TUID iid, void** object) override {
        if (!object) return kInvalidArgument;
        *object = nullptr;
        if (!iid || (!sameID(iid, FUnknown_iid) && !sameID(iid, interfaceID))) return kNoInterface;
        *object = static_cast<T*>(this);
        addRef();
        return kResultOk;
    }
    uint32 PLUGIN_API addRef() override { return ++references; }
    uint32 PLUGIN_API release() override {
        const auto remaining = --references;
        if (!remaining) delete this;
        return remaining;
    }
};

class HostAttributes final : public HostObject<IAttributeList> {
    using Text = std::basic_string<TChar>;
    using Bytes = std::vector<uint8>;
    using Value = std::variant<int64, double, Text, Bytes>;
    std::map<std::string, Value, std::less<>> attributes;

    template <typename T> tresult store(AttrID id, T&& value) {
        if (!id) return kInvalidArgument;
        try {
            attributes.insert_or_assign(id, std::forward<T>(value));
            return kResultOk;
        } catch (const std::bad_alloc&) {
            return kOutOfMemory;
        }
    }

    template <typename T> const T* read(AttrID id) const {
        const auto found = attributes.find(id);
        return found == attributes.end() ? nullptr : std::get_if<T>(&found->second);
    }

    template <typename T> tresult getNumber(AttrID id, T& value) const {
        if (!id) return kInvalidArgument;
        const auto* found = read<T>(id);
        if (!found) return kResultFalse;
        value = *found;
        return kResultOk;
    }
public:
    HostAttributes() : HostObject(IAttributeList_iid) {}
    tresult PLUGIN_API setInt(AttrID id, int64 value) override { return store(id, value); }
    tresult PLUGIN_API getInt(AttrID id, int64& value) override { return getNumber(id, value); }
    tresult PLUGIN_API setFloat(AttrID id, double value) override { return store(id, value); }
    tresult PLUGIN_API getFloat(AttrID id, double& value) override { return getNumber(id, value); }
    tresult PLUGIN_API setString(AttrID id, const TChar* value) override {
        if (!id || !value) return kInvalidArgument;
        try { return store(id, Text(value)); }
        catch (const std::bad_alloc&) { return kOutOfMemory; }
    }
    tresult PLUGIN_API getString(AttrID id, TChar* value, uint32 sizeInBytes) override {
        const auto capacity = sizeInBytes / sizeof(TChar);
        if (!id || !value || capacity == 0) return kInvalidArgument;
        const auto* found = read<Text>(id);
        if (!found) return kResultFalse;
        const auto count = std::min(found->size(), capacity - 1);
        std::copy_n(found->data(), count, value);
        value[count] = 0;
        return kResultOk;
    }
    tresult PLUGIN_API setBinary(AttrID id, const void* data, uint32 sizeInBytes) override {
        if (!id || (!data && sizeInBytes)) return kInvalidArgument;
        try {
            const auto* bytes = static_cast<const uint8*>(data);
            return store(id, sizeInBytes ? Bytes(bytes, bytes + sizeInBytes) : Bytes {});
        } catch (const std::bad_alloc&) {
            return kOutOfMemory;
        }
    }
    tresult PLUGIN_API getBinary(AttrID id, const void*& data, uint32& sizeInBytes) override {
        data = nullptr;
        sizeInBytes = 0;
        if (!id) return kInvalidArgument;
        const auto* found = read<Bytes>(id);
        if (!found) return kResultFalse;
        data = found->data();
        sizeInBytes = static_cast<uint32>(found->size());
        return kResultOk;
    }
};

class HostMessage final : public HostObject<IMessage> {
    std::optional<std::string> identifier;
    Interface<IAttributeList> attributes {new HostAttributes};
public:
    HostMessage() : HostObject(IMessage_iid) {}
    FIDString PLUGIN_API getMessageID() override { return identifier ? identifier->c_str() : nullptr; }
    void PLUGIN_API setMessageID(FIDString id) override {
        if (!id) { identifier.reset(); return; }
        try { identifier = id; }
        catch (const std::bad_alloc&) {}
    }
    IAttributeList* PLUGIN_API getAttributes() override { return attributes.get(); }
};

class Host : public IHostApplication, public IComponentHandler {
public:
    tresult PLUGIN_API queryInterface(const TUID iid, void** object) override {
        *object = nullptr;
        if (sameID(iid, FUnknown_iid) || sameID(iid, IHostApplication_iid)) *object = static_cast<IHostApplication*>(this);
        if (sameID(iid, IComponentHandler_iid)) *object = static_cast<IComponentHandler*>(this);
        return *object ? kResultOk : kNoInterface;
    }
    uint32 PLUGIN_API addRef() override { return 1; }
    uint32 PLUGIN_API release() override { return 1; }
    tresult PLUGIN_API getName(String128 name) override {
        const char16_t title[] = u"BeatBlocks Studio";
        std::copy(std::begin(title), std::end(title), name);
        return kResultOk;
    }
    tresult PLUGIN_API createInstance(TUID classID, TUID iid, void** object) override {
        if (!object) return kInvalidArgument;
        *object = nullptr;
        if (!classID || !iid) return kInvalidArgument;
        try {
            if (sameID(classID, IMessage_iid) && (sameID(iid, IMessage_iid) || sameID(iid, FUnknown_iid))) {
                *object = static_cast<IMessage*>(new HostMessage);
            } else if (sameID(classID, IAttributeList_iid) &&
                       (sameID(iid, IAttributeList_iid) || sameID(iid, FUnknown_iid))) {
                *object = static_cast<IAttributeList*>(new HostAttributes);
            }
        } catch (const std::bad_alloc&) {
            return kOutOfMemory;
        }
        return *object ? kResultOk : kNoInterface;
    }
    tresult PLUGIN_API beginEdit(ParamID) override { return kResultOk; }
    tresult PLUGIN_API performEdit(ParamID, ParamValue) override { return kResultOk; }
    tresult PLUGIN_API endEdit(ParamID) override { return kResultOk; }
    tresult PLUGIN_API restartComponent(int32) override { return kResultOk; }
};

std::string identifier(const TUID value) {
    constexpr char digits[] = "0123456789ABCDEF";
    std::string result;
    for (size_t index = 0; index < sizeof(TUID); ++index) {
        auto byte = static_cast<unsigned char>(value[index]);
        result += digits[byte >> 4];
        result += digits[byte & 15];
    }
    return result;
}

PClassInfo selectEffect(IPluginFactory& factory, const std::string& requested) {
    auto extended = query<IPluginFactory2>(&factory, IPluginFactory2_iid);
    const int32 count = std::min<int32>(factory.countClasses(), 4096);
    for (int32 index = 0; index < count; ++index) {
        PClassInfo cls {};
        if (factory.getClassInfo(index, &cls) != kResultOk ||
            std::strncmp(cls.category, kVstAudioEffectClass, sizeof(cls.category)) != 0) continue;
        if (requested != "-" && requested != identifier(cls.cid)) continue;
        PClassInfo2 info {};
        if (extended && extended->getClassInfo2(index, &info) == kResultOk &&
            std::string(info.subCategories, strnlen(info.subCategories, sizeof(info.subCategories))).find("Instrument") != std::string::npos) continue;
        return cls;
    }
    throw std::runtime_error("This package does not contain the selected insert effect.");
}

class Effect {
    Host host;
    Interface<IPluginFactory3> hostFactory;
    Interface<IComponent> component;
    Interface<IAudioProcessor> processor;
    Interface<IEditController> controller;
    Interface<IConnectionPoint> componentConnection;
    Interface<IConnectionPoint> controllerConnection;
    bool initialized = false;
    bool controllerInitialized = false;
    bool componentConnected = false;
    bool controllerConnected = false;
    bool active = false;
    bool processing = false;
public:
    Effect(IPluginFactory& factory, const char* classID) {
        try {
            hostFactory = query<IPluginFactory3>(&factory, IPluginFactory3_iid);
            if (hostFactory) hostFactory->setHostContext(static_cast<IHostApplication*>(&host));
            const auto cls = selectEffect(factory, classID);
            void* instance = nullptr;
            require(factory.createInstance(cls.cid, IComponent_iid, &instance) == kResultOk && instance,
                    "Could not instantiate VST3 component.");
            component.reset(static_cast<IComponent*>(instance));
            // kSimple uses the same stereo insert bus arrangement for both preview and exported processing.
            component->setIoMode(kSimple);
            require(component->initialize(static_cast<IHostApplication*>(&host)) == kResultOk, "Effect initialization failed.");
            initialized = true;
            processor = query<IAudioProcessor>(component.get(), IAudioProcessor_iid);
            require(bool(processor), "VST3 does not expose an audio processor.");
            controller = query<IEditController>(component.get(), IEditController_iid);
            if (!controller) {
                TUID uid {};
                if (component->getControllerClassId(uid) == kResultOk) {
                    void* found = nullptr;
                    if (factory.createInstance(uid, IEditController_iid, &found) == kResultOk && found) {
                        controller.reset(static_cast<IEditController*>(found));
                        controllerInitialized = controller->initialize(static_cast<IHostApplication*>(&host)) == kResultOk;
                        if (!controllerInitialized) controller.reset();
                    }
                }
            }
            if (controller) controller->setComponentHandler(&host);
            if (controllerInitialized) {
                componentConnection = query<IConnectionPoint>(component.get(), IConnectionPoint_iid);
                controllerConnection = query<IConnectionPoint>(controller.get(), IConnectionPoint_iid);
                if (componentConnection && controllerConnection) {
                    componentConnected = componentConnection->connect(controllerConnection.get()) == kResultOk;
                    controllerConnected = controllerConnection->connect(componentConnection.get()) == kResultOk;
                }
            }
        } catch (...) { close(); throw; }
    }
    ~Effect() { close(); }

    IEditController* edit() { return controller.get(); }
    IAudioProcessor& audio() { return *processor; }

    void start() {
        require(processor->canProcessSampleSize(kSample32) == kResultOk, "Effect does not support 32-bit audio.");
        const auto inputs = component->getBusCount(kAudio, kInput);
        const auto outputs = component->getBusCount(kAudio, kOutput);
        require(inputs > 0 && inputs <= 32 && outputs > 0 && outputs <= 32, "Effect has no supported main audio buses.");
        std::vector<SpeakerArrangement> inputArrangements(inputs), outputArrangements(outputs);
        for (int index = 0; index < inputs; ++index) processor->getBusArrangement(kInput, index, inputArrangements[index]);
        for (int index = 0; index < outputs; ++index) processor->getBusArrangement(kOutput, index, outputArrangements[index]);
        inputArrangements[0] = outputArrangements[0] = SpeakerArr::kStereo;
        processor->setBusArrangements(inputArrangements.data(), inputs, outputArrangements.data(), outputs);
        for (const auto direction : {kInput, kOutput}) {
            BusInfo bus {};
            require(component->getBusInfo(kAudio, direction, 0, bus) == kResultOk &&
                bus.busType == kMain && bus.channelCount == 2, "Effect requires a different channel configuration.");
            const auto count = direction == kInput ? inputs : outputs;
            for (int index = 0; index < count; ++index) component->activateBus(kAudio, direction, index, index == 0);
        }
        ProcessSetup setup {kOffline, kSample32, blockSize, sampleRate};
        require(processor->setupProcessing(setup) == kResultOk, "Effect refused offline processing.");
        require(component->setActive(true) == kResultOk, "Effect activation failed.");
        active = true;
        const auto result = processor->setProcessing(true);
        require(result == kResultOk || result == kNotImplemented, "Effect refused to start processing.");
        processing = true;
    }
private:
    void close() {
        if (processing) processor->setProcessing(false);
        if (active) component->setActive(false);
        if (componentConnected) componentConnection->disconnect(controllerConnection.get());
        if (controllerConnected) controllerConnection->disconnect(componentConnection.get());
        if (controller) controller->setComponentHandler(nullptr);
        if (controllerInitialized) controller->terminate();
        if (initialized) component->terminate();
        if (hostFactory) hostFactory->setHostContext(nullptr);
    }
};

class ValueQueue : public IParamValueQueue {
    ParamID id;
    ParamValue value;
public:
    ValueQueue(ParamID id, ParamValue value) : id(id), value(value) {}
    tresult PLUGIN_API queryInterface(const TUID iid, void** out) override {
        *out = nullptr;
        if (sameID(iid, FUnknown_iid) || sameID(iid, IParamValueQueue_iid)) *out = static_cast<IParamValueQueue*>(this);
        return *out ? kResultOk : kNoInterface;
    }
    uint32 PLUGIN_API addRef() override { return 1; }
    uint32 PLUGIN_API release() override { return 1; }
    ParamID PLUGIN_API getParameterId() override { return id; }
    int32 PLUGIN_API getPointCount() override { return 1; }
    tresult PLUGIN_API getPoint(int32 index, int32& offset, ParamValue& point) override {
        if (index != 0) return kResultFalse;
        offset = 0; point = value;
        return kResultOk;
    }
    tresult PLUGIN_API addPoint(int32, ParamValue, int32&) override { return kNotImplemented; }
};

class Changes : public IParameterChanges {
    std::vector<ValueQueue> values;
public:
    explicit Changes(const std::map<ParamID, ParamValue>& overrides) {
        for (const auto& pair : overrides) values.emplace_back(pair.first, pair.second);
    }
    tresult PLUGIN_API queryInterface(const TUID iid, void** out) override {
        *out = nullptr;
        if (sameID(iid, FUnknown_iid) || sameID(iid, IParameterChanges_iid)) *out = static_cast<IParameterChanges*>(this);
        return *out ? kResultOk : kNoInterface;
    }
    uint32 PLUGIN_API addRef() override { return 1; }
    uint32 PLUGIN_API release() override { return 1; }
    int32 PLUGIN_API getParameterCount() override { return static_cast<int32>(values.size()); }
    IParamValueQueue* PLUGIN_API getParameterData(int32 index) override {
        return index >= 0 && size_t(index) < values.size() ? &values[index] : nullptr;
    }
    IParamValueQueue* PLUGIN_API addParameterData(const ParamID&, int32&) override { return nullptr; }
};

std::string utf8(const TChar* value) {
    const auto length = std::find(value, value + 128, 0) - value;
    CFObject<__CFString> source(CFStringCreateWithCharacters(nullptr, reinterpret_cast<const UniChar*>(value), length));
    char text[513] {};
    if (source) CFStringGetCString(source.get(), text, sizeof(text), kCFStringEncodingUTF8);
    return text;
}

void jsonString(std::ostream& stream, const std::string& text) {
    stream << '"';
    for (unsigned char byte : text) {
        if (byte == '\\' || byte == '"') stream << '\\' << byte;
        else if (byte < 32) stream << ' ';
        else stream << byte;
    }
    stream << '"';
}

void listParameters(Effect& effect, const std::map<ParamID, ParamValue>& values, std::ostream& stream) {
    stream << '[';
    bool first = true;
    if (auto* edit = effect.edit()) {
        const auto count = std::min<int32>(edit->getParameterCount(), 2048);
        for (int32 index = 0; index < count; ++index) {
            ParameterInfo info {};
            if (edit->getParameterInfo(index, info) != kResultOk ||
                !(info.flags & ParameterInfo::kCanAutomate) ||
                (info.flags & (ParameterInfo::kIsReadOnly | ParameterInfo::kIsHidden | ParameterInfo::kIsBypass))) continue;
            const auto changed = values.find(info.id);
            const double value = changed != values.end() ? changed->second : edit->getParamNormalized(info.id);
            if (!std::isfinite(value)) continue;
            if (!first) stream << ',';
            first = false;
            stream << "{\"id\":" << info.id << ",\"value\":" << std::setprecision(17) << value << ",\"name\":";
            jsonString(stream, utf8(info.title));
            stream << ",\"units\":";
            jsonString(stream, utf8(info.units));
            stream << '}';
        }
    }
    stream << ']';
}

class AudioFile {
    ExtAudioFileRef ref = nullptr;
public:
    AudioFile(const char* path, bool writing) {
        const auto url = fileURL(path, false);
        require(bool(url), "Invalid scratch WAV path.");
        AudioStreamBasicDescription floatPCM {};
        floatPCM.mSampleRate = sampleRate;
        floatPCM.mFormatID = kAudioFormatLinearPCM;
        floatPCM.mFormatFlags = kAudioFormatFlagsNativeFloatPacked;
        floatPCM.mChannelsPerFrame = 2;
        floatPCM.mFramesPerPacket = 1;
        floatPCM.mBitsPerChannel = 32;
        floatPCM.mBytesPerFrame = floatPCM.mBytesPerPacket = 8;
        const auto status = writing ? ExtAudioFileCreateWithURL(url.get(), kAudioFileWAVEType, &floatPCM, nullptr, 0, &ref)
                                    : ExtAudioFileOpenURL(url.get(), &ref);
        require(status == noErr, "Could not open the scratch WAV.");
        floatPCM.mFormatFlags |= kAudioFormatFlagIsNonInterleaved;
        floatPCM.mBytesPerFrame = floatPCM.mBytesPerPacket = 4;
        if (ExtAudioFileSetProperty(ref, kExtAudioFileProperty_ClientDataFormat, sizeof(floatPCM), &floatPCM) != noErr) {
            ExtAudioFileDispose(ref); ref = nullptr;
            throw std::runtime_error("Could not configure stereo float WAV.");
        }
    }
    ~AudioFile() { if (ref) ExtAudioFileDispose(ref); }
    SInt64 length() const {
        SInt64 frames = 0;
        UInt32 size = sizeof(frames);
        require(ExtAudioFileGetProperty(ref, kExtAudioFileProperty_FileLengthFrames, &size, &frames) == noErr,
                "Could not determine the scratch WAV length.");
        return frames;
    }
    void samples(float** channels, UInt32 frames, bool writing, UInt32 offset = 0) {
        struct StereoList { UInt32 count; AudioBuffer channels[2]; } buffers {2, {}};
        for (int index = 0; index < 2; ++index) {
            buffers.channels[index].mNumberChannels = 1;
            buffers.channels[index].mDataByteSize = frames * sizeof(float);
            buffers.channels[index].mData = channels[index] + offset;
        }
        auto* list = reinterpret_cast<AudioBufferList*>(&buffers);
        auto read = frames;
        const auto result = writing ? ExtAudioFileWrite(ref, frames, list) : ExtAudioFileRead(ref, &read, list);
        require(result == noErr && read == frames, "Scratch WAV read/write failed.");
    }
};

void render(Effect& effect, const char* source, const char* destination, const std::map<ParamID, ParamValue>& values) {
    AudioFile input(source, false);
    const auto frames = input.length();
    require(frames > 0 && frames <= 32000000, "Unsupported WAV length.");
    effect.start();
    const auto delay = effect.audio().getLatencySamples();
    require(delay <= sampleRate * 10, "Effect latency exceeds ten seconds.");
    AudioFile output(destination, true);
    Changes changes(values);
    float leftIn[blockSize], rightIn[blockSize], leftOut[blockSize], rightOut[blockSize];
    float* inputChannels[] = {leftIn, rightIn};
    float* outputChannels[] = {leftOut, rightOut};
    AudioBusBuffers in, out;
    in.numChannels = out.numChannels = 2;
    in.channelBuffers32 = inputChannels;
    out.channelBuffers32 = outputChannels;
    ProcessContext context {};
    context.sampleRate = sampleRate;
    context.state = ProcessContext::kPlaying | ProcessContext::kContTimeValid;
    ProcessData data;
    data.processMode = kOffline;
    data.numInputs = data.numOutputs = 1;
    data.inputs = &in;
    data.outputs = &out;
    data.processContext = &context;
    const auto alignedEnd = frames + delay;
    auto renderEnd = alignedEnd;
    std::vector<float> tail[2];
    for (SInt64 position = 0; position < renderEnd; ) {
        const auto block = static_cast<UInt32>(std::min<SInt64>(blockSize, renderEnd - position));
        const auto available = static_cast<UInt32>(std::min<SInt64>(block, std::max<SInt64>(0, frames - position)));
        std::fill_n(leftIn, block, 0.f); std::fill_n(rightIn, block, 0.f);
        std::fill_n(leftOut, block, 0.f); std::fill_n(rightOut, block, 0.f);
        if (available) input.samples(inputChannels, available, false);
        in.silenceFlags = available ? 0 : 3;
        out.silenceFlags = 0;
        context.projectTimeSamples = context.continousTimeSamples = position;
        data.numSamples = block;
        data.inputParameterChanges = position == 0 && !values.empty() ? &changes : nullptr;
        require(effect.audio().process(data) == kResultOk, "Effect returned a processing error.");
        for (auto* channel : outputChannels) {
            for (UInt32 index = 0; index < block; ++index) {
                channel[index] = std::isfinite(channel[index]) ? std::clamp(channel[index], -1024.f, 1024.f) : 0.f;
            }
        }
        const auto skip = static_cast<UInt32>(std::min<SInt64>(block, std::max<SInt64>(0, SInt64(delay) - position)));
        if (position < alignedEnd && block > skip) output.samples(outputChannels, block - skip, true, skip);
        if (position >= alignedEnd) {
            for (int channel = 0; channel < 2; ++channel) {
                tail[channel].insert(tail[channel].end(), outputChannels[channel], outputChannels[channel] + block);
            }
        }
        position += block;
        if (position == alignedEnd) {
            const auto declared = effect.audio().getTailSamples();
            // Probe short, undeclared tails as well. Some delays report kNoTail.
            const auto budget = declared == kNoTail ? 96000 : std::min<SInt64>(declared, 480000);
            const auto tailFrames = std::min<SInt64>(budget, 32000000 - frames);
            renderEnd += tailFrames;
            for (auto& channel : tail) channel.reserve(tailFrames);
        }
    }
    size_t heard = tail[0].size();
    while (heard > 0 && std::max(std::abs(tail[0][heard - 1]), std::abs(tail[1][heard - 1])) < 0.00001f) --heard;
    if (heard > 0 && heard == tail[0].size()) {
        const auto ending = std::min<size_t>(heard, 480);
        for (size_t frame = 0; frame < ending; ++frame) {
            for (auto& channel : tail) channel[heard - 1 - frame] *= float(frame) / float(ending);
        }
    }
    for (size_t pos = 0; pos < heard; ) {
        const auto count = static_cast<UInt32>(std::min<size_t>(blockSize, heard - pos));
        float* channels[] = {tail[0].data() + pos, tail[1].data() + pos};
        output.samples(channels, count, true);
        pos += count;
    }
}
}

int main(int argc, char** argv) {
    if (argc < 5) return 1;
    try {
        const std::string command(argv[1]);
        const bool processing = command == "render";
        require(command == "parameters" || (processing && argc >= 7), "Invalid host command.");
        Module module(argv[2]);
        Effect effect(*module.factory, argv[3]);
        std::map<ParamID, ParamValue> values;
        for (int index = processing ? 7 : 5; index < argc; ++index) {
            const std::string pair(argv[index]);
            const auto separator = pair.find('=');
            require(separator != std::string::npos && values.size() < 2048, "Invalid parameter override.");
            const auto id = std::stoul(pair.substr(0, separator));
            const auto value = std::stod(pair.substr(separator + 1));
            require(id <= UINT32_MAX && std::isfinite(value), "Invalid parameter value.");
            values[static_cast<ParamID>(id)] = std::clamp(value, 0.0, 1.0);
        }
        if (processing) render(effect, argv[5], argv[6], values);
        else {
            std::ofstream output(argv[4]);
            require(bool(output), "Could not write parameter metadata.");
            listParameters(effect, values, output);
        }
        return 0;
    } catch (const std::exception& error) {
        std::ofstream(argv[4]) << error.what();
        return 2;
    } catch (...) {
        return 3;
    }
}
