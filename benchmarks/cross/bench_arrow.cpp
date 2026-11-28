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
//   run_ends()/values()  array/array_run_end.h (sequential run cursor)
//
// Accessors that are out-of-line or return an owned object (field(), child(),
// indices(), Make*) are resolved once before the loop.

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>
#include <vector>

#include <arrow/api.h>

#include "bench_common_cpp.hpp"

namespace cb = crossbench;

namespace
{

// ---------------------------------------------------------------- builders --

// Reserves `n` slots, then appends either a null or `append(b, i)` per element;
// shared by every builder whose case loop has exactly that shape.
template <class Builder, class AppendFn>
arrow::Status fill_builder(int n, int density, Builder& b,
                           std::shared_ptr<arrow::Array>* out, AppendFn&& append)
{
    ARROW_RETURN_NOT_OK(b.Reserve(n));
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, density))
        {
            ARROW_RETURN_NOT_OK(b.AppendNull());
        }
        else
        {
            ARROW_RETURN_NOT_OK(append(b, i));
        }
    }
    return b.Finish(out);
}

arrow::Status build_int32(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Int32Builder b;
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(static_cast<std::int32_t>(cb::int_value(i)));
    });
}

arrow::Status build_int64(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Int64Builder b;
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(cb::int_value(i));
    });
}

arrow::Status build_float64(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::DoubleBuilder b;
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(static_cast<double>(cb::int_value(i)));
    });
}

arrow::Status build_bool(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::BooleanBuilder b;
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(cb::bool_value(i));
    });
}

arrow::Status build_string(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::StringBuilder b;
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        const std::string v = cb::string_value(i);
        return bld.Append(v);
    });
}

arrow::Status build_large_string(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::LargeStringBuilder b;
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        const std::string v = cb::string_value(i);
        return bld.Append(v);
    });
}

arrow::Status build_binary(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::BinaryBuilder b;
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        const std::string v = cb::string_value(i);
        return bld.Append(
            reinterpret_cast<const std::uint8_t*>(v.data()),
            static_cast<std::int32_t>(v.size())
        );
    });
}

arrow::Status build_fixed_binary(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::FixedSizeBinaryBuilder b(arrow::fixed_size_binary(cb::kFixedBinaryWidth));
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        std::array<std::uint8_t, cb::kFixedBinaryWidth> bytes{};
        for (int j = 0; j < cb::kFixedBinaryWidth; ++j)
        {
            bytes[static_cast<std::size_t>(j)] =
                static_cast<std::uint8_t>((i + j) % cb::kByteModulus);
        }
        return bld.Append(bytes.data());
    });
}

arrow::Status build_date32(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Date32Builder b;
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(static_cast<std::int32_t>(cb::int_value(i)));
    });
}

arrow::Status build_timestamp(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::TimestampBuilder b(arrow::timestamp(arrow::TimeUnit::MICRO), arrow::default_memory_pool());
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(cb::int_value(i));
    });
}

arrow::Status build_decimal32(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Decimal32Builder b(arrow::decimal32(cb::kDecimal32Precision, cb::kDecimalScale));
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(
            arrow::Decimal32(static_cast<std::int32_t>(cb::int_value(i) * cb::kUnscaledFactor))
        );
    });
}

arrow::Status build_decimal64(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Decimal64Builder b(arrow::decimal64(cb::kDecimal64Precision, cb::kDecimalScale));
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(
            arrow::Decimal64(static_cast<std::int64_t>(cb::int_value(i) * cb::kUnscaledFactor))
        );
    });
}

arrow::Status build_decimal128(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::Decimal128Builder b(arrow::decimal128(cb::kDecimal64Precision, cb::kDecimalScale));
    return fill_builder(n, density, b, out, [](auto& bld, int i) {
        return bld.Append(
            arrow::Decimal128(static_cast<std::int64_t>(cb::int_value(i)) * cb::kUnscaledFactor)
        );
    });
}

