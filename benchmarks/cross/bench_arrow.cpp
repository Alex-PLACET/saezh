// Read-only element-access benchmark for Apache Arrow C++.
//
// Every case builds its own array from the shared value/null spec in
// bench_common_cpp.hpp, then measures three read modes over it. Construction is
// outside the timed region; only reads are timed.
//
// Modes:
//   1 raw       -- value accessor only, no validity read
//   2 checked   -- IsNull(i) ? default : value(i)
//   3 optional  -- std::optional<T>(IsNull(i) ? nothing : value(i))
//
// Accessor provenance (verified in cpp/src/arrow/array/):
//   Value()/GetView()   array/array_primitive.h, array/array_binary.h
//   IsNull()/IsValid()  array/array_base.h:59  (inline, branches on the bitmap)
//   value_offset()      array/array_nested.h:101
//   GetValueIndices()   array/array_dict.h
//   type_code()/value_offset()  array/array_nested.h:753
//   ree_util span       util/ree_util.h:248
//
// Accessors that are out-of-line or return an owned object (field(), child(),
// indices(), Make*) are resolved once before the loop.

#include <array>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include <arrow/api.h>
#include <arrow/util/ree_util.h>

#include "bench_common_cpp.hpp"

namespace cb = crossbench;

namespace
{

int kSizes[] = {100, 1000, 10000, 100000};
constexpr int kDensities[] = {0, 10, 50, 90};

// ---------------------------------------------------------------- builders --

arrow::Status build_int32(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Int32Builder b;
    ARROW_RETURN_NOT_OK(b.Reserve(n));
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(b.Append(static_cast<std::int32_t>(cb::int_value(i))));
        }
    }
    return b.Finish(out);
}

arrow::Status build_int64(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Int64Builder b;
    ARROW_RETURN_NOT_OK(b.Reserve(n));
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(b.Append(cb::int_value(i)));
        }
    }
    return b.Finish(out);
}

arrow::Status build_float64(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::DoubleBuilder b;
    ARROW_RETURN_NOT_OK(b.Reserve(n));
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(b.Append(static_cast<double>(cb::int_value(i))));
        }
    }
    return b.Finish(out);
}

arrow::Status build_bool(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::BooleanBuilder b;
    ARROW_RETURN_NOT_OK(b.Reserve(n));
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(b.Append(cb::bool_value(i)));
        }
    }
    return b.Finish(out);
}

arrow::Status build_string(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::StringBuilder b;
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            const std::string v = cb::string_value(i);
            ARROW_RETURN_NOT_OK(b.Append(v));
        }
    }
    return b.Finish(out);
}

arrow::Status build_large_string(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::LargeStringBuilder b;
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            const std::string v = cb::string_value(i);
            ARROW_RETURN_NOT_OK(b.Append(v));
        }
    }
    return b.Finish(out);
}

arrow::Status build_binary(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::BinaryBuilder b;
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            const std::string v = cb::string_value(i);
            ARROW_RETURN_NOT_OK(b.Append(
                reinterpret_cast<const std::uint8_t*>(v.data()),
                static_cast<std::int32_t>(v.size())
            ));
        }
    }
    return b.Finish(out);
}

arrow::Status build_fixed_binary(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    constexpr int kByteWidth = 8;
    arrow::FixedSizeBinaryBuilder b(arrow::fixed_size_binary(kByteWidth));
    std::array<std::uint8_t, kByteWidth> bytes{};
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            for (int j = 0; j < kByteWidth; ++j)
            {
                bytes[static_cast<std::size_t>(j)] = static_cast<std::uint8_t>((i + j) % 256);
            }
            ARROW_RETURN_NOT_OK(b.Append(bytes.data()));
        }
    }
    return b.Finish(out);
}

arrow::Status build_date32(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Date32Builder b;
    ARROW_RETURN_NOT_OK(b.Reserve(n));
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(b.Append(static_cast<std::int32_t>(cb::int_value(i))));
        }
    }
    return b.Finish(out);
}

