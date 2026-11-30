// Arrow-vs-saezh Int32 read benchmark: one fixed input, eight read modes.
//
// Data shape (identical to bench_primitive_reads.nim):
//   slots   = 16381 logical int32 elements
//   j       = physical buffer index, j = offset + i (offsets 0 and 5)
//   payload = int32((j * 37) mod 1009)  -- written for null slots too
//   null    = density > 0 and (j * density) mod 100 < density
//
// Arrays are built from raw buffers with ArrayData::Make, not from a builder,
// precisely so a null slot keeps the same payload as the saezh array rather
// than Arrow's builder zero-filling AppendNull slots.
//
// Modes: raw-indexed (Value), checked-indexed (IsNull + Value),
// optional-indexed (operator[], consumes the value), raw-scan (raw_values
// pointer range), optional-scan (native stl::ArrayIterator via begin/end,
// consumes the value), raw-view-indexed (same unchecked Value scan as
// raw-indexed, mapped to the saezh read-view indexed mode), raw-view-full
// (unchecked Value scan whose bound is a.length(), visible inside the scan),
// and raw-indexed-checked (benchmark-local bounds-checked reference: a uint64
// compare against a.length() that throws std::out_of_range, then Value; this is
// NOT an Arrow native API, it exists only to match saezh's checked `value`).
//
// Anti-elision (same on both sides): every scan is compiled noinline, ends with
// an empty asm block carrying a "memory" clobber, and XORs its checksum into a
// volatile sink. The clobber keeps the loop vectorisable but forbids the
// compiler from reusing a previous result across the harness's repeated body
// calls; the volatile store keeps the call itself observable. The checksum is
// asserted against the same constants as the Nim driver before any timing.

#include "bench_common_cpp.hpp"

#include <arrow/api.h>
#include <arrow/buffer.h>
#include <arrow/util/bit_util.h>

#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>

