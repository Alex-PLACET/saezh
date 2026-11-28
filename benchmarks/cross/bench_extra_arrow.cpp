// Patterns beyond the sequential read sweep, matching bench_extra.nim:
//
// - `append`: build an array one value at a time with Arrow's builders
//   (Append / AppendNull, then Finish).
// - `random raw` / `random checked`: read every row once in a fixed
//   pseudo-random order, idx[i] = (i * 7919 + 13) mod n.
// - `slice raw` / `slice checked`: scan the odd-offset slice [3, n + 3) of an
//   (n + 3)-row array, so neither payload nor validity is byte-aligned.
//
// --verify-cases checks every appended array element by element and prints one
// checksum per access case, which run_extra.sh compares across drivers.

#include <cstdint>
#include <cstdio>
#include <memory>
#include <string>
#include <type_traits>
#include <vector>

#include <arrow/api.h>

#include "bench_common_cpp.hpp"

namespace cb = crossbench;

namespace
{

constexpr int kSliceStart = 3;
bool g_ok = true;

std::vector<std::string> g_strings;  // built before timing

std::int32_t int32_value(int i) { return static_cast<std::int32_t>(cb::int_value(i)); }
std::int64_t int64_value(int i) { return cb::int_value(i); }
double float64_value(int i) { return static_cast<double>(cb::int_value(i)); }
bool bool_value(int i) { return cb::bool_value(i); }
std::string string_value(int i) { return g_strings[static_cast<std::size_t>(i)]; }

void ensure_strings(int n)
{
    while (static_cast<int>(g_strings.size()) < n)
    {
        g_strings.push_back(cb::string_value(static_cast<int>(g_strings.size())));
    }
}

template <class Builder, class Value>
std::shared_ptr<arrow::Array> build(int rows, int d, Value (*value)(int))
{
    Builder b;
    for (int i = 0; i < rows; ++i)
    {
        if (cb::is_null_at(i, d)) (void)b.AppendNull();
        else (void)b.Append(value(i));
    }
    std::shared_ptr<arrow::Array> out;
    (void)b.Finish(&out);
    return out;
}

// ---------------------------------------------------------------- append --

template <class Builder, class ArrayType, class Value>
void bench_append(const char* layout, int n, int d, Value (*value)(int))
{
    if (cb::options().verify_cases)
    {
        const auto out = build<Builder>(n, d, value);
        const auto* a = static_cast<const ArrayType*>(out.get());
        for (int i = 0; i < n; ++i)
        {
            const bool null = cb::is_null_at(i, d);
            bool ok = a->IsNull(i) == null;
            if (ok && !null)
            {
                if constexpr (std::is_same_v<ArrayType, arrow::StringArray>)
                    ok = a->GetString(i) == value(i);
                else
                    ok = a->Value(i) == value(i);
            }
            if (!ok)
            {
                std::fprintf(stderr, "verify failed: %s n=%d d=%d\n", layout, n, d);
                g_ok = false;
            }
        }
        return;  // the Nim driver prints no append checksums either
    }
    const auto body = [n, d, value]() {
        const auto out = build<Builder>(n, d, value);
        cb::keep(out->length() ^ (out->null_count() << 20));
    };
    cb::run_case(layout, "append", "arrow", n, d, body);
}

// ----------------------------------------------- random access and slices --

template <class ArrayType>
std::int64_t payload(const ArrayType* a, int i)
{
    if constexpr (std::is_same_v<ArrayType, arrow::StringArray>)
        return a->value_length(i);
    else
        return static_cast<std::int64_t>(a->Value(i));
}

template <class ArrayType, bool Random, bool Checked>
void access_case(const char* layout, const char* mode, int n, int d,
                 const std::shared_ptr<arrow::Array>& owner, const std::vector<int>& order)
{
    const auto* a = static_cast<const ArrayType*>(owner.get());
    const int* idx = order.data();
    const auto body = [a, idx, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const int j = Random ? idx[i] : i;
            if (!Checked || !a->IsNull(j))
            {
                acc ^= payload(a, j);
            }
        }
        cb::keep(acc);
    };
    cb::run_case(layout, mode, "arrow", n, d, body);
}

template <class Builder, class ArrayType, class Value>
void bench_access(const char* layout, int n, int d, Value (*value)(int))
{
    std::vector<int> order(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        order[static_cast<std::size_t>(i)] =
            static_cast<int>((static_cast<std::int64_t>(i) * 7919 + 13) % n);
    }
    const auto full = build<Builder>(n, d, value);
    access_case<ArrayType, true, false>(layout, "random raw", n, d, full, order);
    access_case<ArrayType, true, true>(layout, "random checked", n, d, full, order);
    const auto slice = build<Builder>(n + kSliceStart, d, value)->Slice(kSliceStart, n);
    access_case<ArrayType, false, false>(layout, "slice raw", n, d, slice, order);
    access_case<ArrayType, false, true>(layout, "slice checked", n, d, slice, order);
}

}  // namespace

int main(int argc, char** argv)
{
    const cb::Options opts = cb::parse_options(argc, argv);
    for (int n : cb::run_sizes(opts))
    {
        ensure_strings(n + kSliceStart);
        for (int d : cb::kDensities)
        {
            bench_append<arrow::Int32Builder, arrow::Int32Array>("Int32Array", n, d, int32_value);
            bench_append<arrow::Int64Builder, arrow::Int64Array>("Int64Array", n, d, int64_value);
            bench_append<arrow::DoubleBuilder, arrow::DoubleArray>("Float64Array", n, d, float64_value);
            bench_append<arrow::BooleanBuilder, arrow::BooleanArray>("BooleanArray", n, d, bool_value);
            bench_append<arrow::StringBuilder, arrow::StringArray>("StringArray", n, d, string_value);
            bench_access<arrow::Int32Builder, arrow::Int32Array>("Int32Array", n, d, int32_value);
            bench_access<arrow::Int64Builder, arrow::Int64Array>("Int64Array", n, d, int64_value);
            bench_access<arrow::DoubleBuilder, arrow::DoubleArray>("Float64Array", n, d, float64_value);
            bench_access<arrow::StringBuilder, arrow::StringArray>("StringArray", n, d, string_value);
        }
    }
    if (opts.verify_cases)
    {
        std::printf("%s\n", g_ok ? "append cases verified" : "append verification FAILED");
        return g_ok ? 0 : 1;
    }
    cb::emit_markdown();
    return 0;
}
