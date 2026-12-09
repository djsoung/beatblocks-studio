#pragma once

#include "vst3.hpp"

#include <commdlg.h>

#include <cwchar>
#include <future>
#include <thread>

namespace bb::vst3 {

struct Selection {
    std::optional<Effect> effect;
};

namespace ui {

inline std::wstring wide(const std::string& input) {
    if (input.empty()) return {};
    const auto size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input.data(),
        static_cast<int>(input.size()), nullptr, 0);
    if (size <= 0) return L"無法顯示外掛文字";
    std::wstring result(size, L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input.data(), static_cast<int>(input.size()), result.data(), size);
    return result;
}

template<class Work>
auto background(Work work) {
    std::packaged_task<decltype(work())()> task(std::move(work));
    auto result = task.get_future();
    std::thread(std::move(task)).detach();
    return result;
}

inline bool sameEffect(const Effect& left, const Effect& right) noexcept {
    return left.bundle == right.bundle && left.classID == right.classID;
}

inline fs::path browse(HWND owner) {
    std::wstring path(32768, L'\0');
    OPENFILENAMEW file{};
    file.lStructSize = sizeof(file);
    file.hwndOwner = owner;
    file.lpstrFile = path.data();
    file.nMaxFile = static_cast<DWORD>(path.size());
    file.lpstrTitle = L"選擇 Windows VST3 檔案";
    file.lpstrFilter = L"VST3 外掛 (*.vst3)\0*.vst3\0\0";
    file.Flags = OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR;
    if (!GetOpenFileNameW(&file)) return {};
    const auto chosen = fs::path(path.c_str());
    // When the picker enters a VST3 package as a folder, save the package path.
    for (auto parent = chosen.parent_path(); !parent.empty() && parent != parent.parent_path();
         parent = parent.parent_path()) {
        if (detail::extensionIsVST3(parent)) return parent;
    }
    return chosen;
}

class Window {
    enum Control { Effects = 101, Browse, Parameters, Read, Number, Set, Bypass, Remove, OK = IDOK, Cancel = IDCANCEL };
    HWND window_ = nullptr, effects_ = nullptr, parameters_ = nullptr, number_ = nullptr, set_ = nullptr;
    HWND bypass_ = nullptr, remove_ = nullptr, read_ = nullptr, status_ = nullptr, apply_ = nullptr;
    HFONT font_ = nullptr;
    int dpi_ = 96;
    bool closed_ = false, manualScan_ = false;
    std::optional<Selection> result_;
    std::optional<Effect> draft_;
    std::vector<Effect> effectsData_;
    std::vector<Parameter> parametersData_;
    std::future<std::vector<Effect>> catalog_;
    std::future<std::vector<Parameter>> settings_;

    int scaled(int value) const { return MulDiv(value, dpi_, 96); }

    HWND control(const wchar_t* type, const wchar_t* text, DWORD style, int id,
                 int x, int y, int width, int height) const {
        const auto handle = CreateWindowExW(0, type, text, WS_CHILD | WS_VISIBLE | style, scaled(x), scaled(y),
            scaled(width), scaled(height), window_, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),
            GetModuleHandleW(nullptr), nullptr);
        if (!handle) throw std::runtime_error("無法建立 VST3 視窗控制項。");
        SendMessageW(handle, WM_SETFONT, reinterpret_cast<WPARAM>(font_), TRUE);
        return handle;
    }

    void status(const std::wstring& text) const { SetWindowTextW(status_, text.c_str()); }

    int selectedParameter() const {
        return static_cast<int>(SendMessageW(parameters_, LB_GETCURSEL, 0, 0));
    }

    void updateParameterValue() {
        const auto index = selectedParameter();
        const bool selected = index >= 0 && index < static_cast<int>(parametersData_.size());
        EnableWindow(number_, selected);
        EnableWindow(set_, selected);
        wchar_t amount[24]{};
        if (selected) std::swprintf(amount, 24, L"%.2f", parametersData_[index].value * 100);
        SetWindowTextW(number_, amount);
    }