arrow::Status build_list(int n, int density, std::shared_ptr<arrow::Array>* out)
{
    arrow::ListBuilder b(arrow::default_memory_pool(), std::make_shared<arrow::Int32Builder>());
    auto* values = static_cast<arrow::Int32Builder*>(b.value_builder());
    for (int i = 0; i < n; ++i)
    {
        if (cb::is_null_at(i, density))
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
            if (cb::is_null_at(i, density))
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
    for (int k = 0; k < cb::kDictionaryLen; ++k)
    {
        ARROW_RETURN_NOT_OK(dict_builder.Append(static_cast<std::int32_t>(k)));
    }
    ARROW_RETURN_NOT_OK(dict_builder.Finish(&dict));

    arrow::Int32Builder index_builder;
    ARROW_RETURN_NOT_OK(fill_builder(
        n, density, index_builder, out, [](auto& bld, int i) {
            return bld.Append(static_cast<std::int32_t>(cb::int_value(i)));
        }
    ));
    std::shared_ptr<arrow::Array> indices = *out;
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
        if (cb::is_null_at(i, density))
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
        const bool null = cb::is_null_at(i, density);
        ARROW_RETURN_NOT_OK(null ? a.AppendNull()
                                 : a.Append(static_cast<std::int32_t>(cb::int_value(i))));
        ARROW_RETURN_NOT_OK(null ? b.AppendNull() : b.Append(cb::int_value(i)));
        ARROW_RETURN_NOT_OK(type_ids_builder.Append(static_cast<std::int8_t>(i % cb::kUnionChildCount)));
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
        const bool use_a = (i % cb::kUnionChildCount) == 0;
        ARROW_RETURN_NOT_OK(type_ids_builder.Append(static_cast<std::int8_t>(use_a ? 0 : 1)));
        if (use_a)
        {
            ARROW_RETURN_NOT_OK(offsets_builder.Append(next_a++));
            ARROW_RETURN_NOT_OK(cb::is_null_at(i, density) ? a.AppendNull()
                : a.Append(static_cast<std::int32_t>(cb::int_value(i))));
        }
        else
        {
            ARROW_RETURN_NOT_OK(offsets_builder.Append(next_b++));
            ARROW_RETURN_NOT_OK(cb::is_null_at(i, density) ? b.AppendNull()
                : b.Append(cb::int_value(i)));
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
        if (cb::is_null_at(i, density))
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
    const auto rawAcc = [p, n]() {
        // Narrow signed values: XOR commutes with sign extension, so widen once
        // after the reduction, as the Nim driver does.
        using Acc = std::conditional_t<std::is_integral_v<T> && std::is_signed_v<T>, T, std::int64_t>;
        Acc acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= static_cast<Acc>(p->Value(i));
        }
        cb::keep(static_cast<std::int64_t>(acc));
    };
    const auto checkedAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->IsNull(i) ? 0 : static_cast<std::int64_t>(p->Value(i)));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<T> v = p->IsNull(i) ? std::optional<T>()
                                                     : std::optional<T>(p->Value(i));
            acc ^= static_cast<std::int64_t>(v.value_or(T{}));
        }
        cb::keep(acc);
    };
    cb::run_modes(layout, "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

void bench_bool(int n, int density, const std::shared_ptr<arrow::BooleanArray>& typed)
{
    const auto* p = typed.get();
    const auto rawAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->Value(i) ? 1 : 0);
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->IsNull(i) ? 0 : (p->Value(i) ? 1 : 0));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<bool> v = p->IsNull(i) ? std::optional<bool>()
                                                       : std::optional<bool>(p->Value(i));
            acc ^= static_cast<std::int64_t>(v.value_or(false));
        }
        cb::keep(acc);
    };
    cb::run_modes("BooleanArray", "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

// Zero-copy string_view accessors: GetView is the bare accessor (no null check).
template <class ArrayType>
void bench_view(const char* layout, int n, int density, const std::shared_ptr<ArrayType>& typed)
{
    const auto* p = typed.get();
    const auto rawAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (static_cast<std::int64_t>(p->GetView(i).size()));
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->IsNull(i) ? 0 : static_cast<std::int64_t>(p->GetView(i).size()));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<std::string_view> v = p->IsNull(i)
                                                          ? std::optional<std::string_view>()
                                                          : std::optional<std::string_view>(p->GetView(i));
            acc ^= (v.has_value() ? static_cast<std::int64_t>(v->size()) : 0);
        }
        cb::keep(acc);
    };
    cb::run_modes(layout, "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

void bench_fixed_binary(int n, int density, const std::shared_ptr<arrow::FixedSizeBinaryArray>& typed)
{
    const auto* p = typed.get();
    const auto rawAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (static_cast<std::int64_t>(*p->GetValue(i)));
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->IsNull(i) ? 0 : static_cast<std::int64_t>(*p->GetValue(i)));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<const std::uint8_t*> v = p->IsNull(i)
                                                             ? std::optional<const std::uint8_t*>()
                                                             : std::optional<const std::uint8_t*>(p->GetValue(i));
            acc ^= v ? static_cast<std::int64_t>(**v) : 0;
        }
        cb::keep(acc);
    };
    cb::run_modes("FixedSizeBinaryArray", "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

// The three decimal widths share one read path: the typed arrays differ only
// in the width of `GetValue`'s bytes.
template <class ArrayType, class DecimalType>
void bench_decimal(const char* layout, int n, int density, const std::shared_ptr<ArrayType>& typed)
{
    const auto* p = typed.get();
    const auto rawAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::uint8_t* raw = p->GetValue(i);
            acc ^= (static_cast<std::int64_t>(raw[0]));
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->IsNull(i) ? 0 : static_cast<std::int64_t>(*p->GetValue(i)));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<DecimalType> v =
                p->IsNull(i) ? std::optional<DecimalType>()
                             : std::optional<DecimalType>(DecimalType(p->GetValue(i)));
            acc ^= v ? static_cast<std::int64_t>(v->native_endian_bytes()[0]) : 0;
        }
        cb::keep(acc);
    };
    cb::run_modes(layout, "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

// Lists and maps share one read path: maps are lists over an entries struct.
void bench_list_like(const char* layout, int n, int density, const std::shared_ptr<arrow::ListArray>& typed)
{
    const auto* p = typed.get();
    const auto rawAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= static_cast<std::int64_t>(p->value_offset(i)) +
                   static_cast<std::int64_t>(p->value_length(i));
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= p->IsNull(i) ? 0
                                : static_cast<std::int64_t>(p->value_offset(i)) +
                                      static_cast<std::int64_t>(p->value_length(i));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<std::pair<std::int64_t, std::int64_t>> v =
                p->IsNull(i) ? std::optional<std::pair<std::int64_t, std::int64_t>>()
                             : std::optional<std::pair<std::int64_t, std::int64_t>>(
                                   std::make_pair(static_cast<std::int64_t>(p->value_offset(i)),
                                                  static_cast<std::int64_t>(p->value_length(i)))
                               );
            acc ^= v ? v->first + v->second : 0;
        }
        cb::keep(acc);
    };
    cb::run_modes(layout, "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

void bench_struct(int n, int density, const std::shared_ptr<arrow::StructArray>& typed)
{
    const auto* p = typed.get();
    // field(0) is out-of-line and returns a shared_ptr: hoist it out of the loop.
    const auto field0 = std::static_pointer_cast<arrow::Int32Array>(p->field(0));
    const arrow::Int32Array* f = field0.get();
    const auto rawAcc = [f, n]() {
        std::int32_t acc = 0;  // widened once, as in bench_primitive
        for (int i = 0; i < n; ++i)
        {
            acc ^= f->Value(i);
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, f, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->IsNull(i) ? 0 : f->Value(i));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, f, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<std::int32_t> v = p->IsNull(i) ? std::optional<std::int32_t>()
                                                               : std::optional<std::int32_t>(f->Value(i));
            acc ^= v.value_or(0);
        }
        cb::keep(acc);
    };
    cb::run_modes("StructArray", "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

void bench_dictionary(int n, int density, const std::shared_ptr<arrow::DictionaryArray>& typed)
{
    const auto* p = typed.get();
    // indices() is out-of-line: hoist and keep the raw typed array.
    const auto indices_holder = std::static_pointer_cast<arrow::Int32Array>(p->indices());
    const arrow::Int32Array* idx = indices_holder.get();
    const auto rawAcc = [idx, n]() {
        std::int32_t acc = 0;  // widened once, as in bench_primitive
        for (int i = 0; i < n; ++i)
        {
            acc ^= idx->Value(i);
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, idx, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->IsNull(i) ? 0 : idx->Value(i));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, idx, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<std::int32_t> v = p->IsNull(i) ? std::optional<std::int32_t>()
                                                               : std::optional<std::int32_t>(idx->Value(i));
            acc ^= v.value_or(0);
        }
        cb::keep(acc);
    };
    cb::run_modes("DictionaryArray", "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

void bench_run_end(int n, int density, const std::shared_ptr<arrow::RunEndEncodedArray>& typed)
{
    const auto* p = typed.get();
    const auto run_ends = std::static_pointer_cast<arrow::Int32Array>(p->run_ends());
    const auto* ends = run_ends->raw_values();
    const auto num_runs = run_ends->length();
    const auto start = p->offset();
    const auto* values = p->values().get();
    // Both drivers measure a forward sequential sweep, not n binary searches.
    const auto walk = [ends, num_runs, start, n](auto&& consume) {
        if (n == 0) return;
        std::int64_t run = start == 0 ? 0
            : std::upper_bound(ends, ends + num_runs, start) - ends;
        std::int64_t end = ends[run];
        for (int i = 0; i < n; ++i)
        {
            const auto logical = start + i;
            while (run < num_runs - 1 && end <= logical)
            {
                end = ends[++run];
            }
            consume(run);
        }
    };
    const auto rawAcc = [walk]() {
        std::int64_t acc = 0;
        walk([&acc](std::int64_t run) { acc ^= run; });
        cb::keep(acc);
    };
    const auto checkedAcc = [walk, values]() {
        std::int64_t acc = 0;
        walk([&acc, values](std::int64_t run) {
            acc ^= values->IsNull(run) ? 0 : run;
        });
        cb::keep(acc);
    };
    const auto optionalAcc = [walk, values]() {
        std::int64_t acc = 0;
        walk([&acc, values](std::int64_t run) {
            const std::optional<std::int64_t> v = values->IsNull(run)
                ? std::optional<std::int64_t>() : std::optional<std::int64_t>(run);
            acc ^= v.value_or(0);
        });
        cb::keep(acc);
    };
    cb::run_modes("RunEndEncodedArray", "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

void bench_sparse_union(int n, int density, const std::shared_ptr<arrow::SparseUnionArray>& typed)
{
    const auto* p = typed.get();
    // child(k) is out-of-line and returns a shared_ptr: hoist both children.
    const auto child0 = std::static_pointer_cast<arrow::Int32Array>(p->field(0));
    const auto child1 = std::static_pointer_cast<arrow::Int64Array>(p->field(1));
    const arrow::Int32Array* c0 = child0.get();
    const arrow::Int64Array* c1 = child1.get();
    const auto rawAcc = [p, c0, c1, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->type_code(i) == 0 ? c0->Value(i) : c1->Value(i));
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, c0, c1, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            acc ^= (p->IsNull(i) ? 0 : (p->type_code(i) == 0 ? c0->Value(i) : c1->Value(i)));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, c0, c1, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::optional<std::int64_t> v = p->IsNull(i)
                ? std::optional<std::int64_t>()
                : std::optional<std::int64_t>(
                    p->type_code(i) == 0 ? c0->Value(i) : c1->Value(i));
            acc ^= v.value_or(0);
        }
        cb::keep(acc);
    };
    cb::run_modes("SparseUnionArray", "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

void bench_dense_union(int n, int density, const std::shared_ptr<arrow::DenseUnionArray>& typed)
{
    const auto* p = typed.get();
    const auto child0 = std::static_pointer_cast<arrow::Int32Array>(p->field(0));
    const auto child1 = std::static_pointer_cast<arrow::Int64Array>(p->field(1));
    const arrow::Int32Array* c0 = child0.get();
    const arrow::Int64Array* c1 = child1.get();
    const auto rawAcc = [p, c0, c1, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::int8_t code = p->type_code(i);
            const std::int32_t off = p->value_offset(i);
            acc ^= (code == 0 ? c0->Value(off) : c1->Value(off));
        }
        cb::keep(acc);
    };
    const auto checkedAcc = [p, c0, c1, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::int8_t code = p->type_code(i);
            const std::int32_t off = p->value_offset(i);
            acc ^= (p->IsNull(i) ? 0 : (code == 0 ? c0->Value(off) : c1->Value(off)));
        }
        cb::keep(acc);
    };
    const auto optionalAcc = [p, c0, c1, n]() {
        std::int64_t acc = 0;
        for (int i = 0; i < n; ++i)
        {
            const std::int8_t code = p->type_code(i);
            const std::int32_t off = p->value_offset(i);
            const std::optional<std::int64_t> v = p->IsNull(i)
                ? std::optional<std::int64_t>()
                : std::optional<std::int64_t>(code == 0 ? c0->Value(off) : c1->Value(off));
            acc ^= v.value_or(0);
        }
        cb::keep(acc);
    };
    cb::run_modes("DenseUnionArray", "arrow", n, density, rawAcc, checkedAcc, optionalAcc);
}

// ---------------------------------------------------------------- driver ----

using Measure = void (*)(const char* layout, int n, int density,
                         const std::shared_ptr<arrow::Array>&);

struct Entry
{
    const char* layout;
    arrow::Status (*build)(int, int, std::shared_ptr<arrow::Array>*);
    Measure measure;
};

int verify_mode3()
{
    // A quarter of the shared spec at half density: exactly half must be null.
    // Prints one line per element so the three drivers can be diffed
    // byte-for-byte.
    std::shared_ptr<arrow::Array> arr;
    if (!build_int32(cb::kVerifyCount, cb::kVerifyDensity, &arr).ok())
    {
        return 1;
    }
    const auto* p = static_cast<const arrow::Int32Array*>(arr.get());
    int nulls = 0;
    for (int i = 0; i < cb::kVerifyCount; ++i)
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
    return nulls == cb::kVerifyCount * cb::kVerifyDensity / cb::kDensityModulus ? 0 : 1;
}

}  // namespace

int main(int argc, char** argv)
{
    const cb::Options opts = cb::parse_options(argc, argv);
    if (opts.verify)
    {
        return verify_mode3();
    }

    const std::vector<Entry> entries{
        {"Int32Array", build_int32,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_primitive<std::int32_t>(l, n, d, std::static_pointer_cast<arrow::Int32Array>(a));
         }},
        {"Int64Array", build_int64,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_primitive<std::int64_t>(l, n, d, std::static_pointer_cast<arrow::Int64Array>(a));
         }},
        {"Float64Array", build_float64,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_primitive<double>(l, n, d, std::static_pointer_cast<arrow::DoubleArray>(a));
         }},
        {"BooleanArray", build_bool,
         [](const char*, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_bool(n, d, std::static_pointer_cast<arrow::BooleanArray>(a));
         }},
        {"StringArray", build_string,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_view(l, n, d, std::static_pointer_cast<arrow::StringArray>(a));
         }},
        {"LargeStringArray", build_large_string,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_view(l, n, d, std::static_pointer_cast<arrow::LargeStringArray>(a));
         }},
        {"BinaryArray", build_binary,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_view(l, n, d, std::static_pointer_cast<arrow::BinaryArray>(a));
         }},
        {"FixedSizeBinaryArray", build_fixed_binary,
         [](const char*, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_fixed_binary(n, d, std::static_pointer_cast<arrow::FixedSizeBinaryArray>(a));
         }},
        {"Date32Array", build_date32,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_primitive<std::int32_t>(l, n, d, std::static_pointer_cast<arrow::Date32Array>(a));
         }},
        {"TimestampArray", build_timestamp,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_primitive<std::int64_t>(l, n, d, std::static_pointer_cast<arrow::TimestampArray>(a));
         }},
        {"Decimal32Array", build_decimal32,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_decimal<arrow::Decimal32Array, arrow::Decimal32>(
                 l, n, d, std::static_pointer_cast<arrow::Decimal32Array>(a));
         }},
        {"Decimal64Array", build_decimal64,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_decimal<arrow::Decimal64Array, arrow::Decimal64>(
                 l, n, d, std::static_pointer_cast<arrow::Decimal64Array>(a));
         }},
        {"Decimal128Array", build_decimal128,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_decimal<arrow::Decimal128Array, arrow::Decimal128>(
                 l, n, d, std::static_pointer_cast<arrow::Decimal128Array>(a));
         }},
        {"ListArray", build_list,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_list_like(l, n, d, std::static_pointer_cast<arrow::ListArray>(a));
         }},
        {"StructArray", build_struct,
         [](const char*, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_struct(n, d, std::static_pointer_cast<arrow::StructArray>(a));
         }},
        {"MapArray", build_map,
         [](const char* l, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_list_like(l, n, d, std::static_pointer_cast<arrow::ListArray>(a));
         }},
        {"DictionaryArray", build_dictionary,
         [](const char*, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_dictionary(n, d, std::static_pointer_cast<arrow::DictionaryArray>(a));
         }},
        {"RunEndEncodedArray", build_run_end,
         [](const char*, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_run_end(n, d, std::static_pointer_cast<arrow::RunEndEncodedArray>(a));
         }},
        {"SparseUnionArray", build_sparse_union,
         [](const char*, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_sparse_union(n, d, std::static_pointer_cast<arrow::SparseUnionArray>(a));
         }},
        {"DenseUnionArray", build_dense_union,
         [](const char*, int n, int d, const std::shared_ptr<arrow::Array>& a) {
             bench_dense_union(n, d, std::static_pointer_cast<arrow::DenseUnionArray>(a));
         }},
    };

    for (const auto& e : entries)
    {
        for (int n : cb::run_sizes(opts))
        {
            for (int d : cb::kDensities)
            {
                std::shared_ptr<arrow::Array> arr;
                const arrow::Status st = e.build(n, d, &arr);
                if (!st.ok())
                {
                    std::fprintf(stderr, "%s n=%d d=%d: %s\n", e.layout, n, d, st.ToString().c_str());
                    return 1;
                }
                e.measure(e.layout, n, d, arr);
            }
        }
        std::fprintf(stderr, "done %s\n", e.layout);
    }

    cb::emit_markdown();
    return 0;
}