namespace
{

constexpr int kSlots = 16381;
constexpr int kDensities[4] = {0, 10, 50, 90};
constexpr int kOffsets[2] = {0, 5};

// XOR of the read int32s; index 0 = offset 0, index 1 = offset 5. Raw paths
// include the payload of null slots; checked/optional paths xor nothing there.
constexpr std::uint32_t kRawSum[2] = {0x000002ceu, 0x0000015bu};
constexpr std::uint32_t kCheckedSum[2][4] = {
    {0x000002ceu, 0x000001dfu, 0x000001a9u, 0x00000377u},
    {0x0000015bu, 0x0000024au, 0x00000314u, 0x000001ebu},
};

std::int32_t payload(std::int64_t j)
{
    return static_cast<std::int32_t>((j * 37) % 1009);
}

bool is_null_at(std::int64_t j, int density)
{
    return density > 0 && (j * density) % 100 < density;
}

// ---------------------------------------------------------------- builders --

std::shared_ptr<arrow::Int32Array> build_int32(int64_t len, int density)
{
    const std::shared_ptr<arrow::Buffer> values =
        std::move(arrow::AllocateBuffer(len * static_cast<int64_t>(sizeof(std::int32_t))))
            .ValueOrDie();
    auto* v = reinterpret_cast<std::int32_t*>(values->mutable_data());

    std::shared_ptr<arrow::Buffer> validity;
    std::int64_t nulls = 0;
    if (density > 0)
    {
        validity = std::move(arrow::AllocateBuffer((len + 7) / 8)).ValueOrDie();
        std::memset(validity->mutable_data(), 0, static_cast<std::size_t>(validity->size()));
        auto* bits = validity->mutable_data();
        for (std::int64_t j = 0; j < len; ++j)
        {
            v[j] = payload(j);          // payload written for null slots too
            if (is_null_at(j, density))
            {
                ++nulls;
            }
            else
            {
                arrow::bit_util::SetBit(bits, j);
            }
        }
    }
    else
    {
        for (std::int64_t j = 0; j < len; ++j)
        {
            v[j] = payload(j);
        }
    }

    auto data = arrow::ArrayData::Make(arrow::int32(), len, {validity, values}, nulls);
    return std::make_shared<arrow::Int32Array>(data);
}

// ------------------------------------------------------------------- scans --

#define READ_NOINLINE __attribute__((noinline))

READ_NOINLINE std::uint32_t scan_raw_indexed(const arrow::Int32Array& a, std::int64_t n)
{
    std::uint32_t acc = 0;
    for (std::int64_t i = 0; i < n; ++i)
    {
        acc ^= static_cast<std::uint32_t>(a.Value(i));
    }
    asm volatile("" ::: "memory");
    crossbench::keep(acc);
    return acc;
}

READ_NOINLINE std::uint32_t scan_checked_indexed(const arrow::Int32Array& a, std::int64_t n)
{
    std::uint32_t acc = 0;
    for (std::int64_t i = 0; i < n; ++i)
    {
        if (!a.IsNull(i))
        {
            acc ^= static_cast<std::uint32_t>(a.Value(i));
        }
    }
    asm volatile("" ::: "memory");
    crossbench::keep(acc);
    return acc;
}

READ_NOINLINE std::uint32_t scan_optional_indexed(const arrow::Int32Array& a, std::int64_t n)
{
    std::uint32_t acc = 0;
    for (std::int64_t i = 0; i < n; ++i)
    {
        const std::optional<std::int32_t> v = a[i];
        if (v.has_value())              // consume the value, not just presence
        {
            acc ^= static_cast<std::uint32_t>(*v);
        }
    }
    asm volatile("" ::: "memory");
    crossbench::keep(acc);
    return acc;
}

READ_NOINLINE std::uint32_t scan_raw(const arrow::Int32Array& a, std::int64_t n)
{
    std::uint32_t acc = 0;
    const std::int32_t* data = a.raw_values();   // already offset-adjusted
    for (std::int64_t i = 0; i < n; ++i)
    {
        acc ^= static_cast<std::uint32_t>(data[i]);
    }
    asm volatile("" ::: "memory");
    crossbench::keep(acc);
    return acc;
}

READ_NOINLINE std::uint32_t scan_optional(const arrow::Int32Array& a, std::int64_t n)
{
    std::uint32_t acc = 0;
    for (auto v : a)                     // native optional iterator
    {
        if (v.has_value())
        {
            acc ^= static_cast<std::uint32_t>(*v);
        }
    }
    asm volatile("" ::: "memory");
    crossbench::keep(acc);
    return acc;
}

// Prefix variant: the caller has already narrowed the logical range to `n`
// (a Slice), so the loop bound and the accessor's bound are the same value —
// the shape saezh's `prefixTo` produces.
READ_NOINLINE std::uint32_t scan_raw_view_prefix(const arrow::Int32Array& a, std::int64_t /*n*/)
{
    const std::int64_t len = a.length();
    std::uint32_t acc = 0;
    for (std::int64_t i = 0; i < len; ++i)
    {
        acc ^= static_cast<std::uint32_t>(a.Value(i));
    }
    asm volatile("" ::: "memory");
    crossbench::keep(acc);
    return acc;
}

READ_NOINLINE std::uint32_t scan_raw_view_full(const arrow::Int32Array& a, std::int64_t /*n*/)
{
    // `n` is ignored; the bound is the array length, visible inside the scan.
    const std::int64_t len = a.length();
    std::uint32_t acc = 0;
    for (std::int64_t i = 0; i < len; ++i)
    {
        acc ^= static_cast<std::uint32_t>(a.Value(i));
    }
    asm volatile("" ::: "memory");
    crossbench::keep(acc);
    return acc;
}

// Benchmark-local checked reference, NOT an Arrow API: explicit uint64 compare
// (one compare rejects both negative and out-of-range indices), then Value.
std::int32_t checked_value(const arrow::Int32Array& a, std::int64_t i)
{
    if (static_cast<std::uint64_t>(i) >= static_cast<std::uint64_t>(a.length()))
    {
        throw std::out_of_range("benchmark-local checked accessor");
    }
    return a.Value(i);
}

READ_NOINLINE std::uint32_t scan_raw_indexed_checked(const arrow::Int32Array& a, std::int64_t n)
{
    std::uint32_t acc = 0;
    for (std::int64_t i = 0; i < n; ++i)
    {
        acc ^= static_cast<std::uint32_t>(checked_value(a, i));
    }
    asm volatile("" ::: "memory");
    crossbench::keep(acc);
    return acc;
}

#undef READ_NOINLINE

struct Scan
{
    const char* mode;
    std::uint32_t (*fn)(const arrow::Int32Array&, std::int64_t);
};

// raw-view-indexed deliberately reuses scan_raw_indexed: the read-view mode's
// Arrow counterpart is the existing unchecked Value scan over an explicit n.
constexpr Scan kScans[12] = {
    {"raw-indexed", scan_raw_indexed},
    {"checked-indexed", scan_checked_indexed},
    {"optional-indexed", scan_optional_indexed},
    {"raw-scan", scan_raw},
    {"optional-scan", scan_optional},
    {"raw-view-indexed", scan_raw_indexed},
    {"raw-view-full", scan_raw_view_full},
    {"raw-view-prefix", scan_raw_view_prefix},
    {"raw-mutable-scan", scan_raw},
    {"raw-indexed-bound", scan_raw_indexed_checked},
    {"raw-view-bound", scan_raw_indexed_checked},
    {"raw-indexed-checked", scan_raw_indexed_checked},
};

std::uint32_t expected_sum(const char* mode, int oi, int di)
{
    if (std::strcmp(mode, "raw-indexed") == 0 || std::strcmp(mode, "raw-scan") == 0 ||
        std::strcmp(mode, "raw-view-indexed") == 0 ||
        std::strcmp(mode, "raw-view-full") == 0 ||
        std::strcmp(mode, "raw-view-prefix") == 0 ||
        std::strcmp(mode, "raw-mutable-scan") == 0 ||
        std::strcmp(mode, "raw-indexed-bound") == 0 ||
        std::strcmp(mode, "raw-view-bound") == 0 ||
        std::strcmp(mode, "raw-indexed-checked") == 0)
    {
        return kRawSum[oi];
    }
    return kCheckedSum[oi][di];
}

std::string lower(std::string s)
{
    for (auto& c : s)
    {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return s;
}

std::string case_name(int off, int density, const char* mode)
{
    return "Int32Array offset=" + std::to_string(off) + " " + mode + " null=" +
           std::to_string(density) + "%";
}

}  // namespace

int main(int argc, char** argv)
{
    std::string filter;
    for (int i = 1; i < argc; ++i)
    {
        const std::string arg = argv[i];
        if (arg.rfind("--filter:", 0) == 0)
        {
            filter = lower(arg.substr(9));
        }
    }

    std::printf("## Arrow Int32 reads: slots=%d, offsets=0,5, null densities=0,10,50,90\n", kSlots);
    std::printf("CHECKSUMS (asserted before any timing)\n");

    std::shared_ptr<arrow::Int32Array> fulls[4];
    for (int di = 0; di < 4; ++di)
    {
        fulls[di] = build_int32(kSlots + kOffsets[1], kDensities[di]);
    }

    // Verification: every case, always, so both drivers print the same 64
    // checksum lines regardless of any --filter.
    std::shared_ptr<arrow::Int32Array> typed[2][4];
    for (int oi = 0; oi < 2; ++oi)
    {
        for (int di = 0; di < 4; ++di)
        {
            typed[oi][di] = std::static_pointer_cast<arrow::Int32Array>(
                fulls[di]->Slice(kOffsets[oi], kSlots)
            );
            for (const Scan& s : kScans)
            {
                const std::uint32_t got = s.fn(*typed[oi][di], kSlots);
                const std::uint32_t exp = expected_sum(s.mode, oi, di);
                std::printf(
                    "CHECKSUM offset=%d null=%d mode=%s got=0x%08x expected=0x%08x\n",
                    kOffsets[oi], kDensities[di], s.mode, static_cast<unsigned>(got),
                    static_cast<unsigned>(exp)
                );
                if (got != exp)
                {
                    std::printf(
                        "MISMATCH mode=%s offset=%d null=%d\n", s.mode, kOffsets[oi],
                        kDensities[di]
                    );
                    return 1;
                }
            }
        }
    }

    // Untimed self-check of the benchmark-local checked accessor: both a
    // negative and a length (one-past-end) index must be rejected. This is a
    // plain assert-style abort, no test framework.
    {
        const arrow::Int32Array& probe = *typed[0][0];
        bool neg_rejected = false;
        bool len_rejected = false;
        try
        {
            (void)checked_value(probe, -1);
        }
        catch (const std::out_of_range&)
        {
            neg_rejected = true;
        }
        try
        {
            (void)checked_value(probe, probe.length());
        }
        catch (const std::out_of_range&)
        {
            len_rejected = true;
        }
        if (!neg_rejected || !len_rejected)
        {
            std::printf(
                "CHECKED-ACCESSOR FAILED: negative_rejected=%d length_rejected=%d\n",
                static_cast<int>(neg_rejected), static_cast<int>(len_rejected)
            );
            return 1;
        }
    }

    // Same Markdown shape as bench_common's `bench` table (one section per
    // case, one fixed size), so the two logs are diffable and the runner can
    // join them line by line.
    for (int oi = 0; oi < 2; ++oi)
    {
        for (int di = 0; di < 4; ++di)
        {
            const arrow::Int32Array* p = typed[oi][di].get();
            for (const Scan& s : kScans)
            {
                const std::string name = case_name(kOffsets[oi], kDensities[di], s.mode);
                if (!filter.empty() && lower(name).find(filter) == std::string::npos)
                {
                    continue;
                }
                const crossbench::Timing t = crossbench::time_case(
                    [p, fn = s.fn]() { fn(*p, kSlots); }, kSlots
                );
                const double ns_op_min = t.min_ns_per_elem * static_cast<double>(kSlots);
                const double ns_op_med = t.median_ns_per_elem * static_cast<double>(kSlots);
                std::printf("\n### %s\n", name.c_str());
                std::printf("\n| Size | ns/op (min) | ns/op (median) | ns/elem (median) |\n");
                std::printf("|---:|---:|---:|---:|\n");
                std::printf(
                    "| %d | %.1f | %.1f | %.2f |\n", kSlots, ns_op_min, ns_op_med,
                    t.median_ns_per_elem
                );
            }
        }
    }

    return 0;
}
