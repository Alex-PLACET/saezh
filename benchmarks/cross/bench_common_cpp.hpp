// Shared timing protocol and Markdown emission for the cross-implementation
// benchmark. Header-only; included by bench_arrow.cpp and bench_sparrow.cpp.
//
// The protocol mirrors benchmarks/bench_common.nim exactly: one untimed warmup,
// an iteration count sized so a repetition lasts >= 50 ms, 5 repetitions, and
// the median reported. Numbers from the three drivers are therefore comparable.

#pragma once

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <string>
#include <string_view>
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

template <class Body>
void run_case(std::string layout, std::string mode, std::string impl, int size, int density, Body&& body)
{
    const Timing timing = time_case(body, size);
    rows().push_back(Row{std::move(layout), std::move(mode), std::move(impl), size, density,
                         timing.median_ns_per_elem, timing.min_ns_per_elem});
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
                double value = -1.0;
                for (const auto& r : rows())
                {
                    if (r.layout == layout && r.mode == mode && r.size == s && r.density == d)
                    {
                        value = r.ns_per_elem;
                        break;
                    }
                }
                if (value < 0.0)
                {
                    std::fprintf(out, "| %d | n/a | n/a | n/a |\n", s);
                }
                else
                {
                    double min_value = value;
                    for (const auto& r : rows())
                    {
                        if (r.layout == layout && r.mode == mode && r.size == s && r.density == d)
                        {
                            min_value = r.ns_per_elem_min;
                            break;
                        }
                    }
                    std::fprintf(
                        out, "| %d | %.1f | %.1f | %.2f |\n", s, min_value * static_cast<double>(s),
                        value * static_cast<double>(s), value
                    );
                }
            }
        }
    }
}

// Deterministic null pattern shared by all three drivers: element i is null iff
// (i * density) mod 100 < density. Interleaved (not banded), no RNG,
// reproducible across languages, and exactly proportional for n a multiple of
// 100. (The plan's literal (i*100/n) mod 100 < density bands all nulls at the
// front, which makes the branch perfectly predictable and misrepresents the
// null-checked path; this form keeps its stated "evenly spread" intent.)
inline bool is_null_at(int i, int n, int density)
{
    (void)n;
    if (density <= 0)
    {
        return false;
    }
    return (i * density) % 100 < density;
}

// Value generators, identical in all three drivers.
inline std::int64_t int_value(int i)
{
    return i % 64;
}

inline bool bool_value(int i)
{
    return i % 2 == 0;
}

inline std::string string_value(int i)
{
    return "v" + std::to_string(i);
}

}  // namespace crossbench
