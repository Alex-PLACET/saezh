// Read-only element-access benchmark for Sparrow.
//
// Mirrors bench_arrow.cpp: same value/null spec, same three read modes, same
// timing protocol. Construction is outside the timed region.
//
// Modes:
//   1 raw       -- operator[] then get(), which does not check validity
//   2 checked   -- has_value(i) ? operator[](i).get() : default
//   3 optional  -- the nullable returned by operator[], as-is
//
// `operator[]` reads the bitmap bit to build the nullable, so "raw" here still
// pays for the bitmap load (that is Sparrow's accessor; there is no public path
// that skips it). `nullable::get()` is noexcept and does not branch;
// `nullable::value()` throws and is never used.

#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "sparrow/array.hpp"
#include "sparrow/date_array.hpp"
#include "sparrow/decimal_array.hpp"
#include "sparrow/dictionary_encoded_array.hpp"
#include "sparrow/fixed_width_binary_array.hpp"
#include "sparrow/list_array.hpp"
#include "sparrow/map_array.hpp"
#include "sparrow/primitive_array.hpp"
#include "sparrow/run_end_encoded_array.hpp"
#include "sparrow/struct_array.hpp"
#include "sparrow/timestamp_array.hpp"
#include "sparrow/union_array.hpp"
#include "sparrow/utils/nullable.hpp"
#include "sparrow/variable_size_binary_array.hpp"

#include "bench_common_cpp.hpp"

namespace cb = crossbench;
using namespace sparrow;

namespace
{

int kSizes[] = {100, 1000, 10000, 100000};
constexpr int kDensities[] = {0, 10, 50, 90};

// Validity as a bool range, accepted by every sparrow array constructor.
std::vector<bool> validity_for(int n, int density)
{
    std::vector<bool> valid(static_cast<std::size_t>(n), true);
    for (int i = 0; i < n; ++i)
    {
        valid[static_cast<std::size_t>(i)] = !cb::is_null_at(i, n, density);
    }
    return valid;
}

// ---------------------------------------------------------------- builders --

primitive_array<std::int32_t> make_int32(int n, int density)
{
    std::vector<std::int32_t> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(cb::int_value(i));
    }
    return primitive_array<std::int32_t>(vals, validity_for(n, density));
}

primitive_array<std::int64_t> make_int64(int n, int density)
{
    std::vector<std::int64_t> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = cb::int_value(i);
    }
    return primitive_array<std::int64_t>(vals, validity_for(n, density));
}

primitive_array<double> make_float64(int n, int density)
{
    std::vector<double> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = static_cast<double>(cb::int_value(i));
    }
    return primitive_array<double>(vals, validity_for(n, density));
}

primitive_array<bool> make_bool(int n, int density)
{
    std::vector<bool> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = cb::bool_value(i);
    }
    return primitive_array<bool>(vals, validity_for(n, density));
}

string_array make_string(int n, int density)
{
    std::vector<std::string> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = cb::string_value(i);
    }
    return string_array(vals, validity_for(n, density));
}

binary_array make_binary(int n, int density)
{
    std::vector<std::string> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = cb::string_value(i);
    }
    return binary_array(vals, validity_for(n, density));
}


date_days_array make_date32(int n, int density)
{
    std::vector<date_days> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = date_days{std::chrono::days{cb::int_value(i)}};
    }
    return date_days_array(vals, validity_for(n, density));
}

decimal_64_array make_decimal(int n, int density)
{
    std::vector<std::int64_t> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = static_cast<std::int64_t>(cb::int_value(i)) * 100;
    }
    return decimal_64_array(vals, validity_for(n, density), 18, 2);
}

