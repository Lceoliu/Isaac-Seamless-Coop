#include "net/compression.h"
#include "net/protocol.h"
#include "core/deflate.h"
#include "core/record_delta.h"
#include "core/zstd.h"
// netfix-seam:begin S183 wan_transport stable-bundle helpers for compressWorld/expandWorld
#include "core/netfix/wan_transport.h"
// netfix-seam:end S183
#include <windows.h>
#include <cstring>
#include <string>

namespace isaac::lan {
struct StateCompression::Impl {
    std::size_t limit = maxWorldSize;
    compression::Zstd zstd;
    HMODULE module = nullptr;
    HANDLE compressor = nullptr, decompressor = nullptr;
    using Create = BOOL(WINAPI*)(DWORD, void*, HANDLE*);
    using Close = BOOL(WINAPI*)(HANDLE);
    using Transform = BOOL(WINAPI*)(HANDLE, LPCVOID, SIZE_T, PVOID, SIZE_T, PSIZE_T);
    Create createCompressor = nullptr, createDecompressor = nullptr;
    Close closeCompressor = nullptr, closeDecompressor = nullptr;
    Transform compress = nullptr, decompress = nullptr;
    template <class T> void bind(T& target, const char* name) {
        const auto proc = GetProcAddress(module, name);
        static_assert(sizeof(target) == sizeof(proc));
        std::memcpy(&target, &proc, sizeof(proc));
        if (!target)
            throw std::runtime_error("Windows Compression API unavailable");
    }
    void initialize() {
        if (compressor && decompressor)
            return;
        wchar_t system[MAX_PATH]{};
        if (!GetSystemDirectoryW(system, MAX_PATH))
            throw std::runtime_error("Cannot locate Windows compression library");
        module = LoadLibraryW((std::wstring(system) + L"\\cabinet.dll").c_str());
        if (!module)
            throw std::runtime_error("Cannot load Windows compression library");
        bind(createCompressor, "CreateCompressor");
        bind(createDecompressor, "CreateDecompressor");
        bind(closeCompressor, "CloseCompressor");
        bind(closeDecompressor, "CloseDecompressor");
        bind(compress, "Compress");
        bind(decompress, "Decompress");
        // COMPRESS_ALGORITHM_XPRESS_HUFF, buffer mode (no raw flag).
        if (!createCompressor(4, nullptr, &compressor) ||
            !createDecompressor(4, nullptr, &decompressor))
            throw std::runtime_error("Cannot initialize state compression");
    }
    ~Impl() {
        if (compressor && closeCompressor)
            closeCompressor(compressor);
        if (decompressor && closeDecompressor)
            closeDecompressor(decompressor);
        if (module)
            FreeLibrary(module);
    }
};
StateCompression::StateCompression() : StateCompression(maxWorldSize) {}
StateCompression::StateCompression(std::size_t limit) : impl(std::make_unique<Impl>()) {
    if (!limit || limit > maxSnapshotSize)
        throw std::runtime_error("Invalid compression limit");
    impl->limit = limit;
}
StateCompression::~StateCompression() = default;
std::vector<std::uint8_t> StateCompression::compress(std::span<const std::uint8_t> bytes,
                                                     std::span<const std::uint8_t> baseline) {
    if (bytes.empty() || bytes.size() > impl->limit || baseline.size() > impl->limit)
        throw std::runtime_error("Invalid state compression size");
    const auto compressed = impl->zstd.compress(bytes, impl->limit, baseline);
    const bool packed = compressed.size() < bytes.size();
    const auto payload = packed ? std::span<const std::uint8_t>(compressed) : bytes;
    std::vector<std::uint8_t> result(payload.size() + headerSize);
    result[0] = packed ? (baseline.empty() ? Mode::zstd : Mode::zstdPrefix) : Mode::raw;
    for (unsigned i = 0; i < 4; ++i)
        result[1 + i] = static_cast<std::uint8_t>(bytes.size() >> (24 - i * 8));
    std::memcpy(result.data() + headerSize, payload.data(), payload.size());
    return result;
}
// netfix-seam:begin S184 wan_transport: unwrap/re-wrap stable bundle so record_delta stays active
namespace {
constexpr std::uint8_t recordsBundledMode = 7, recordsBundledPrefixMode = 8;
} // namespace
std::vector<std::uint8_t> StateCompression::compressWorld(std::span<const std::uint8_t> bytes,
                                                          std::span<const std::uint8_t> baseline) {
    auto ordinary = compress(bytes, baseline);
    const bool wan = netfix::wan::wireEnabled();
    const auto cur =
        wan ? netfix::wan::splitStableBundle(bytes) : netfix::wan::SplitWorld{{}, bytes, false};
    const auto base = wan ? netfix::wan::splitStableBundle(baseline)
                          : netfix::wan::SplitWorld{{}, baseline, false};
    // Stationary rooms can encode to a single shard even with hundreds of records.
    // An unmarked dependency bundle or baseline stays on the opaque byte path.
    if (ordinary.size() <= 1024 || !core::record_delta::framed(cur.body) ||
        (!baseline.empty() && !core::record_delta::framed(base.body)))
        return ordinary;
    std::vector<std::uint8_t> patch;
    try {
        patch = core::record_delta::encode(cur.body, base.body);
    } catch (const std::runtime_error&) {
        // Opaque rows with a different key layout can still use the ordinary
        // encoding. A receiver that was sent a record patch validates it strictly.
        return ordinary;
    }
    if (patch.empty() || patch.size() > impl->limit)
        return ordinary;
    if (!cur.bundled) {
        auto packed = compress(patch, base.body);
        if (packed.size() + headerSize >= ordinary.size())
            return ordinary;
        packed.insert(packed.begin(), ordinary.begin(), ordinary.begin() + headerSize);
        packed.front() = baseline.empty() ? Mode::records : Mode::recordsPrefix;
        return packed;
    }
    auto packedStable = compress(cur.stable, base.stable);
    auto packedBody = compress(patch, base.body);
    const std::size_t total =
        headerSize + sizeof(std::uint32_t) + packedStable.size() + packedBody.size();
    if (total >= ordinary.size() || total > impl->limit + headerSize)
        return ordinary;
    Writer out(Message::world, total);
    out.bytes.clear();
    out.u8(baseline.empty() ? recordsBundledMode : recordsBundledPrefixMode);
    out.u32(static_cast<std::uint32_t>(cur.body.size()));
    out.blob(packedStable);
    out.bytes.insert(out.bytes.end(), packedBody.begin(), packedBody.end());
    return out.bytes;
}
std::vector<std::uint8_t> StateCompression::expandWorld(std::span<const std::uint8_t> bytes,
                                                        std::span<const std::uint8_t> baseline) {
    if (bytes.empty())
        return expand(bytes, baseline);
    const auto front = bytes.front();
    const bool bundled = front == recordsBundledMode || front == recordsBundledPrefixMode;
    if (front != Mode::records && front != Mode::recordsPrefix &&
        !(bundled && netfix::wan::wireEnabled()))
        return expand(bytes, baseline);
    Reader reader(bytes);
    const auto mode = reader.u8();
    const auto size = reader.u32();
    const auto base = netfix::wan::wireEnabled() ? netfix::wan::splitStableBundle(baseline)
                                                 : netfix::wan::SplitWorld{{}, baseline, false};
    if (!bundled) {
        if (bytes.size() <= 2 * headerSize || bytes.size() > impl->limit + headerSize || !size ||
            size > impl->limit || (mode == Mode::recordsPrefix) != !baseline.empty())
            throw std::runtime_error("Invalid compressed record header");
        const auto inner = bytes[headerSize];
        if (inner != Mode::raw && inner != (base.body.empty() ? Mode::zstd : Mode::zstdPrefix))
            throw std::runtime_error("Invalid record compression mode");
        const auto patch = expand(bytes.subspan(headerSize), base.body);
        return core::record_delta::expand(patch, base.body, size);
    }
    if (bytes.size() > impl->limit + headerSize || !size || size > impl->limit ||
        (mode == recordsBundledPrefixMode) != !baseline.empty())
        throw std::runtime_error("Invalid compressed bundled record header");
    const auto packedStable = reader.blobView(impl->limit + headerSize);
    const auto bodyOffset = headerSize + sizeof(std::uint32_t) + packedStable.size();
    if (packedStable.empty() || bodyOffset >= bytes.size() ||
        bytes.size() - bodyOffset <= headerSize)
        throw std::runtime_error("Invalid bundled record payload");
    const auto packedBody = bytes.subspan(bodyOffset);
    const auto inner = packedBody.front();
    if (inner != Mode::raw && inner != (base.body.empty() ? Mode::zstd : Mode::zstdPrefix))
        throw std::runtime_error("Invalid record compression mode");
    const auto stable = expand(packedStable, base.stable);
    const auto patch = expand(packedBody, base.body);
    const auto body = core::record_delta::expand(patch, base.body, size);
    if (stable.empty() || sizeof(std::uint32_t) + stable.size() + body.size() > impl->limit)
        throw std::runtime_error("Invalid expanded bundled world size");
    Writer result(Message::world, sizeof(std::uint32_t) + stable.size() + body.size());
    result.bytes.clear();
    result.blob(stable);
    result.bytes.insert(result.bytes.end(), body.begin(), body.end());
    return result.bytes;
}
// netfix-seam:end S184
std::vector<std::uint8_t> StateCompression::expand(std::span<const std::uint8_t> bytes,
                                                   std::span<const std::uint8_t> baseline) {
    Reader reader(bytes);
    const auto mode = reader.u8();
    const auto size = reader.u32();
    if (mode > Mode::zstdPrefix || !size || size > impl->limit || bytes.size() <= headerSize ||
        bytes.size() > impl->limit + headerSize || baseline.size() > impl->limit ||
        (mode == Mode::zstdPrefix && baseline.empty()) ||
        (mode != Mode::zstdPrefix && mode != Mode::raw && !baseline.empty()))
        throw std::runtime_error("Invalid compressed state header");
    if (mode == Mode::zstd || mode == Mode::zstdPrefix)
        return impl->zstd.expand(bytes.subspan(headerSize), size, impl->limit, baseline);
    if (mode == Mode::raw) {
        if (bytes.size() - headerSize != size)
            throw std::runtime_error("Invalid plain state size");
        return {bytes.begin() + headerSize, bytes.end()};
    }
    if (mode == Mode::deflate)
        return compression::inflate(bytes.subspan(headerSize), size, impl->limit);
    impl->initialize();
    std::vector<std::uint8_t> result(size);
    SIZE_T written = 0;
    if (!impl->decompress(impl->decompressor, bytes.data() + headerSize, bytes.size() - headerSize,
                          result.data(), result.size(), &written) ||
        written != size)
        throw std::runtime_error("Invalid compressed world state");
    return result;
}
} // namespace isaac::lan