arrow::Status build_timestamp(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::TimestampBuilder b(arrow::timestamp(arrow::TimeUnit::MICRO), arrow::default_memory_pool());
    ARROW_RETURN_NOT_OK(b.Reserve(n));
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(b.Append(cb::int_value(i)));
        }
    }
    return b.Finish(out);
}

arrow::Status build_decimal128(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Decimal128Builder b(arrow::decimal128(18, 2));
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(
                b.Append(arrow::Decimal128(static_cast<std::int64_t>(cb::int_value(i)) * 100))
            );
        }
    }
    return b.Finish(out);
}

arrow::Status build_list(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::ListBuilder b(arrow::default_memory_pool(), std::make_shared<arrow::Int32Builder>());
    auto* values = static_cast<arrow::Int32Builder*>(b.value_builder());
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(b.Append());
            ARROW_RETURN_NOT_OK(values->Append(static_cast<std::int32_t>(cb::int_value(i))));
            ARROW_RETURN_NOT_OK(values->Append(static_cast<std::int32_t>(cb::int_value(i) + 1)));
        }
    }
    return b.Finish(out);
}

arrow::Status build_struct(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Int32Builder field_builder;
    std::shared_ptr<arrow::Array> field_array;
    ARROW_RETURN_NOT_OK(field_builder.Reserve(n));
    for (int i = 0; i < n; ++i)
    {
        ARROW_RETURN_NOT_OK(field_builder.Append(static_cast<std::int32_t>(cb::int_value(i))));
    }
    ARROW_RETURN_NOT_OK(field_builder.Finish(&field_array));

    std::shared_ptr<arrow::Buffer> validity;
    std::int64_t null_count = 0;
    if (density > 0)
    {
        ARROW_ASSIGN_OR_RAISE(validity, arrow::AllocateEmptyBitmap(n));
        auto* bits = validity->mutable_data();
        for (int i = 0; i < n; ++i)
        {
            if (cb::is_null_at(i, n, density))
            {
                ++null_count;
            }
            else
            {
                arrow::bit_util::SetBit(bits, i);
            }
        }
    }
    std::vector<std::shared_ptr<arrow::Array>> children{field_array};
    std::vector<std::string> names{"f0"};
    ARROW_ASSIGN_OR_RAISE(*out, arrow::StructArray::Make(children, names, validity, null_count));
    return arrow::Status::OK();
}

arrow::Status build_dictionary(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Int32Builder dict_builder;
    std::shared_ptr<arrow::Array> dict;
    for (int k = 0; k < 64; ++k)
    {
        ARROW_RETURN_NOT_OK(dict_builder.Append(static_cast<std::int32_t>(k)));
    }
    ARROW_RETURN_NOT_OK(dict_builder.Finish(&dict));

    arrow::Int32Builder index_builder;
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(index_builder.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(index_builder.Append(static_cast<std::int32_t>(cb::int_value(i))));
        }
    }
    std::shared_ptr<arrow::Array> indices;
    ARROW_RETURN_NOT_OK(index_builder.Finish(&indices));
    ARROW_ASSIGN_OR_RAISE(
        *out,
        arrow::DictionaryArray::FromArrays(arrow::dictionary(arrow::int32(), arrow::int32()), indices, dict)
    );
    return arrow::Status::OK();
}

arrow::Status build_run_end(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    // One run per element: the read path must walk the run structure, and the
    // logical shape matches the other layouts.
    arrow::Int32Builder run_ends_builder;
    arrow::Int32Builder values_builder;
    for (int i = 0; i < n; ++i)
    {
        ARROW_RETURN_NOT_OK(run_ends_builder.Append(static_cast<std::int32_t>(i + 1)));
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(values_builder.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(values_builder.Append(static_cast<std::int32_t>(cb::int_value(i))));
        }
    }
    std::shared_ptr<arrow::Array> run_ends;
    std::shared_ptr<arrow::Array> values;
    ARROW_RETURN_NOT_OK(run_ends_builder.Finish(&run_ends));
    ARROW_RETURN_NOT_OK(values_builder.Finish(&values));
    ARROW_ASSIGN_OR_RAISE(*out, arrow::RunEndEncodedArray::Make(n, run_ends, values));
    return arrow::Status::OK();
}