    void updateEnabled() {
        const bool configured = draft_.has_value();
        EnableWindow(effects_, !settings_.valid());
        EnableWindow(GetDlgItem(window_, Browse), !catalog_.valid() && !settings_.valid());
        EnableWindow(bypass_, configured);
        EnableWindow(read_, configured && !settings_.valid());
        EnableWindow(remove_, configured);
        EnableWindow(apply_, configured);
        SendMessageW(bypass_, BM_SETCHECK, configured && draft_->bypassed ? BST_CHECKED : BST_UNCHECKED, 0);
        updateParameterValue();
    }

    void drawCatalog() const {
        SendMessageW(effects_, LB_RESETCONTENT, 0, 0);
        for (std::size_t index = 0; index < effectsData_.size(); ++index) {
            const auto& effect = effectsData_[index];
            const auto label = wide(detail::effectName(effect)) + L"  ·  " + effect.bundle.stem().native();
            SendMessageW(effects_, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label.c_str()));
            if (draft_ && sameEffect(effect, *draft_)) SendMessageW(effects_, LB_SETCURSEL, index, 0);
        }
    }

    void drawParameters(int selection = -1) {
        SendMessageW(parameters_, LB_RESETCONTENT, 0, 0);
        for (const auto& parameter : parametersData_) {
            const auto row = wide(parameter.name);
            SendMessageW(parameters_, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(row.c_str()));
        }
        if (selection >= 0) SendMessageW(parameters_, LB_SETCURSEL, selection, 0);
        updateParameterValue();
    }

    void setParameter() {
        if (!draft_) return;
        const auto index = selectedParameter();
        if (index < 0 || index >= static_cast<int>(parametersData_.size())) return;
        wchar_t text[32]{};
        GetWindowTextW(number_, text, 32);
        wchar_t* end = nullptr;
        const auto value = std::wcstod(text, &end);
        if (end == text || *end || !std::isfinite(value) || value < 0 || value > 100)
            throw std::runtime_error("參數請輸入 0 到 100 的數字。");
        auto& parameter = parametersData_[index];
        parameter.value = value / 100;
        draft_->parameterValues[parameter.id] = parameter.value;
        status(L"已設定「" + wide(parameter.name) + L"」。");
    }

    void refresh() {
        using namespace std::chrono_literals;
        if (catalog_.valid() && catalog_.wait_for(0ms) == std::future_status::ready) {
            auto discovered = catalog_.get();
            if (manualScan_ && !discovered.empty()) {
                if (!draft_ || !sameEffect(*draft_, discovered.front())) {
                    draft_ = discovered.front();
                    parametersData_.clear();
                    drawParameters();
                }
            }
            for (auto& effect : discovered) {
                const bool alreadyListed = std::any_of(effectsData_.begin(), effectsData_.end(),
                    [&](const Effect& existing) { return sameEffect(existing, effect); });
                if (!alreadyListed) effectsData_.push_back(std::move(effect));
            }
            drawCatalog();
            status(manualScan_ && discovered.empty() ? L"這個外掛沒有可用的音訊效果。" :
                effectsData_.empty() ? L"找不到支援的 Windows VST3。可以手動選擇外掛。" :
                std::to_wstring(effectsData_.size()) + L" 個效果");
            manualScan_ = false;
            updateEnabled();
        }
        if (settings_.valid() && settings_.wait_for(0ms) == std::future_status::ready) {
            parametersData_ = settings_.get();
            drawParameters(parametersData_.empty() ? -1 : 0);
            status(parametersData_.empty() ? L"這個效果沒有可在 BeatBlocks 編輯的參數。" : L"數值以 0–100% 調整。");
            updateEnabled();
        }
    }

    void command(int id, int notification) {
        if (id == Effects && notification == LBN_SELCHANGE) {
            const auto index = static_cast<int>(SendMessageW(effects_, LB_GETCURSEL, 0, 0));
            if (index >= 0 && index < static_cast<int>(effectsData_.size())) {
                if (draft_ && sameEffect(*draft_, effectsData_[index])) return;
                draft_ = effectsData_[index];
                parametersData_.clear();
                drawParameters();
                updateEnabled();
                status(wide(detail::effectName(*draft_)));
            }
            return;
        }
        if (id == Parameters && notification == LBN_SELCHANGE) { updateParameterValue(); return; }
        if (notification != BN_CLICKED) return;
        switch (id) {
        case Browse:
            if (!catalog_.valid() && !settings_.valid()) {
                const auto chosen = browse(window_);
                if (!chosen.empty()) {
                    manualScan_ = true;
                    catalog_ = background([chosen] { return inspect(chosen); });
                    EnableWindow(GetDlgItem(window_, Browse), FALSE);
                    status(L"讀取選取的外掛…");
                }
            }
            break;
        case Read:
            if (draft_ && !settings_.valid()) {
                settings_ = background([effect = *draft_] { return parameters(effect); });
                parametersData_.clear();
                drawParameters();
                updateEnabled();
                status(L"讀取效果參數…");
            }
            break;
        case Bypass:
            if (draft_) draft_->bypassed = SendMessageW(bypass_, BM_GETCHECK, 0, 0) == BST_CHECKED;
            break;
        case Set: setParameter(); break;
        case Remove: result_ = Selection{}; closed_ = true; break;
        case OK:
            if (draft_) {
                if (selectedParameter() >= 0 && GetFocus() == number_) setParameter();
                result_ = Selection{draft_};
                closed_ = true;
            }
            break;
        case Cancel: closed_ = true; break;
        }
    }

    void setup() {
        font_ = CreateFontW(-scaled(15), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
            0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
        control(L"STATIC", L"VST3 效果", 0, 0, 16, 14, 216, 20);
        control(L"BUTTON", L"選擇外掛檔案…", WS_TABSTOP, Browse, 196, 11, 139, 28);
        effects_ = control(L"LISTBOX", L"", WS_TABSTOP | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT | WS_BORDER | WS_VSCROLL,
            Effects, 16, 46, 319, 252);
        control(L"STATIC", L"效果參數", 0, 0, 356, 14, 112, 22);
        read_ = control(L"BUTTON", L"讀取參數", WS_TABSTOP, Read, 467, 11, 145, 28);
        parameters_ = control(L"LISTBOX", L"", WS_TABSTOP | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT | WS_BORDER | WS_VSCROLL,
            Parameters, 356, 46, 256, 213);
        number_ = control(L"EDIT", L"", WS_TABSTOP | WS_BORDER | ES_AUTOHSCROLL, Number, 356, 270, 142, 27);
        SendMessageW(number_, EM_SETLIMITTEXT, 20, 0);
        control(L"STATIC", L"%", 0, 0, 504, 272, 28, 20);
        set_ = control(L"BUTTON", L"設定", WS_TABSTOP, Set, 537, 269, 75, 28);
        status_ = control(L"STATIC", L"搜尋已安裝與內建的 VST3…", SS_NOPREFIX, 0, 16, 309, 596, 36);
        bypass_ = control(L"BUTTON", L"旁通", WS_TABSTOP | BS_AUTOCHECKBOX, Bypass, 16, 360, 78, 29);
        remove_ = control(L"BUTTON", L"移除效果", WS_TABSTOP, Remove, 107, 360, 102, 29);
        control(L"BUTTON", L"取消", WS_TABSTOP, Cancel, 418, 360, 90, 29);
        apply_ = control(L"BUTTON", L"套用", WS_TABSTOP | BS_DEFPUSHBUTTON, OK, 522, 360, 90, 29);
        drawCatalog();
        updateEnabled();
        EnableWindow(GetDlgItem(window_, Browse), FALSE);
        catalog_ = background([] { return discover(); });
        SetTimer(window_, 1, 60, nullptr);
    }

    static LRESULT CALLBACK dispatch(HWND handle, UINT message, WPARAM word, LPARAM data) {
        if (message == WM_NCCREATE) {
            auto* self = static_cast<Window*>(reinterpret_cast<CREATESTRUCTW*>(data)->lpCreateParams);
            SetWindowLongPtrW(handle, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
            self->window_ = handle;
        }
        auto* self = reinterpret_cast<Window*>(GetWindowLongPtrW(handle, GWLP_USERDATA));
        if (self) {
            try {
                if (message == WM_COMMAND) { self->command(LOWORD(word), HIWORD(word)); return 0; }
                if (message == WM_CLOSE) { self->closed_ = true; return 0; }
                if (message == WM_TIMER && word == 1) { self->refresh(); return 0; }
                if (message == WM_NCDESTROY) self->window_ = nullptr;
            } catch (const std::exception& error) {
                self->status(wide(error.what()));
                self->updateEnabled();
                return 0;
            }
        }
        return DefWindowProcW(handle, message, word, data);
    }

public:
    explicit Window(std::optional<Effect> current) : draft_(std::move(current)) {
        if (draft_) effectsData_.push_back(*draft_);
    }

    ~Window() {
        if (window_) DestroyWindow(window_);
        if (font_) DeleteObject(font_);
    }

    std::optional<Selection> open(HWND owner, const std::wstring& scope) {
        const HINSTANCE instance = GetModuleHandleW(nullptr);
        WNDCLASSW type{};
        type.lpfnWndProc = dispatch;
        type.hInstance = instance;
        type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        type.hbrBackground = GetSysColorBrush(COLOR_BTNFACE);
        type.lpszClassName = L"BeatBlocksVST3Editor";
        if (!RegisterClassW(&type) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS)
            throw std::runtime_error("無法註冊 VST3 視窗。");
        const int ownerDpi = static_cast<int>(GetDpiForWindow(owner));
        dpi_ = ownerDpi > 0 ? ownerDpi : 96;
        constexpr DWORD style = WS_POPUP | WS_CAPTION | WS_SYSMENU;
        constexpr DWORD extended = WS_EX_DLGMODALFRAME | WS_EX_CONTROLPARENT;
        RECT size{0, 0, scaled(628), scaled(402)};
        AdjustWindowRectExForDpi(&size, style, FALSE, extended, static_cast<UINT>(dpi_));
        const int width = size.right - size.left, height = size.bottom - size.top;
        RECT ownerRect{};
        GetWindowRect(owner, &ownerRect);
        const auto title = scope.empty() ? std::wstring(L"FX / VST3") : L"FX / VST3  ·  " + scope;
        if (!CreateWindowExW(extended, type.lpszClassName, title.c_str(), style,
                ownerRect.left + (ownerRect.right - ownerRect.left - width) / 2,
                ownerRect.top + (ownerRect.bottom - ownerRect.top - height) / 2,
                width, height, owner, nullptr, instance, this))
            throw std::runtime_error("無法開啟 VST3 視窗。");
        setup();
        EnableWindow(owner, FALSE);
        ShowWindow(window_, SW_SHOW);
        SetFocus(effects_);
        MSG message{};
        while (!closed_ && window_) {
            const auto received = GetMessageW(&message, nullptr, 0, 0);
            if (received <= 0) {
                if (received == 0) PostQuitMessage(static_cast<int>(message.wParam));
                break;
            }
            if (message.message == WM_KEYDOWN && message.wParam == VK_ESCAPE && IsChild(window_, message.hwnd)) {
                closed_ = true;
                continue;
            }
            if (!IsDialogMessageW(window_, &message)) {
                TranslateMessage(&message);
                DispatchMessageW(&message);
            }
        }
        EnableWindow(owner, TRUE);
        if (window_) DestroyWindow(window_);
        SetActiveWindow(owner);
        return std::move(result_);
    }
};

} // namespace ui

inline std::optional<Selection> chooseEffect(HWND owner, std::optional<Effect> current, const std::wstring& scope = L"") {
    return ui::Window(std::move(current)).open(owner, scope);
}

} // namespace bb::vst3
