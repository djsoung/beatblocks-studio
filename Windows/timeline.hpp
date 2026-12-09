#pragma once

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cwchar>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace bb::ui {

inline constexpr int laneHeader = 144;
inline constexpr int rulerHeight = 28;
inline constexpr int laneHeight = 112;
inline constexpr int clipInset = 6;

struct ClipView {
    std::size_t track = 0;
    std::size_t index = 0;
    double position = 0;
    double duration = 0;
    double fadeIn = 0;
    double fadeOut = 0;
    std::wstring title;
    // Each pair contains the minimum and maximum samples of a source interval.
    const std::vector<std::pair<float, float>>* waveform = nullptr;
    double sourceStart = 0;
    double sourceEnd = 0;
    double sourceDuration = 0;
    bool selected = false;
};

struct LaneView {
    std::wstring name;
    bool muted = false;
    bool solo = false;
    double volume = 1;
};

struct TimelineView {
    RECT bounds{};
    double start = 0;
    double scale = 80;
    double playhead = 0;
    int firstTrack = 0;
    bool beatGrid = false;
    double firstBeat = 0;
    double bpm = 120;
    std::optional<double> guide;
    bool guideSnapped = false;
    std::vector<LaneView> lanes;
    std::vector<ClipView> clips;
};

namespace detail {

inline LONG pixel(double value) {
    constexpr double limit = 100000000.0;
    return std::isfinite(value)
        ? static_cast<LONG>(std::lround(std::clamp(value, -limit, limit)))
        : 0;
}

inline double scale(const TimelineView& view) {
    return std::isfinite(view.scale) && view.scale > 0 ? view.scale : 80;
}

inline LONG trackY(const TimelineView& view, std::size_t track) {
    return pixel(view.bounds.top + rulerHeight
        + (static_cast<double>(track) - view.firstTrack) * laneHeight);
}

} // namespace detail

inline LONG xFor(const TimelineView& view, double time) {
    return detail::pixel(view.bounds.left + laneHeader + (time - view.start) * detail::scale(view));
}

inline double timeAt(const TimelineView& view, LONG x) {
    return view.start + (x - view.bounds.left - laneHeader) / detail::scale(view);
}

inline RECT clipRect(const TimelineView& view, const ClipView& clip) {
    const LONG left = xFor(view, clip.position);
    const LONG top = detail::trackY(view, clip.track) + clipInset;
    const LONG right = (std::max)(left + 2, xFor(view, clip.position + clip.duration));
    return {left, top, right, top + laneHeight - 2 * clipInset};
}

namespace detail {

inline constexpr COLORREF background = RGB(24, 28, 35);
inline constexpr COLORREF trackEven = RGB(30, 36, 45);
inline constexpr COLORREF trackOdd = RGB(27, 32, 40);
inline constexpr COLORREF border = RGB(52, 64, 76);
inline constexpr COLORREF text = RGB(231, 240, 248);
inline constexpr COLORREF label = RGB(179, 195, 209);
inline constexpr COLORREF gridLine = RGB(43, 54, 63);
inline constexpr COLORREF barLine = RGB(64, 81, 94);
inline constexpr COLORREF playheadColor = RGB(193, 241, 123);
inline constexpr COLORREF snapColor = RGB(101, 218, 255);
inline constexpr COLORREF selectionColor = RGB(135, 208, 255);

struct LaneColors {
    COLORREF clip;
    COLORREF header;
    COLORREF wave;
    COLORREF edge;
};

inline constexpr std::array<LaneColors, 5> palette{{
    {RGB(24, 58, 57), RGB(37, 80, 78), RGB(99, 205, 182), RGB(73, 145, 132)},
    {RGB(48, 44, 69), RGB(65, 59, 90), RGB(176, 161, 232), RGB(112, 100, 150)},
    {RGB(65, 52, 36), RGB(85, 69, 44), RGB(226, 188, 124), RGB(151, 120, 75)},
    {RGB(29, 53, 71), RGB(38, 74, 94), RGB(127, 193, 228), RGB(79, 132, 161)},
    {RGB(58, 43, 59), RGB(78, 55, 76), RGB(215, 156, 210), RGB(140, 99, 135)}
}};

inline void fill(HDC dc, RECT rect, COLORREF color) {
    if (rect.right <= rect.left || rect.bottom <= rect.top) return;
    SetDCBrushColor(dc, color);
    FillRect(dc, &rect, static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
}

inline void frame(HDC dc, const RECT& rect, COLORREF color) {
    SetDCBrushColor(dc, color);
    FrameRect(dc, &rect, static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
}

inline void line(HDC dc, LONG x, LONG y, LONG right, LONG bottom, COLORREF color) {
    SetDCPenColor(dc, color);
    MoveToEx(dc, x, y, nullptr);
    LineTo(dc, right, bottom);
}

inline void drawText(HDC dc, const std::wstring& title, RECT rect, COLORREF color, UINT align = DT_LEFT) {
    if (rect.right <= rect.left || rect.bottom <= rect.top || title.empty()) return;
    SetTextColor(dc, color);
    DrawTextW(dc, title.c_str(), -1, &rect,
        align | DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
}

inline double timeStep(double target) {
    const double base = std::pow(10.0, std::floor(std::log10(target)));
    for (double multiplier : {1.0, 2.0, 5.0}) {
        if (base * multiplier >= target) return base * multiplier;
    }
    return base * 10.0;
}

inline std::wstring timeLabel(double time, double step) {
    if (!std::isfinite(time)) return {};
    time = std::clamp(time, 0.0, 3600000.0);
    wchar_t result[32]{};
    if (step >= 1) {
        const int seconds = static_cast<int>(std::lround(time));
        std::swprintf(result, 32, L"%d:%02d", seconds / 60, seconds % 60);
    } else {
        const int hundredths = static_cast<int>(std::lround(time * 100));
        std::swprintf(result, 32, L"%d:%02d.%02d",
            hundredths / 6000, (hundredths / 100) % 60, hundredths % 100);
    }
    return result;
}

inline void drawRuler(HDC dc, const TimelineView& view, RECT area) {
    const LONG top = view.bounds.top;
    const LONG rulerBottom = area.top;
    const double pixelsPerSecond = scale(view);
    const double end = timeAt(view, area.right);
    if (!std::isfinite(view.start) || !std::isfinite(end)) return;

    if (view.beatGrid && std::isfinite(view.bpm) && view.bpm >= 10 && view.bpm <= 800
        && std::isfinite(view.firstBeat)) {
        const double beatLength = 60.0 / view.bpm;
        const double beatPixels = pixelsPerSecond * beatLength;
        const double grouping = std::ceil(56.0 / (4 * beatPixels));
        const int barsPerLabel = static_cast<int>(std::clamp(grouping, 1.0, 4096.0));
        const int beatsPerLine = beatPixels >= 12 ? 1 : (beatPixels >= 3 ? 4 : 4 * barsPerLabel);
        const double offset = std::ceil((view.start - view.firstBeat) / (beatLength * beatsPerLine));
        if (std::abs(offset) > 10000000.0) return;
        for (int n = 0; n < 4096; ++n) {
            const long long beat = (static_cast<long long>(offset) + n) * beatsPerLine;
            const double time = view.firstBeat + static_cast<double>(beat) * beatLength;
            if (time >= end) break;
            const LONG x = xFor(view, time);
            const bool bar = beat % 4 == 0;
            const bool numbered = bar && (beat / 4) % barsPerLabel == 0;
            line(dc, x, area.top, x, area.bottom, bar ? barLine : gridLine);
            line(dc, x, rulerBottom - (bar ? 9 : 5), x, rulerBottom, bar ? label : border);
            if (numbered && beat >= 0) {
                drawText(dc, std::to_wstring(beat / 4 + 1),
                    {x + 4, top, (std::min)(area.right, x + 62), rulerBottom - 6}, label);
            }
        }
        return;
    }

    const double step = timeStep(76.0 / pixelsPerSecond);
    const double first = std::ceil(view.start / step) * step;
    if (!std::isfinite(step) || !(step > 0) || !std::isfinite(first)) return;
    for (int n = 0; n < 1024; ++n) {
        const double time = first + n * step;
        if (time >= end) break;
        const LONG x = xFor(view, time);
        line(dc, x, rulerBottom - 8, x, rulerBottom, label);
        drawText(dc, timeLabel(time, step), {x + 4, top, (std::min)(area.right, x + 73), rulerBottom - 5}, label);
    }
}

inline void drawLaneHeader(HDC dc, const LaneView& lane, const RECT& rect, const LaneColors& colors) {
    const RECT titleRect{rect.left + 14, rect.top + 8, rect.right - 12, rect.top + 36};
    drawText(dc, lane.name, titleRect, text);
    fill(dc, {rect.left + 7, rect.top + 17, rect.left + 10, rect.top + 31}, colors.wave);

    const RECT mute{rect.left + 14, rect.top + 43, rect.left + 43, rect.top + 65};
    const RECT solo{rect.left + 49, rect.top + 43, rect.left + 78, rect.top + 65};
    fill(dc, mute, lane.muted ? RGB(125, 64, 59) : background);
    fill(dc, solo, lane.solo ? RGB(107, 81, 43) : background);
    frame(dc, mute, lane.muted ? RGB(190, 111, 96) : border);
    frame(dc, solo, lane.solo ? RGB(177, 139, 75) : border);
    drawText(dc, L"M", mute, lane.muted ? text : label, DT_CENTER);
    drawText(dc, L"S", solo, lane.solo ? text : label, DT_CENTER);

    const double volume = std::isfinite(lane.volume) ? std::clamp(lane.volume, 0.0, 2.0) : 1.0;
    const auto volumeText = std::to_wstring(static_cast<int>(std::lround(volume * 100))) + L"%";
    drawText(dc, volumeText, {rect.left + 84, rect.top + 43, rect.right - 12, rect.top + 65}, label, DT_RIGHT);
}

inline void paintWaveform(HDC dc, const TimelineView& view, const ClipView& clip,
                          const RECT& wave, const RECT& visible, COLORREF color) {
    const LONG center = (wave.top + wave.bottom) / 2;
    const LONG left = (std::max)(wave.left, visible.left);
    const LONG right = (std::min)(wave.right, visible.right);
    if (right <= left || wave.bottom <= wave.top) return;
    line(dc, left, center, right, center, border);
    if (!clip.waveform || clip.waveform->empty() || !std::isfinite(clip.sourceDuration)
        || !std::isfinite(clip.sourceStart) || !std::isfinite(clip.sourceEnd)
        || clip.sourceDuration <= 0 || clip.sourceEnd <= clip.sourceStart || clip.duration <= 0) return;

    const auto& bins = *clip.waveform;
    const double magnitude = (wave.bottom - wave.top) * 0.47;
    const double sourceSpan = clip.sourceEnd - clip.sourceStart;
    const auto binIndex = [&](LONG x) {
        const double clipFraction = std::clamp((timeAt(view, x) - clip.position) / clip.duration, 0.0, 1.0);
        const double fraction = std::clamp((clip.sourceStart + clipFraction * sourceSpan) / clip.sourceDuration, 0.0, 1.0);
        return (std::min)(bins.size() - 1, static_cast<std::size_t>(fraction * bins.size()));
    };

    SetDCPenColor(dc, color);
    const auto columns = static_cast<std::size_t>(right - left);
    std::vector<POINT> points;
    points.reserve(2 * columns);
    const std::vector<DWORD> lengths(columns, 2);
    std::size_t first = binIndex(left);
    for (LONG x = left; x < right; ++x) {
        const std::size_t next = binIndex(x + 1);
        float low = 0;
        float high = 0;
        for (std::size_t bin = first; bin <= next; ++bin) {
            const auto [minimum, maximum] = bins[bin];
            if (std::isfinite(minimum)) low = (std::min)(low, minimum);
            if (std::isfinite(maximum)) high = (std::max)(high, maximum);
        }
        const LONG top = pixel(center - std::clamp(high, 0.0f, 1.0f) * magnitude);
        const LONG bottom = pixel(center - std::clamp(low, -1.0f, 0.0f) * magnitude);
        points.push_back({x, top});
        points.push_back({x, bottom + 1});
        first = next;
    }
    PolyPolyline(dc, points.data(), lengths.data(), static_cast<DWORD>(columns));
}

inline void paintFade(HDC dc, const TimelineView& view, const ClipView& clip, const RECT& wave,
                      RECT area, bool leading) {
    const double fade = leading ? clip.fadeIn : clip.fadeOut;
    if (!std::isfinite(fade) || fade <= 0) return;
    const double duration = (std::min)(fade, clip.duration);
    const double fadeStart = leading ? clip.position : clip.position + clip.duration - duration;
    const LONG curveLeft = xFor(view, fadeStart);
    const LONG curveRight = xFor(view, fadeStart + duration);
    const LONG left = (std::max)(area.left, curveLeft);
    const LONG right = (std::min)(area.right, curveRight);
    if (right <= left) return;
    const double height = (wave.bottom - wave.top) * 0.74;
    std::array<POINT, 25> points{};
    for (std::size_t index = 0; index < points.size(); ++index) {
        const LONG x = pixel(left + static_cast<double>(right - left) * index / (points.size() - 1));
        const double ratio = std::clamp((timeAt(view, x) - fadeStart) / duration, 0.0, 1.0);
        const double gain = leading ? ratio : (1.0 - ratio);
        points[index] = {x, pixel(wave.bottom - 4 - height * gain)};
    }
    SetDCPenColor(dc, leading ? selectionColor : RGB(244, 183, 115));
    Polyline(dc, points.data(), static_cast<int>(points.size()));
}

inline void drawClip(HDC dc, const TimelineView& view, const ClipView& clip, RECT region,
                     const LaneColors& colors, bool muted) {
    if (!std::isfinite(clip.position) || !std::isfinite(clip.duration) || clip.duration <= 0) return;
    const RECT full = clipRect(view, clip);
    RECT visible{};
    if (!IntersectRect(&visible, &full, &region)) return;

    fill(dc, visible, muted ? trackOdd : colors.clip);
    const LONG headerBottom = (std::min)(full.bottom, full.top + 22);
    fill(dc, {visible.left, visible.top, visible.right, headerBottom}, muted ? border : colors.header);
    drawText(dc, clip.title,
        {visible.left + 7, full.top, visible.right - 5, headerBottom}, muted ? label : text);
    if (headerBottom < full.bottom - 4) {
        const RECT wave{full.left + 1, headerBottom + 4, full.right - 1, full.bottom - 4};
        paintWaveform(dc, view, clip, wave, visible, muted ? RGB(106, 122, 132) : colors.wave);
        paintFade(dc, view, clip, wave, visible, true);
        paintFade(dc, view, clip, wave, visible, false);
    }

    const COLORREF outline = clip.selected ? selectionColor : colors.edge;
    line(dc, visible.left, full.top, visible.right, full.top, outline);
    line(dc, visible.left, full.bottom - 1, visible.right, full.bottom - 1, outline);
    if (full.left >= visible.left) line(dc, full.left, full.top, full.left, full.bottom, outline);
    if (full.right <= visible.right) line(dc, full.right - 1, full.top, full.right - 1, full.bottom, outline);
    if (clip.selected && full.right - full.left >= 10) {
        line(dc, visible.left, full.top + 1, visible.right, full.top + 1, outline);
        line(dc, visible.left, full.bottom - 2, visible.right, full.bottom - 2, outline);
    }
}

} // namespace detail

inline void drawTimeline(HDC dc, const TimelineView& view) {
    const RECT bounds = view.bounds;
    if (bounds.right <= bounds.left || bounds.bottom <= bounds.top) return;
    const int old = SaveDC(dc);
    if (!old) return;
    IntersectClipRect(dc, bounds.left, bounds.top, bounds.right, bounds.bottom);
    SelectObject(dc, GetStockObject(DC_PEN));
    SelectObject(dc, GetStockObject(DEFAULT_GUI_FONT));
    SetBkMode(dc, TRANSPARENT);
    detail::fill(dc, bounds, detail::background);

    const LONG contentLeft = (std::min)(bounds.right, bounds.left + laneHeader);
    const LONG contentTop = (std::min)(bounds.bottom, bounds.top + rulerHeight);
    const RECT area{contentLeft, contentTop, bounds.right, bounds.bottom};
    const auto first = static_cast<std::size_t>((std::max)(0, view.firstTrack));
    for (std::size_t track = first; track < view.lanes.size(); ++track) {
        const LONG top = detail::trackY(view, track);
        if (top >= bounds.bottom) break;
        const LONG bottom = (std::min)(top + laneHeight, bounds.bottom);
        const RECT lane{bounds.left, top, bounds.right, bottom};
        const RECT header{bounds.left, top, contentLeft, bottom};
        detail::fill(dc, lane, track % 2 == 0 ? detail::trackEven : detail::trackOdd);
        detail::drawLaneHeader(dc, view.lanes[track], header, detail::palette[track % detail::palette.size()]);
        detail::line(dc, bounds.left, bottom - 1, bounds.right, bottom - 1, detail::border);
    }
    detail::line(dc, bounds.left, contentTop - 1, bounds.right, contentTop - 1, detail::border);
    detail::line(dc, contentLeft - 1, bounds.top, contentLeft - 1, bounds.bottom, detail::border);
    detail::drawText(dc, L"音軌", {bounds.left + 14, bounds.top, contentLeft - 7, contentTop}, detail::label);

    if (area.right > area.left && area.bottom > area.top) {
        IntersectClipRect(dc, area.left, bounds.top, area.right, area.bottom);
        detail::drawRuler(dc, view, area);
        const bool solo = std::any_of(view.lanes.begin(), view.lanes.end(),
            [](const LaneView& lane) { return lane.solo; });
        for (const ClipView& clip : view.clips) {
            if (clip.track < first || clip.track >= view.lanes.size()
                || detail::trackY(view, clip.track) >= area.bottom) continue;
            const LaneView& lane = view.lanes[clip.track];
            detail::drawClip(dc, view, clip, area, detail::palette[clip.track % detail::palette.size()],
                lane.muted || (solo && !lane.solo));
        }

        if (std::isfinite(view.playhead)) {
            const LONG x = xFor(view, view.playhead);
            if (x >= area.left && x < area.right) {
                detail::line(dc, x, bounds.top, x, area.bottom, detail::playheadColor);
                detail::fill(dc, {x - 3, bounds.top + 2, x + 4, bounds.top + 8}, detail::playheadColor);
            }
        }
        if (view.guide && std::isfinite(*view.guide)) {
            const LONG x = xFor(view, *view.guide);
            if (x >= area.left && x < area.right) {
                const COLORREF color = view.guideSnapped ? detail::snapColor : detail::selectionColor;
                detail::line(dc, x, bounds.top, x, area.bottom, color);
                if (view.guideSnapped && x + 1 < area.right) {
                    detail::line(dc, x + 1, bounds.top, x + 1, area.bottom, color);
                }
            }
        }
    }
    RestoreDC(dc, old);
}

} // namespace bb::ui