arrow::Status build_sparse_union(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Int32Builder a;
    arrow::Int64Builder b;
    arrow::Int8Builder type_ids_builder;
    for (int i = 0; i < n; ++i)
    {
        ARROW_RETURN_NOT_OK(a.Append(static_cast<std::int32_t>(cb::int_value(i))));
        ARROW_RETURN_NOT_OK(b.Append(cb::int_value(i)));
        ARROW_RETURN_NOT_OK(type_ids_builder.Append(static_cast<std::int8_t>(i % 2)));
    }
    std::shared_ptr<arrow::Array> child_a;
    std::shared_ptr<arrow::Array> child_b;
    std::shared_ptr<arrow::Array> type_ids;
    ARROW_RETURN_NOT_OK(a.Finish(&child_a));
    ARROW_RETURN_NOT_OK(b.Finish(&child_b));
    ARROW_RETURN_NOT_OK(type_ids_builder.Finish(&type_ids));
    ARROW_ASSIGN_OR_RAISE(
        *out,
        arrow::SparseUnionArray::Make(*type_ids, {child_a, child_b}, {0, 1})
    );
    return arrow::Status::OK();
}

arrow::Status build_dense_union(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Int32Builder a;
    arrow::Int64Builder b;
    arrow::Int8Builder type_ids_builder;
    arrow::Int32Builder offsets_builder;
    int next_a = 0;
    int next_b = 0;
    for (int i = 0; i < n; ++i)
    {
        const bool use_a = (i % 2) == 0;
        ARROW_RETURN_NOT_OK(type_ids_builder.Append(static_cast<std::int8_t>(use_a ? 0 : 1)));
        if (use_a)
        {
            ARROW_RETURN_NOT_OK(offsets_builder.Append(next_a++));
            ARROW_RETURN_NOT_OK(a.Append(static_cast<std::int32_t>(cb::int_value(i))));
        }
        else
        {
            ARROW_RETURN_NOT_OK(offsets_builder.Append(next_b++));
            ARROW_RETURN_NOT_OK(b.Append(cb::int_value(i)));
        }
    }
    std::shared_ptr<arrow::Array> child_a;
    std::shared_ptr<arrow::Array> child_b;
    std::shared_ptr<arrow::Array> type_ids;
    std::shared_ptr<arrow::Array> offsets;
    ARROW_RETURN_NOT_OK(a.Finish(&child_a));
    ARROW_RETURN_NOT_OK(b.Finish(&child_b));
    ARROW_RETURN_NOT_OK(type_ids_builder.Finish(&type_ids));
    ARROW_RETURN_NOT_OK(offsets_builder.Finish(&offsets));
    ARROW_ASSIGN_OR_RAISE(
        *out,
        arrow::DenseUnionArray::Make(*type_ids, *offsets, {child_a, child_b}, {0, 1})
    );
    return arrow::Status::OK();
}

arrow::Status build_map(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    auto key_builder = std::make_shared<arrow::Int32Builder>();
    auto item_builder = std::make_shared<arrow::Int32Builder>();
    arrow::MapBuilder b(arrow::default_memory_pool(), key_builder, item_builder);
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, n, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(b.Append());
            ARROW_RETURN_NOT_OK(key_builder->Append(static_cast<std::int32_t>(cb::int_value(i))));
            ARROW_RETURN_NOT_OK(item_builder->Append(static_cast<std::int32_t>(cb::int_value(i) + 1)));
        }
    }
    return b.Finish(out);
}

// --------------------------------------------------------------- measuring --

