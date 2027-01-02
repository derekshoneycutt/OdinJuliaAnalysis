const BINARY_VERSION = 1
const BINARY_STRING_REFERENCE = 0x80000000

"""Bounded reader for one native binary response and its active file frame."""
mutable struct BinaryReader
    data::Vector{UInt8}
    position::Int
    limit::Int
    strings::Vector{String}
end

"""Reject a truncated or oversized binary field before reading or allocating."""
function binary_require(reader::BinaryReader, bytes::Integer)
    bytes >= 0 && bytes <= reader.limit - reader.position + 1 ||
        throw(ArgumentError("truncated Odin binary analysis field"))
end

"""Read one byte from the active frame."""
function binary_read_byte(reader::BinaryReader)
    binary_require(reader, 1)
    value = reader.data[reader.position]
    reader.position += 1
    return value
end

"""Read an unsigned 32-bit little-endian value."""
function binary_read_u32(reader::BinaryReader)
    binary_require(reader, 4)
    position = reader.position
    data = reader.data
    reader.position += 4
    return UInt32(data[position]) |
        UInt32(data[position + 1]) << 8 |
        UInt32(data[position + 2]) << 16 |
        UInt32(data[position + 3]) << 24
end

"""Read an unsigned 64-bit little-endian value."""
function binary_read_u64(reader::BinaryReader)
    low = binary_read_u32(reader)
    high = binary_read_u32(reader)
    return UInt64(low) | UInt64(high) << 32
end

"""Read a signed Odin integer without native layout assumptions."""
function binary_read_int(reader::BinaryReader)
    return reinterpret(Int64, binary_read_u64(reader))
end

"""Read a boolean with explicit rejection of invalid wire values."""
function binary_read_bool(reader::BinaryReader)
    value = binary_read_byte(reader)
    value <= 1 || throw(ArgumentError("invalid Odin binary boolean"))
    return value == 1
end

"""Read UTF-8 bytes into one owned Julia string."""
function binary_read_bytes_string(reader::BinaryReader, length::Integer)
    binary_require(reader, length)
    length == 0 && return ""
    position = reader.position
    reader.position += length
    data = reader.data
    value = GC.@preserve data unsafe_string(pointer(data, position), length)
    isvalid(value) || throw(ArgumentError("invalid UTF-8 in Odin binary analysis"))
    return value
end

"""Read a plain header string outside the file dictionary."""
function binary_read_plain_string(reader::BinaryReader)
    return binary_read_bytes_string(reader, Int(binary_read_u32(reader)))
end

"""Read a file-local interned string or its first occurrence."""
function binary_read_string(reader::BinaryReader)
    tag = binary_read_u32(reader)
    tag == 0 && return ""
    if tag & BINARY_STRING_REFERENCE != 0
        index = Int(tag & (BINARY_STRING_REFERENCE - 1)) + 1
        index <= length(reader.strings) ||
            throw(ArgumentError("invalid Odin binary string reference"))
        return reader.strings[index]
    end
    value = binary_read_bytes_string(reader, Int(tag))
    push!(reader.strings, value)
    return value
end

"""Read a bounded vector into its exact canonical element type."""
function binary_read_vector(::Type{T}, reader::BinaryReader) where {T}
    count = Int(binary_read_u32(reader))
    binary_require(reader, count)
    values = Vector{T}(undef, count)
    for index in eachindex(values)
        values[index] = binary_read_value(T, reader)
    end
    return values
end

"""Read one typed field or nested canonical record in schema order."""
function binary_read_value(::Type{T}, reader::BinaryReader) where {T}
    T === String && return binary_read_string(reader)
    T === Bool && return binary_read_bool(reader)
    T === Int && return Int(binary_read_int(reader))
    T <: AbstractVector && return binary_read_vector(eltype(T), reader)
    T <: NamedTuple && return T(ntuple(
        index -> binary_read_value(fieldtype(T, index), reader), fieldcount(T)))
    throw(ArgumentError("unsupported Odin binary field type: $T"))
end

"""Require an exact fixed marker at the current wire position."""
function binary_require_marker(reader::BinaryReader, marker::String)
    binary_require(reader, ncodeunits(marker))
    for byte in codeunits(marker)
        binary_read_byte(reader) == byte ||
            throw(ArgumentError("invalid Odin binary analysis marker"))
    end
end

"""Decode one framed native binary response into the existing canonical schema."""
function decode_odin_engine_binary(source::Vector{UInt8})
    reader = BinaryReader(source, 1, length(source), String[])
    binary_require_marker(reader, "EUOD")
    version = binary_read_u32(reader)
    version == BINARY_VERSION ||
        throw(ArgumentError("unsupported Odin binary version: $version"))
    schema_version = binary_read_plain_string(reader)
    validate_odin_engine_schema(schema_version)
    engine_version = binary_read_plain_string(reader)
    count = Int(binary_read_u32(reader))
    binary_require(reader, count * 8)
    files = Vector{OdinFileSummary}(undef, count)
    for index in eachindex(files)
        length = binary_read_u64(reader)
        length <= typemax(Int) ||
            throw(ArgumentError("Odin binary frame length exceeds Julia indexing"))
        binary_require(reader, length)
        frame_end = reader.position + Int(length)
        reader.limit = frame_end - 1
        empty!(reader.strings)
        files[index] = binary_read_value(OdinFileSummary, reader)
        reader.position == frame_end ||
            throw(ArgumentError("Odin binary frame has trailing data"))
        reader.limit = Base.length(source)
    end
    register = binary_read_value(OdinInitializerRegister, reader)
    binary_require_marker(reader, "DONE")
    reader.position == Base.length(source) + 1 ||
        throw(ArgumentError("Odin binary response has trailing data"))
    return (; schema_version, engine_version, files, initializer_register=register)
end
