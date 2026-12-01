// Shared timing protocol and Markdown emission for the cross-implementation
// benchmark. Header-only; included by bench_arrow.cpp and bench_sparrow.cpp.
//
// The protocol mirrors benchmarks/bench_common.nim exactly: one untimed warmup,
// an iteration count sized so a repetition lasts >= 50 ms, 5 repetitions, and
// the median reported. Numbers from the three drivers are therefore comparable.

#pragma once

#include <algorithm>
#include <array>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace crossbench
{

// Keeps the loop alive: every measured body XORs its result into this.
inline volatile std::int64_t g_sink = 0;

inline void keep(std::int64_t v)
{
    g_sink = g_sink ^ v;
}

namespace detail
{
using clock_type = std::chrono::steady_clock;

inline std::int64_t now_ns()
{
    return std::chrono::duration_cast<std::chrono::nanoseconds>(clock_type::now().time_since_epoch())
        .count();
}
}  // namespace detail

// Sizes and null densities every driver sweeps. `kQuickSizes` replaces
// `kFullSizes` under `--quick`.
inline constexpr int kFullSizes[] = {100, 1000, 10000, 100000};
inline constexpr int kQuickSizes[] = {10, 100, 1000};
inline constexpr int kDensities[] = {0, 10, 50, 90};
inline constexpr int kDensityModulus = 100;

// The shared value spec: payloads repeat every 64 elements, fixed-size binary
// payloads every 256 bytes, decimals are unscaled `int_value(i) * 100` at
// scale 2, and dictionaries hold one entry per distinct payload.
inline constexpr std::int64_t kValueModulus = 64;
inline constexpr std::int64_t kByteModulus = 256;
inline constexpr int kFixedBinaryWidth = 8;
inline constexpr int kDecimalScale = 2;
inline constexpr int kDecimal32Precision = 9;
inline constexpr int kDecimal64Precision = 18;
inline constexpr int kUnscaledFactor = 100;
inline constexpr int kDictionaryLen = static_cast<int>(kValueModulus);
inline constexpr int kListChildCount = 2;
inline constexpr int kUnionChildCount = 2;

// `--verify` shape: this many elements at this density, exactly half null.
inline constexpr int kVerifyCount = 16;
inline constexpr int kVerifyDensity = 50;

// `--verify-cases` shape: every layout, mode and density at this size, each
// real body run once and its XOR checksum printed instead of timed.
inline constexpr int kVerifyCaseCount = 19;

// Rows are collected then printed as one Markdown table per (layout, mode).
struct Row
{
    std::string layout;
    std::string mode;
    std::string impl;
    int size = 0;
    int density = 0;
    double ns_per_elem = 0.0;   // median
    double ns_per_elem_min = 0.0;
};

inline std::vector<Row>& rows()
{
    static std::vector<Row> r;
    return r;
}

// Times `body` (which must loop over `n` elements) and records the median
// ns/element. `body` is called once untimed to warm up, once to size the
// iteration count, then `kRepetitions` times.
struct Timing
{
    double median_ns_per_elem = 0.0;
    double min_ns_per_elem = 0.0;
};

template <class Body>
Timing time_case(Body&& body, int n)
{
    constexpr int kRepetitions = 5;
    constexpr std::int64_t kTargetNs = 50'000'000;

    body();
    const std::int64_t t_single_start = detail::now_ns();
    body();
    const std::int64_t single = std::max<std::int64_t>(detail::now_ns() - t_single_start, 1);
    const std::int64_t iters = std::max<std::int64_t>(1, kTargetNs / single);

    std::array<double, kRepetitions> samples{};
    for (auto& sample : samples)
    {
        const std::int64_t t0 = detail::now_ns();
        for (std::int64_t r = 0; r < iters; ++r)
        {
            body();
        }
        const double elapsed = static_cast<double>(detail::now_ns() - t0);
        sample = elapsed / static_cast<double>(iters) / static_cast<double>(std::max(n, 1));
    }
    std::sort(samples.begin(), samples.end());
    return Timing{samples[kRepetitions / 2], samples[0]};
}

struct Options
{
    bool quick = false;
    bool verify = false;
    bool verify_cases = false;
    std::string filter;
};

inline bool matches(std::string_view name, std::string_view filter)
{
    return filter.empty() ||
        std::search(name.begin(), name.end(), filter.begin(), filter.end(),
                    [](unsigned char a, unsigned char b) {
                        return std::tolower(a) == std::tolower(b);
                    }) != name.end();
}

inline std::string case_name(std::string_view layout, std::string_view mode, int density)
{
    return std::string(layout) + " — " + std::string(mode) + " [" + std::to_string(density) + "%]";
}

// The options this process was started with; the case runner needs the
// filter and --verify-cases flag without threading them through every body.
inline Options& options()
{
    static Options opts;
    return opts;
}

template <class Body>
void run_case(std::string layout, std::string mode, std::string impl, int size, int density, Body&& body)
{
    const std::string name = case_name(layout, mode, density);
    if (!matches(name, options().filter))
    {
        return;
    }
    if (options().verify_cases)
    {
        // Run the real body once and print what it folded into the sink, the
        // same contract as the Nim driver.
        g_sink = 0;
        body();
        std::printf("%s\t%d\t%lld\n", name.c_str(), size, static_cast<long long>(g_sink));
        return;
    }
    const Timing timing = time_case(body, size);
    rows().push_back(Row{std::move(layout), std::move(mode), std::move(impl), size, density,
                         timing.median_ns_per_elem, timing.min_ns_per_elem});
}

// The three read modes, in the order every table lists them: `raw` (the bare
// accessor), `checked` (validity test plus value) and `optional` (the native
// optional type).
template <class R, class C, class O>
void run_modes(std::string layout, std::string impl, int n, int density, R&& raw, C&& checked, O&& optional)
{
    run_case(layout, "raw", impl, n, density, std::forward<R>(raw));
    run_case(layout, "checked", impl, n, density, std::forward<C>(checked));
    run_case(layout, "optional", impl, n, density, std::forward<O>(optional));
}

// Emits the collected rows as Markdown: one table per (layout, mode), rows are
// the four null densities, columns the sizes.
inline void emit_markdown(std::FILE* out = stdout)
{
    std::vector<std::string> order;
    for (const auto& r : rows())
    {
        const std::string key = r.layout + '\x1f' + r.mode;
        if (std::find(order.begin(), order.end(), key) == order.end())
        {
            order.push_back(key);
        }
    }
    std::vector<int> sizes;
    std::vector<int> densities;
    for (const auto& r : rows())
    {
        if (std::find(sizes.begin(), sizes.end(), r.size) == sizes.end())
        {
            sizes.push_back(r.size);
        }
        if (std::find(densities.begin(), densities.end(), r.density) == densities.end())
        {
            densities.push_back(r.density);
        }
    }
    std::sort(sizes.begin(), sizes.end());
    std::sort(densities.begin(), densities.end());

    for (const auto& key : order)
    {
        const auto sep = key.find('\x1f');
        const std::string layout = key.substr(0, sep);
        const std::string mode = key.substr(sep + 1);
        for (int d : densities)
        {
            std::fprintf(out, "\n### %s — %s [%d%%]\n", layout.c_str(), mode.c_str(), d);
            std::fprintf(out, "\n| Size | ns/op (min) | ns/op (median) | ns/elem (median) |\n");
            std::fprintf(out, "|---:|---:|---:|---:|\n");
            for (int s : sizes)
            {
                const Row* hit = nullptr;
                for (const auto& r : rows())
                {
                    if (r.layout == layout && r.mode == mode && r.size == s && r.density == d)
                    {
                        hit = &r;
                        break;
                    }
                }
                if (hit == nullptr)
                {
                    std::fprintf(out, "| %d | n/a | n/a | n/a |\n", s);
                    continue;
                }
                std::fprintf(
                    out, "| %d | %.1f | %.1f | %.2f |\n", s,
                    hit->ns_per_elem_min * static_cast<double>(s),
                    hit->ns_per_elem * static_cast<double>(s), hit->ns_per_elem
                );
            }
        }
    }
}

// Deterministic null pattern shared by all three drivers: element i is null iff
// (i * density) mod 100 < density. Interleaved (not banded), no RNG,
// reproducible across languages, and exactly proportional for n a multiple of
// 100.
inline bool is_null_at(int i, int density)
{
    if (density <= 0)
    {
        return false;
    }
    return (i * density) % kDensityModulus < density;
}

// Value generators, identical in all three drivers.
inline std::int64_t int_value(int i)
{
    return i % kValueModulus;
}

inline bool bool_value(int i)
{
    return i % 2 == 0;
}

inline std::string string_value(int i)
{
    return "v" + std::to_string(i);
}


inline Options parse_options(int argc, char** argv)
{
    Options opts;
    for (int i = 1; i < argc; ++i)
    {
        const std::string_view arg = argv[i];
        if (arg == "--quick")
        {
            opts.quick = true;
        }
        else if (arg == "--verify")
        {
            opts.verify = true;
        }
        else if (arg == "--verify-cases")
        {
            opts.verify_cases = true;
        }
        else if (arg.substr(0, 9) == "--filter:")
        {
            opts.filter = std::string(arg.substr(9));
        }
    }
    options() = opts;
    return opts;
}


inline std::vector<int> run_sizes(const Options& opts)
{
    if (opts.verify_cases)
    {
        return {kVerifyCaseCount};
    }
    const int* src = opts.quick ? std::begin(kQuickSizes) : std::begin(kFullSizes);
    const int* end = opts.quick ? std::end(kQuickSizes) : std::end(kFullSizes);
    return {src, end};
}

}  // namespace crossbench