// Numeric-ish arrays: Value(i) is the raw accessor for every fixed-width type.
template <class T, class ArrayType>
void bench_primitive(const char* layout, int n, int density, const std::shared_ptr<ArrayType>& typed)
{
    const ArrayType* p = typed.get();
    cb::run_case(
        layout, "raw", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (static_cast<std::int64_t>(p->Value(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "checked", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->IsNull(i) ? 0 : static_cast<std::int64_t>(p->Value(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "optional", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<T> v = p->IsNull(i) ? std::optional<T>()
                                                         : std::optional<T>(p->Value(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_bool(int n, int density, const std::shared_ptr<arrow::BooleanArray>& typed)
{
    const auto* p = typed.get();
    cb::run_case(
        "BooleanArray", "raw", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->Value(i) ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "BooleanArray", "checked", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->IsNull(i) ? 0 : (p->Value(i) ? 1 : 0));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "BooleanArray", "optional", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<bool> v = p->IsNull(i) ? std::optional<bool>()
                                                           : std::optional<bool>(p->Value(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

// Zero-copy string_view accessors: GetView is the bare accessor (no null check).
template <class ArrayType>
void bench_view(const char* layout, int n, int density, const std::shared_ptr<ArrayType>& typed)
{
    const auto* p = typed.get();
    cb::run_case(
        layout, "raw", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (static_cast<std::int64_t>(p->GetView(i).size()));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "checked", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->IsNull(i) ? 0 : static_cast<std::int64_t>(p->GetView(i).size()));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        layout, "optional", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<std::string_view> v = p->IsNull(i)
                                                              ? std::optional<std::string_view>()
                                                              : std::optional<std::string_view>(p->GetView(i));
                acc ^= (v.has_value() ? static_cast<std::int64_t>(v->size()) : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_fixed_binary(int n, int density, const std::shared_ptr<arrow::FixedSizeBinaryArray>& typed)
{
    const auto* p = typed.get();
    cb::run_case(
        "FixedSizeBinaryArray", "raw", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::uint8_t* bytes = p->GetValue(i);
                acc ^= (static_cast<std::int64_t>(*bytes));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "FixedSizeBinaryArray", "checked", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->IsNull(i) ? 0 : static_cast<std::int64_t>(*p->GetValue(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "FixedSizeBinaryArray", "optional", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<const std::uint8_t*> v = p->IsNull(i)
                                                                 ? std::optional<const std::uint8_t*>()
                                                                 : std::optional<const std::uint8_t*>(p->GetValue(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_decimal128(int n, int density, const std::shared_ptr<arrow::Decimal128Array>& typed)
{
    const auto* p = typed.get();
    cb::run_case(
        "Decimal128Array", "raw", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::uint8_t* raw = p->GetValue(i);
                acc ^= (static_cast<std::int64_t>(raw[0]));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "Decimal128Array", "checked", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->IsNull(i) ? 0 : static_cast<std::int64_t>(*p->GetValue(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "Decimal128Array", "optional", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<arrow::Decimal128> v =
                    p->IsNull(i) ? std::optional<arrow::Decimal128>()
                                 : std::optional<arrow::Decimal128>(arrow::Decimal128(p->GetValue(i)));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_list(int n, int density, const std::shared_ptr<arrow::ListArray>& typed)
{
    const auto* p = typed.get();
    cb::run_case(
        "ListArray", "raw", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                cb::keep(static_cast<std::int64_t>(p->value_offset(i)) +
                         static_cast<std::int64_t>(p->value_length(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "ListArray", "checked", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                cb::keep(p->IsNull(i) ? 0
                                      : static_cast<std::int64_t>(p->value_offset(i)) +
                                            static_cast<std::int64_t>(p->value_length(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "ListArray", "optional", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<std::pair<std::int64_t, std::int64_t>> v =
                    p->IsNull(i) ? std::optional<std::pair<std::int64_t, std::int64_t>>()
                                 : std::optional<std::pair<std::int64_t, std::int64_t>>(
                                       std::make_pair(static_cast<std::int64_t>(p->value_offset(i)),
                                                      static_cast<std::int64_t>(p->value_length(i)))
                                   );
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_map(int n, int density, const std::shared_ptr<arrow::MapArray>& typed)
{
    const auto* p = typed.get();
    cb::run_case(
        "MapArray", "raw", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                cb::keep(static_cast<std::int64_t>(p->value_offset(i)) +
                         static_cast<std::int64_t>(p->value_length(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "MapArray", "checked", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                cb::keep(p->IsNull(i) ? 0
                                      : static_cast<std::int64_t>(p->value_offset(i)) +
                                            static_cast<std::int64_t>(p->value_length(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "MapArray", "optional", "arrow", n, density,
        [p, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<std::pair<std::int64_t, std::int64_t>> v =
                    p->IsNull(i) ? std::optional<std::pair<std::int64_t, std::int64_t>>()
                                 : std::optional<std::pair<std::int64_t, std::int64_t>>(
                                       std::make_pair(static_cast<std::int64_t>(p->value_offset(i)),
                                                      static_cast<std::int64_t>(p->value_length(i)))
                                   );
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_struct(int n, int density, const std::shared_ptr<arrow::StructArray>& typed)
{
    const auto* p = typed.get();
    // field(0) is out-of-line and returns a shared_ptr: hoist it out of the loop.
    const auto field0 = std::static_pointer_cast<arrow::Int32Array>(p->field(0));
    const arrow::Int32Array* f = field0.get();
    cb::run_case(
        "StructArray", "raw", "arrow", n, density,
        [f, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (f->Value(i));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "StructArray", "checked", "arrow", n, density,
        [p, f, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->IsNull(i) ? 0 : f->Value(i));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "StructArray", "optional", "arrow", n, density,
        [p, f, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<std::int32_t> v = p->IsNull(i) ? std::optional<std::int32_t>()
                                                                   : std::optional<std::int32_t>(f->Value(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_dictionary(int n, int density, const std::shared_ptr<arrow::DictionaryArray>& typed)
{
    const auto* p = typed.get();
    // indices() is out-of-line: hoist and keep the raw typed array.
    const auto indices_holder = std::static_pointer_cast<arrow::Int32Array>(p->indices());
    const arrow::Int32Array* idx = indices_holder.get();
    cb::run_case(
        "DictionaryArray", "raw", "arrow", n, density,
        [idx, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (idx->Value(i));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "DictionaryArray", "checked", "arrow", n, density,
        [p, idx, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->IsNull(i) ? 0 : idx->Value(i));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "DictionaryArray", "optional", "arrow", n, density,
        [p, idx, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::optional<std::int32_t> v = p->IsNull(i) ? std::optional<std::int32_t>()
                                                                   : std::optional<std::int32_t>(idx->Value(i));
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_run_end(int n, int density, const std::shared_ptr<arrow::RunEndEncodedArray>& typed)
{
    const auto* p = typed.get();
    // RunEndEncodedArray has no per-index accessor: the public read path is the
    // run-end span iterator. Build the span once, then position an iterator per
    // index (that is what reading one logical element costs).
    const arrow::ArraySpan ree_span{*p->data()};
    const arrow::ree_util::RunEndEncodedArraySpan<std::int32_t> span(ree_span);
    cb::run_case(
        "RunEndEncodedArray", "raw", "arrow", n, density,
        [&span, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                auto it = span.iterator(i);
                acc ^= (it.index_into_array());
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "RunEndEncodedArray", "checked", "arrow", n, density,
        [p, &span, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                auto it = span.iterator(i);
                acc ^= (p->IsNull(i) ? 0 : it.index_into_array());
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "RunEndEncodedArray", "optional", "arrow", n, density,
        [p, &span, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                auto it = span.iterator(i);
                const std::optional<std::int64_t> v = p->IsNull(i) ? std::optional<std::int64_t>()
                                                                   : std::optional<std::int64_t>(it.index_into_array());
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_sparse_union(int n, int density, const std::shared_ptr<arrow::SparseUnionArray>& typed)
{
    const auto* p = typed.get();
    // child(k) is out-of-line and returns a shared_ptr: hoist both children.
    const auto child0 = std::static_pointer_cast<arrow::Int32Array>(p->field(0));
    const auto child1 = std::static_pointer_cast<arrow::Int64Array>(p->field(1));
    const arrow::Int32Array* c0 = child0.get();
    const arrow::Int64Array* c1 = child1.get();
    cb::run_case(
        "SparseUnionArray", "raw", "arrow", n, density,
        [p, c0, c1, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->type_code(i) == 0 ? c0->Value(i) : c1->Value(i));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "SparseUnionArray", "checked", "arrow", n, density,
        [p, c0, c1, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                acc ^= (p->IsNull(i) ? 0 : (p->type_code(i) == 0 ? c0->Value(i) : c1->Value(i)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "SparseUnionArray", "optional", "arrow", n, density,
        [p, c0, c1, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::int64_t raw = p->type_code(i) == 0 ? c0->Value(i) : c1->Value(i);
                const std::optional<std::int64_t> v = p->IsNull(i) ? std::optional<std::int64_t>()
                                                                   : std::optional<std::int64_t>(raw);
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

void bench_dense_union(int n, int density, const std::shared_ptr<arrow::DenseUnionArray>& typed)
{
    const auto* p = typed.get();
    const auto child0 = std::static_pointer_cast<arrow::Int32Array>(p->field(0));
    const auto child1 = std::static_pointer_cast<arrow::Int64Array>(p->field(1));
    const arrow::Int32Array* c0 = child0.get();
    const arrow::Int64Array* c1 = child1.get();
    cb::run_case(
        "DenseUnionArray", "raw", "arrow", n, density,
        [p, c0, c1, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::int8_t code = p->type_code(i);
                const std::int32_t off = p->value_offset(i);
                acc ^= (code == 0 ? c0->Value(off) : c1->Value(off));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "DenseUnionArray", "checked", "arrow", n, density,
        [p, c0, c1, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::int8_t code = p->type_code(i);
                const std::int32_t off = p->value_offset(i);
                acc ^= (p->IsNull(i) ? 0 : (code == 0 ? c0->Value(off) : c1->Value(off)));
            }
            cb::keep(acc);
        }
    );
    cb::run_case(
        "DenseUnionArray", "optional", "arrow", n, density,
        [p, c0, c1, n]()
        {
            std::int64_t acc = 0;
            for (int i = 0; i < n; ++i)
            {
                const std::int8_t code = p->type_code(i);
                const std::int32_t off = p->value_offset(i);
                const std::int64_t raw = code == 0 ? c0->Value(off) : c1->Value(off);
                const std::optional<std::int64_t> v = p->IsNull(i) ? std::optional<std::int64_t>()
                                                                   : std::optional<std::int64_t>(raw);
                acc ^= (v.has_value() ? 1 : 0);
            }
            cb::keep(acc);
        }
    );
}

// ---------------------------------------------------------------- driver ----

struct Case
{
    const char* layout;
    arrow::Status (*build)(int, int, std::shared_ptr<arrow::Array>*);
    void (*measure_dynamic)(int, int, const std::shared_ptr<arrow::Array>&);
};

int verify_mode3()
{
    // 16 elements at 50 % density: exactly 8 must be null. Prints one line per
    // element so the three drivers can be diffed byte-for-byte.
    constexpr int kN = 16;
    constexpr int kDensity = 50;
    std::shared_ptr<arrow::Array> arr;
    if (!build_int32(kN, kDensity, &arr).ok())
    {
        return 1;
    }
    const auto* p = static_cast<const arrow::Int32Array*>(arr.get());
    int nulls = 0;
    for (int i = 0; i < kN; ++i)
    {
        const std::optional<std::int32_t> v = p->IsNull(i) ? std::optional<std::int32_t>()
                                                           : std::optional<std::int32_t>(p->Value(i));
        if (!v.has_value())
        {
            ++nulls;
            std::printf("null\n");
        }
        else
        {
            std::printf("%d\n", *v);
        }
    }
    std::fprintf(stderr, "nulls=%d\n", nulls);
    return nulls == 8 ? 0 : 1;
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
            return verify_mode3();
        }

    }

    struct Entry
    {
        const char* layout;
        arrow::Status (*build)(int, int, std::shared_ptr<arrow::Array>*);
        bool done = false;
    };
    std::vector<Entry> entries{
        {"Int32Array", build_int32},
        {"Int64Array", build_int64},
        {"Float64Array", build_float64},
        {"BooleanArray", build_bool},
        {"StringArray", build_string},
        {"LargeStringArray", build_large_string},
        {"BinaryArray", build_binary},
        {"FixedSizeBinaryArray", build_fixed_binary},
        {"Date32Array", build_date32},
        {"TimestampArray", build_timestamp},
        {"Decimal128Array", build_decimal128},
        {"ListArray", build_list},
        {"StructArray", build_struct},
        {"MapArray", build_map},
        {"DictionaryArray", build_dictionary},
        {"RunEndEncodedArray", build_run_end},
        {"SparseUnionArray", build_sparse_union},
        {"DenseUnionArray", build_dense_union},
    };

    for (const auto& e : entries)
    {
        for (int n : kSizes)
        {
            if (n < 0) continue;
            for (int d : kDensities)
            {
                std::shared_ptr<arrow::Array> arr;
                const arrow::Status st = e.build(n, d, &arr);
                if (!st.ok())
                {
                    std::fprintf(stderr, "%s n=%d d=%d: %s\n", e.layout, n, d, st.ToString().c_str());
                    return 1;
                }
                const std::string layout = e.layout;
                if (layout == "Int32Array")
                {
                    bench_primitive<std::int32_t>(
                        e.layout, n, d, std::static_pointer_cast<arrow::Int32Array>(arr)
                    );
                }
                else if (layout == "Int64Array")
                {
                    bench_primitive<std::int64_t>(
                        e.layout, n, d, std::static_pointer_cast<arrow::Int64Array>(arr)
                    );
                }
                else if (layout == "Float64Array")
                {
                    bench_primitive<double>(
                        e.layout, n, d, std::static_pointer_cast<arrow::DoubleArray>(arr)
                    );
                }
                else if (layout == "BooleanArray")
                {
                    bench_bool(n, d, std::static_pointer_cast<arrow::BooleanArray>(arr));
                }
                else if (layout == "StringArray")
                {
                    bench_view(e.layout, n, d, std::static_pointer_cast<arrow::StringArray>(arr));
                }
                else if (layout == "LargeStringArray")
                {
                    bench_view(e.layout, n, d, std::static_pointer_cast<arrow::LargeStringArray>(arr));
                }
                else if (layout == "BinaryArray")
                {
                    bench_view(e.layout, n, d, std::static_pointer_cast<arrow::BinaryArray>(arr));
                }
                else if (layout == "FixedSizeBinaryArray")
                {
                    bench_fixed_binary(n, d, std::static_pointer_cast<arrow::FixedSizeBinaryArray>(arr));
                }
                else if (layout == "Date32Array")
                {
                    bench_primitive<std::int32_t>(
                        e.layout, n, d, std::static_pointer_cast<arrow::Date32Array>(arr)
                    );
                }
                else if (layout == "TimestampArray")
                {
                    bench_primitive<std::int64_t>(
                        e.layout, n, d, std::static_pointer_cast<arrow::TimestampArray>(arr)
                    );
                }
                else if (layout == "Decimal128Array")
                {
                    bench_decimal128(n, d, std::static_pointer_cast<arrow::Decimal128Array>(arr));
                }
                else if (layout == "ListArray")
                {
                    bench_list(n, d, std::static_pointer_cast<arrow::ListArray>(arr));
                }
                else if (layout == "StructArray")
                {
                    bench_struct(n, d, std::static_pointer_cast<arrow::StructArray>(arr));
                }
                else if (layout == "MapArray")
                {
                    bench_map(n, d, std::static_pointer_cast<arrow::MapArray>(arr));
                }
                else if (layout == "DictionaryArray")
                {
                    bench_dictionary(n, d, std::static_pointer_cast<arrow::DictionaryArray>(arr));
                }
                else if (layout == "RunEndEncodedArray")
                {
                    bench_run_end(n, d, std::static_pointer_cast<arrow::RunEndEncodedArray>(arr));
                }
                else if (layout == "SparseUnionArray")
                {
                    bench_sparse_union(n, d, std::static_pointer_cast<arrow::SparseUnionArray>(arr));
                }
                else if (layout == "DenseUnionArray")
                {
                    bench_dense_union(n, d, std::static_pointer_cast<arrow::DenseUnionArray>(arr));
                }
            }
        }
        std::fprintf(stderr, "done %s\n", e.layout);
    }

    cb::emit_markdown();
    return 0;
}
