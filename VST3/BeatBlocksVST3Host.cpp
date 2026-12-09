#ifdef _WIN32
#include "../Windows/vst3_audio.hpp"
#include "../Windows/vst3_platform.hpp"
#include <objbase.h>
#else
#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>
#endif
#include "pluginterfaces/base/ipluginbase.h"
#include "pluginterfaces/vst/ivstaudioprocessor.h"
#include "pluginterfaces/vst/ivsteditcontroller.h"
#include "pluginterfaces/vst/ivsthostapplication.h"
#include "pluginterfaces/vst/ivstmessage.h"
#include "pluginterfaces/vst/ivstparameterchanges.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cwchar>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <locale>
#include <map>
#include <memory>
#include <optional>
#include <sstream>
#include <stdexcept>
#include <string>
#include <variant>
#include <vector>

using namespace Steinberg;
using namespace Steinberg::Vst;

namespace {
constexpr int32 blockSize = 1024;

#ifdef _WIN32
using FrameCount = std::int64_t;
using BlockCount = std::uint32_t;
#else
using FrameCount = SInt64;
using BlockCount = UInt32;
#endif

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

#ifdef _WIN32
std::string utf8Wide(const wchar_t* value, int length) {
    if (length == 0) return {};
    const int count = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value, length, nullptr, 0, nullptr, nullptr);
    require(count > 0, "Invalid Unicode in VST3 metadata.");
    std::string result(count, '\0');
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value, length, result.data(), count, nullptr, nullptr);
    return result;
}

class Module {
    HMODULE library = nullptr;
    using Entry = bool (PLUGIN_API*)();
    Entry exit = nullptr;
public:
    Interface<IPluginFactory> factory;
    explicit Module(const char* path) {
        const auto file = bb::vst3Platform::binary(std::filesystem::u8path(path), bb::vst3Platform::architecture);
        require(!file.empty(), "VST3 does not contain a Windows binary for this processor architecture.");
        library = LoadLibraryExW(std::filesystem::absolute(file).c_str(), nullptr,
            LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
        try {
            require(library != nullptr, "VST3 could not load. Its Windows plug-in or dependencies may be missing.");
            const auto create = reinterpret_cast<GetFactoryProc>(GetProcAddress(library, "GetPluginFactory"));
            const auto enter = reinterpret_cast<Entry>(GetProcAddress(library, "InitDll"));
            require(create != nullptr, "VST3 does not export its plug-in factory.");
            require(!enter || enter(), "VST3 initialization was rejected.");
            exit = reinterpret_cast<Entry>(GetProcAddress(library, "ExitDll"));
            factory.reset(create());
            require(bool(factory), "VST3 did not supply a factory.");
        } catch (...) { close(); throw; }
    }
    ~Module() { close(); }
    Module(const Module&) = delete;
    Module& operator=(const Module&) = delete;
private:
    void close() {
        factory.reset();
        if (exit) exit();
        if (library) FreeLibrary(library);
    }
};
#else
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
#endif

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
#if COM_COMPATIBLE
    constexpr std::array<std::size_t, 16> order{3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15};
#else
    constexpr std::array<std::size_t, 16> order{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15};
#endif
    std::string result;
    for (const auto index : order) {
        auto byte = static_cast<unsigned char>(value[index]);
        result += digits[byte >> 4];
        result += digits[byte & 15];
    }
    return result;
}

std::vector<PClassInfo> insertEffects(IPluginFactory& factory) {
    auto extended = query<IPluginFactory2>(&factory, IPluginFactory2_iid);
    const int32 count = std::min<int32>(factory.countClasses(), 4096);
    std::vector<PClassInfo> effects;
    for (int32 index = 0; index < count; ++index) {
        PClassInfo cls {};
        if (factory.getClassInfo(index, &cls) != kResultOk ||
            std::strncmp(cls.category, kVstAudioEffectClass, sizeof(cls.category)) != 0) continue;
        PClassInfo2 info {};
        if (extended && extended->getClassInfo2(index, &info) == kResultOk &&
            std::string(info.subCategories, strnlen(info.subCategories, sizeof(info.subCategories))).find("Instrument") != std::string::npos) continue;
        effects.push_back(cls);
    }
    return effects;
}