list_array make_list(int n, int density)
{
    // Two int32 elements per list, matching the Arrow driver.
    auto flat = make_int32(2 * n, 0);
    std::vector<std::int32_t> offsets(static_cast<std::size_t>(n) + 1);
    for (int i = 0; i <= n; ++i)
    {
        offsets[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(2 * i);
    }
    return list_array(array(std::move(flat)), offsets, validity_for(n, density));
}

struct_array make_struct(int n, int density)
{
    std::vector<array> children;
    children.push_back(array(make_int32(n, 0)));
    return struct_array(children, validity_for(n, density));
}


map_array make_map(int n, int density)
{
    // One key/value pair per slot, matching the Arrow driver.
    std::vector<std::int32_t> keys(static_cast<std::size_t>(n));
    std::vector<std::int32_t> items(static_cast<std::size_t>(n));
    std::vector<std::int32_t> offsets(static_cast<std::size_t>(n) + 1);
    for (int i = 0; i < n; ++i)
    {
        keys[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(cb::int_value(i));
        items[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(cb::int_value(i) + 1);
        offsets[static_cast<std::size_t>(i)] = i;
    }
    offsets[static_cast<std::size_t>(n)] = n;
    auto key_array = primitive_array<std::int32_t>(keys, false);
    auto item_array = primitive_array<std::int32_t>(items, false);
    return map_array(
        array(std::move(key_array)),
        array(std::move(item_array)),
        offsets,
        validity_for(n, density)
    );
}

dictionary_encoded_array<std::int32_t> make_dictionary(int n, int density)
{
    // Dictionary of 64 int32 values; every slot points at (i mod 64).
    std::vector<std::int32_t> dict(64);
    for (int k = 0; k < 64; ++k)
    {
        dict[static_cast<std::size_t>(k)] = static_cast<std::int32_t>(k);
    }
    std::vector<std::int32_t> keys(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        keys[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(cb::int_value(i));
    }
    auto dict_array = primitive_array<std::int32_t>(dict, false);
    return dictionary_encoded_array<std::int32_t>(
        std::move(keys),
        array(std::move(dict_array)),
        validity_for(n, density)
    );
}

run_end_encoded_array make_run_end(int n, int density)
{
    // One run per element, matching the Arrow driver.
    std::vector<std::int32_t> run_ends(static_cast<std::size_t>(n));
    std::vector<std::int32_t> values(static_cast<std::size_t>(n));
    std::vector<bool> valid(static_cast<std::size_t>(n), true);
    for (int i = 0; i < n; ++i)
    {
        run_ends[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(i + 1);
        values[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(cb::int_value(i));
        valid[static_cast<std::size_t>(i)] = !cb::is_null_at(i, n, density);
    }
    auto ends = primitive_array<std::int32_t>(run_ends, false);
    auto vals = primitive_array<std::int32_t>(values, valid);
    return run_end_encoded_array(array(std::move(ends)), array(std::move(vals)));
}

sparse_union_array make_sparse_union(int n, int density)
{
    std::vector<std::int32_t> a(static_cast<std::size_t>(n));
    std::vector<std::int32_t> b(static_cast<std::size_t>(n));
    u8_buffer<std::uint8_t> type_ids(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        a[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(cb::int_value(i));
        b[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(cb::int_value(i) + 1);
        type_ids[static_cast<std::size_t>(i)] = static_cast<std::uint8_t>(i % 2);
    }
    std::vector<array> children;
    children.push_back(array(primitive_array<std::int32_t>(a, false)));
    children.push_back(array(primitive_array<std::int32_t>(b, false)));
    return sparse_union_array(std::move(children), std::move(type_ids));
}

// Nested layouts: the public API returns a reference/value proxy, never a raw
// scalar, so mode 1 has no distinct raw path here -- all three modes call
// operator[] and differ only in what they consume from the nullable.
template <class ArrayType>
void bench_proxy(const char* layout, int n, int density, ArrayType a)
{
    const ArrayType* p = &a;
    cb::run_case(
        layout, "raw", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const auto v = p->operator[](static_cast<std::size_t>(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "checked", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const auto v = p->operator[](static_cast<std::size_t>(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "optional", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const auto v = p->operator[](static_cast<std::size_t>(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}


fixed_width_binary_array make_fixed_binary(int n, int density)
{
    constexpr int kByteWidth = 8;
    std::vector<std::array<byte_t, kByteWidth>> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        for (int j = 0; j < kByteWidth; ++j)
        {
            vals[static_cast<std::size_t>(i)][static_cast<std::size_t>(j)] =
                static_cast<byte_t>((i + j) % 256);
        }
    }
    return fixed_width_binary_array(vals, validity_for(n, density));
}

big_string_array make_large_string(int n, int density)
{
    std::vector<std::string> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = cb::string_value(i);
    }
    return big_string_array(vals, validity_for(n, density));
}

decimal_32_array make_decimal32(int n, int density)
{
    std::vector<std::int32_t> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(cb::int_value(i)) * 100;
    }
    return decimal_32_array(vals, validity_for(n, density), 9, 2);
}

decimal_128_array make_decimal128(int n, int density)
{
    std::vector<std::int64_t> vals(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        vals[static_cast<std::size_t>(i)] = static_cast<std::int64_t>(cb::int_value(i)) * 100;
    }
    return decimal_128_array(vals, validity_for(n, density), 18, 2);
}

dense_union_array make_dense_union(int n, int density)
{
    std::vector<std::int32_t> a;
    std::vector<std::int32_t> b;
    u8_buffer<std::uint8_t> type_ids(static_cast<std::size_t>(n));
    std::vector<std::int32_t> offsets(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i)
    {
        const bool use_a = (i % 2) == 0;
        type_ids[static_cast<std::size_t>(i)] = static_cast<std::uint8_t>(use_a ? 0 : 1);
        offsets[static_cast<std::size_t>(i)] = static_cast<std::int32_t>(use_a ? a.size() : b.size());
        if (use_a)
        {
            a.push_back(static_cast<std::int32_t>(cb::int_value(i)));
        }
        else
        {
            b.push_back(static_cast<std::int32_t>(cb::int_value(i) + 1));
        }
    }
    std::vector<array> children;
    children.push_back(array(primitive_array<std::int32_t>(a, false)));
    children.push_back(array(primitive_array<std::int32_t>(b, false)));
    return dense_union_array(std::move(children), std::move(type_ids), std::move(offsets));
}

// --------------------------------------------------------------- measuring --

// A cheap, type-uniform int64 the sink can consume, for every sparrow value
// type: numbers convert directly, chrono time_points expose their count, and
// decimals expose their unscaled storage.
template <class T>
std::int64_t scalar_of(const T& v)
{
    if constexpr (std::is_same_v<T, bool>)
    {
        return v ? 1 : 0;
    }
    else if constexpr (std::is_arithmetic_v<T>)
    {
        return static_cast<std::int64_t>(v);
    }
    else if constexpr (requires { v.storage(); })
    {
        return static_cast<std::int64_t>(v.storage());
    }
    else
    {
        return static_cast<std::int64_t>(v.time_since_epoch().count());
    }
}

template <class T, class ArrayType>
void bench_primitive(const char* layout, int n, int density, const ArrayType& a)
{
    const ArrayType* p = &a;
    cb::run_case(
        layout, "raw", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (scalar_of((*p)[static_cast<std::size_t>(i)].get()));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "checked", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const auto v = (*p)[static_cast<std::size_t>(i)];
                acc ^= (v.has_value() ? scalar_of(v.get()) : 0);
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "optional", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const auto v = (*p)[static_cast<std::size_t>(i)];
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

// Variable-size binary: operator[] yields a string_view-backed nullable.
template <class ArrayType>
void bench_varbinary(const char* layout, int n, int density, const ArrayType& a)
{
    const ArrayType* p = &a;
    cb::run_case(
        layout, "raw", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (static_cast<std::int64_t>(p->operator[](static_cast<std::size_t>(i)).get().size()));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "checked", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const auto v = p->operator[](static_cast<std::size_t>(i));
                acc ^= (v.has_value() ? static_cast<std::int64_t>(v.get().size()) : 0);
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "optional", "sparrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const auto v = p->operator[](static_cast<std::size_t>(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

}  // namespace

int main(int argc, char** argv)
{
    for (int i = 1; i < argc; ++i)
    {

        if (std::strcmp(argv[i], "--quick") == 0)
        {
            kSizes[0] = 10;
            kSizes[1] = 100;
            kSizes[2] = 1000;
            kSizes[3] = -1;
            continue;
        }
        if (std::strcmp(argv[i], "--verify") == 0)
        {
            constexpr int kN = 16;
            constexpr int kDensity = 50;
            const auto a = make_int32(kN, kDensity);
            int nulls = 0;
            for (int i = 0; i < kN; ++i)
            {
                const auto v = a[static_cast<std::size_t>(i)];
                if (!v.has_value())
                {
                    ++nulls;
                    std::printf("null\n");
                }
                else
                {
                    std::printf("%d\n", v.get());
                }
            }
            std::fprintf(stderr, "nulls=%d\n", nulls);
            return nulls == 8 ? 0 : 1;
        }
    }

    for (int n : kSizes)
    {
        if (n < 0) continue;
        for (int d : kDensities)
        {
            bench_primitive<std::int32_t>("Int32Array", n, d, make_int32(n, d));
            bench_primitive<std::int64_t>("Int64Array", n, d, make_int64(n, d));
            bench_primitive<double>("Float64Array", n, d, make_float64(n, d));
            bench_primitive<bool>("BooleanArray", n, d, make_bool(n, d));
            bench_varbinary("StringArray", n, d, make_string(n, d));
            bench_varbinary("BinaryArray", n, d, make_binary(n, d));
            bench_varbinary("LargeStringArray", n, d, make_large_string(n, d));
            bench_varbinary("FixedSizeBinaryArray", n, d, make_fixed_binary(n, d));
            bench_primitive<date_days>("Date32Array", n, d, make_date32(n, d));
            bench_primitive<decimal<std::int64_t>>("Decimal64Array", n, d, make_decimal(n, d));
            bench_primitive<decimal<std::int32_t>>("Decimal32Array", n, d, make_decimal32(n, d));
            bench_proxy<decimal_128_array>("Decimal128Array", n, d, make_decimal128(n, d));
            bench_proxy<list_array>("ListArray", n, d, make_list(n, d));
            bench_proxy<struct_array>("StructArray", n, d, make_struct(n, d));
            bench_proxy<map_array>("MapArray", n, d, make_map(n, d));
            bench_proxy<dictionary_encoded_array<std::int32_t>>(
                "DictionaryArray", n, d, make_dictionary(n, d)
            );
            bench_proxy<run_end_encoded_array>("RunEndEncodedArray", n, d, make_run_end(n, d));
            bench_proxy<sparse_union_array>("SparseUnionArray", n, d, make_sparse_union(n, d));
            bench_proxy<dense_union_array>("DenseUnionArray", n, d, make_dense_union(n, d));
        }
        std::fprintf(stderr, "done primitives n=%d\n", n);
    }

    cb::emit_markdown();
    return 0;
}