PClassInfo selectEffect(IPluginFactory& factory, const std::string& requested) {
    for (const auto& cls : insertEffects(factory))
        if (requested == "-" || requested == identifier(cls.cid)) return cls;
    throw std::runtime_error("This package does not contain the selected insert effect.");
}

void parseOverride(const std::string& pair, std::map<ParamID, ParamValue>& values) {
    const auto separator = pair.find('=');
    require(separator != std::string::npos && values.size() < 2048, "Invalid parameter override.");
    std::size_t digits = 0;
    const auto id = std::stoul(pair.substr(0, separator), &digits);
    std::istringstream number(pair.substr(separator + 1));
    number.imbue(std::locale::classic());
    double value = 0;
    require(digits == separator && pair.front() != '-' && id <= UINT32_MAX &&
        bool(number >> value) && number.peek() == EOF && std::isfinite(value), "Invalid parameter value.");
    values[static_cast<ParamID>(id)] = std::clamp(value, 0.0, 1.0);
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

#ifdef _WIN32
    std::vector<int32> channels(BusDirection direction) const {
        const auto count = component->getBusCount(kAudio, direction);
        require(count > 0 && count <= 32, "Effect changed to an unsupported bus layout.");
        std::vector<int32> result;
        for (int index = 0; index < count; ++index) {
            BusInfo bus {};
            require(component->getBusInfo(kAudio, direction, index, bus) == kResultOk &&
                bus.channelCount >= 0 && bus.channelCount <= 64, "Effect returned an unsupported bus layout.");
            result.push_back(bus.channelCount);
        }
        require(result.front() == 2, "Effect changed its primary stereo bus.");
        return result;
    }
#endif

    void start(double sampleRate) {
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
#ifdef _WIN32
    const std::wstring text(value, value + length);
    return utf8Wide(text.data(), static_cast<int>(length));
#else
    CFObject<__CFString> source(CFStringCreateWithCharacters(nullptr, reinterpret_cast<const UniChar*>(value), length));
    char text[513] {};
    if (source) CFStringGetCString(source.get(), text, sizeof(text), kCFStringEncodingUTF8);
    return text;
#endif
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

#ifdef _WIN32
void listEffects(IPluginFactory& factory, std::ostream& stream) {
    stream << '[';
    bool first = true;
    for (const auto& cls : insertEffects(factory)) {
        if (!first) stream << ',';
        first = false;
        stream << "{\"id\":\"" << identifier(cls.cid) << "\",\"name\":";
        auto name = std::string(cls.name, std::find(cls.name, cls.name + sizeof(cls.name), '\0'));
        if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name.data(), static_cast<int>(name.size()), nullptr, 0) == 0) {
            for (char& character : name) if (static_cast<unsigned char>(character) >= 128) character = '?';
        }
        jsonString(stream, name);
        stream << '}';
    }
    stream << ']';
}
#endif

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

#ifdef _WIN32
// The VST3 ABI expects entries for inactive side chains and auxiliary buses too.
class ProcessBuses {
    std::vector<std::vector<float*>> inactive;
public:
    std::vector<AudioBusBuffers> buffers;
    ProcessBuses(const std::vector<int32>& counts, float** stereo)
        : inactive(counts.size()), buffers(counts.size()) {
        for (std::size_t index = 0; index < counts.size(); ++index) {
            const auto count = counts[index];
            auto& buffer = buffers[index];
            buffer.numChannels = count;
            if (index == 0) {
                buffer.channelBuffers32 = stereo;
            } else {
                inactive[index].resize(count, nullptr);
                buffer.channelBuffers32 = inactive[index].data();
                buffer.silenceFlags = count == 64 ? ~uint64{0} : (uint64{1} << count) - 1;
            }
        }
    }
};

class AudioFile {
    std::ifstream input;
    std::ofstream output;
    bb::vst3Audio::Header header{};
    std::array<float, blockSize * 2> interleaved{};
public:
    explicit AudioFile(const char* path) : input(std::filesystem::u8path(path), std::ios::binary),
        header(bb::vst3Audio::readHeader(input)) {
        require(std::filesystem::file_size(std::filesystem::u8path(path)) ==
            sizeof(header) + header.frames * 2 * sizeof(float), "Incomplete VST3 input audio.");
    }
    AudioFile(const char* path, std::uint32_t rate) :
        output(std::filesystem::u8path(path), std::ios::binary), header{bb::vst3Audio::signature, rate, 0} {
        bb::vst3Audio::writeHeader(output, rate, 0);
    }
    FrameCount length() const { return static_cast<FrameCount>(header.frames); }
    std::uint32_t rate() const { return header.sampleRate; }

    void samples(float** channels, BlockCount frames, bool writing, BlockCount offset = 0) {
        const auto bytes = frames * 2 * sizeof(float);
        if (writing) {
            for (BlockCount frame = 0; frame < frames; ++frame) {
                interleaved[frame * 2] = channels[0][frame + offset];
                interleaved[frame * 2 + 1] = channels[1][frame + offset];
            }
            require(bool(output.write(reinterpret_cast<const char*>(interleaved.data()), bytes)), "Could not write VST3 audio.");
            header.frames += frames;
        } else {
            require(bool(input.read(reinterpret_cast<char*>(interleaved.data()), bytes)), "Could not read VST3 audio.");
            for (BlockCount frame = 0; frame < frames; ++frame) {
                channels[0][frame + offset] = interleaved[frame * 2];
                channels[1][frame + offset] = interleaved[frame * 2 + 1];
            }
        }
    }

    void finish() {
        output.seekp(0);
        bb::vst3Audio::writeHeader(output, header.sampleRate, header.frames);
        output.close();
        require(bool(output), "Could not finalize VST3 audio.");
    }
};
#else
class AudioFile {
    ExtAudioFileRef ref = nullptr;
public:
    explicit AudioFile(const char* path, std::uint32_t outputRate = 0) {
        const auto url = fileURL(path, false);
        require(bool(url), "Invalid scratch WAV path.");
        AudioStreamBasicDescription floatPCM {};
        floatPCM.mSampleRate = rate();
        floatPCM.mFormatID = kAudioFormatLinearPCM;
        floatPCM.mFormatFlags = kAudioFormatFlagsNativeFloatPacked;
        floatPCM.mChannelsPerFrame = 2;
        floatPCM.mFramesPerPacket = 1;
        floatPCM.mBitsPerChannel = 32;
        floatPCM.mBytesPerFrame = floatPCM.mBytesPerPacket = 8;
        const auto status = outputRate ? ExtAudioFileCreateWithURL(url.get(), kAudioFileWAVEType, &floatPCM, nullptr, 0, &ref)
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
    constexpr std::uint32_t rate() const { return 48000; }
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
    void finish() {}
};
#endif

void render(Effect& effect, const char* source, const char* destination, const std::map<ParamID, ParamValue>& values) {
    AudioFile input(source);
    const auto frames = input.length();
    require(frames > 0 && frames <= 32000000, "Unsupported WAV length.");
    const auto sampleRate = input.rate();
    effect.start(sampleRate);
    const auto delay = effect.audio().getLatencySamples();
    require(delay <= sampleRate * 10, "Effect latency exceeds ten seconds.");
    AudioFile output(destination, sampleRate);
    Changes changes(values);
    float leftIn[blockSize], rightIn[blockSize], leftOut[blockSize], rightOut[blockSize];
    float* inputChannels[] = {leftIn, rightIn};
    float* outputChannels[] = {leftOut, rightOut};
    ProcessData data;
#ifdef _WIN32
    ProcessBuses inputBuses(effect.channels(kInput), inputChannels);
    ProcessBuses outputBuses(effect.channels(kOutput), outputChannels);
    auto& in = inputBuses.buffers.front();
    auto& out = outputBuses.buffers.front();
    data.numInputs = static_cast<int32>(inputBuses.buffers.size());
    data.numOutputs = static_cast<int32>(outputBuses.buffers.size());
    data.inputs = inputBuses.buffers.data();
    data.outputs = outputBuses.buffers.data();
#else
    AudioBusBuffers in, out;
    in.numChannels = out.numChannels = 2;
    in.channelBuffers32 = inputChannels;
    out.channelBuffers32 = outputChannels;
    data.numInputs = data.numOutputs = 1;
    data.inputs = &in;
    data.outputs = &out;
#endif
    ProcessContext context {};
    context.sampleRate = sampleRate;
    context.state = ProcessContext::kPlaying | ProcessContext::kContTimeValid;
    data.processMode = kOffline;
    data.processContext = &context;
    const auto alignedEnd = frames + delay;
    auto renderEnd = alignedEnd;
    std::vector<float> tail[2];
    for (FrameCount position = 0; position < renderEnd; ) {
        const auto block = static_cast<BlockCount>(std::min<FrameCount>(blockSize, renderEnd - position));
        const auto available = static_cast<BlockCount>(std::min<FrameCount>(block, std::max<FrameCount>(0, frames - position)));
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
            for (BlockCount index = 0; index < block; ++index) {
                channel[index] = std::isfinite(channel[index]) ? std::clamp(channel[index], -1024.f, 1024.f) : 0.f;
            }
        }
        const auto skip = static_cast<BlockCount>(std::min<FrameCount>(block, std::max<FrameCount>(0, FrameCount(delay) - position)));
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
            const auto budget = declared == kNoTail ? sampleRate * 2 : std::min<FrameCount>(declared, sampleRate * 10);
            const auto tailFrames = std::min<FrameCount>(budget, 32000000 - frames);
            renderEnd += tailFrames;
            for (auto& channel : tail) channel.reserve(tailFrames);
        }
    }
    size_t heard = tail[0].size();
    while (heard > 0 && std::max(std::abs(tail[0][heard - 1]), std::abs(tail[1][heard - 1])) < 0.00001f) --heard;
    if (heard > 0 && heard == tail[0].size()) {
        const auto ending = std::min<size_t>(heard, sampleRate / 100);
        for (size_t frame = 0; frame < ending; ++frame) {
            for (auto& channel : tail) channel[heard - 1 - frame] *= float(frame) / float(ending);
        }
    }
    for (size_t pos = 0; pos < heard; ) {
        const auto count = static_cast<BlockCount>(std::min<size_t>(blockSize, heard - pos));
        float* channels[] = {tail[0].data() + pos, tail[1].data() + pos};
        output.samples(channels, count, true);
        pos += count;
    }
    output.finish();
}
}

static int runHost(int argc, char** argv) {
    if (argc < 5) return 1;
    try {
        const std::string command(argv[1]);
        const bool processing = command == "render";
#ifdef _WIN32
        if (command == "scan") {
            Module module(argv[2]);
            std::ofstream output(std::filesystem::u8path(argv[4]));
            require(bool(output), "Could not write VST3 effect metadata.");
            listEffects(*module.factory, output);
            output.close();
            require(bool(output), "Could not finalize VST3 effect metadata.");
            return 0;
        }
#endif
        require(command == "parameters" || (processing && argc >= 7), "Invalid host command.");
        Module module(argv[2]);
        Effect effect(*module.factory, argv[3]);
        std::map<ParamID, ParamValue> values;
        for (int index = processing ? 7 : 5; index < argc; ++index) {
            const std::string pair(argv[index]);
#ifdef _WIN32
            if (!pair.empty() && pair.front() == '@') {
                const auto path = std::filesystem::u8path(pair.substr(1));
                require(std::filesystem::file_size(path) <= 128 * 1024, "VST3 settings file is too large.");
                std::ifstream settings(path);
                require(bool(settings), "Could not read VST3 settings.");
                std::string line;
                while (std::getline(settings, line)) parseOverride(line, values);
                require(settings.eof(), "Could not read VST3 settings.");
                continue;
            }
#endif
            parseOverride(pair, values);
        }
        if (processing) render(effect, argv[5], argv[6], values);
        else {
            std::ofstream output(std::filesystem::u8path(argv[4]));
            require(bool(output), "Could not write parameter metadata.");
            listParameters(effect, values, output);
        }
        return 0;
    } catch (const std::exception& error) {
        std::ofstream(std::filesystem::u8path(argv[4])) << error.what();
        return 2;
    } catch (...) {
        return 3;
    }
}

#ifdef _WIN32
int wmain(int argc, wchar_t** argv) {
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    const auto com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (FAILED(com)) return 4;
    int result = 3;
    try {
        std::vector<std::string> arguments;
        std::vector<char*> utf8;
        for (int index = 0; index < argc; ++index)
            arguments.push_back(utf8Wide(argv[index], static_cast<int>(std::wcslen(argv[index]))));
        for (auto& argument : arguments) utf8.push_back(argument.data());
        result = runHost(argc, utf8.data());
    } catch (...) {}
    CoUninitialize();
    return result;
}
#else
int main(int argc, char** argv) { return runHost(argc, argv); }
#endif
