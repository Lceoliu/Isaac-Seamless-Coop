#include "app/extension_loader.h"
#include "engine/game_version.h"
#include "core/extension_package.h"
#include "runtime/extension_update.h"
#include "runtime/extension_files.h"
// netfix-seam:begin S34 netfix product build properties
#include "netfix/product.h"
#ifdef NETFIX_PRODUCT
#include "engine/build.h"
#include "loader_game_profiles.h"
#endif
// netfix-seam:end S34
#include <array>
#include <cstring>
#include <fstream>

namespace isaac::loader {
namespace {
bool labGame(const std::filesystem::path& game) {
    wchar_t root[32768]{};
    const auto length = GetEnvironmentVariableW(L"ISAAC_LAN_LAB_ROOT", root, std::size(root));
    return length && length < std::size(root) &&
           _wcsicmp(game.c_str(), (std::filesystem::path(root) / L"game").c_str()) == 0;
}
Extension resolve(HMODULE module, const std::filesystem::path& path) {
    if (!module) {
        const auto error = GetLastError();
        return {nullptr,
                nullptr,
                {startup::Code::extensionLoad,
                 path.wstring(),
                 {static_cast<int>(error), std::system_category()},
                 {}}};
    }
    Bootstrap bootstrap{};
    const auto proc = GetProcAddress(module, "IsaacLanBootstrap");
    if (!proc) {
        const auto error = GetLastError();
        FreeLibrary(module);
        return {nullptr,
                nullptr,
                {startup::Code::bootstrapExport,
                 path.wstring(),
                 {static_cast<int>(error), std::system_category()},
                 L"IsaacLanBootstrap"}};
    }
    std::memcpy(&bootstrap, &proc, sizeof(proc));
    return {module, bootstrap, {}};
}
} // namespace

Extension load(const std::filesystem::path& game, std::string_view baselineVersion,
               const void* image, std::size_t imageSize) {
    const auto detection = engine::identifyGame(image, imageSize);
    const auto* version = detection.installed;
    const auto isolated = labGame(game);
    const Extension unsupported{
        nullptr,
        nullptr,
        {startup::Code::gameCompatibility, (game / L"isaac-ng.exe").wstring(), {}, {}}};
    const auto maySkip = [&] {
        if (!netfix::product::installedExtensionOnly || isolated)
            return false;
        std::ifstream marker(game / L".isaac-lan-install");
        std::string identity;
        return std::getline(marker, identity) && identity == "IsaacLAN/1";
    };
    auto skipped = unsupported;
    skipped.vanilla = true;
    if (detection.ambiguous || !version) {
        if (maySkip())
            return skipped;
        if (isolated || detection.ambiguous || netfix::product::installedExtensionOnly)
            return unsupported;
    }
#ifdef NETFIX_PRODUCT
    // Validate before loading the native runtime. A failed bootstrap is never recoverable here.
    if (maySkip() && std::filesystem::is_regular_file(game / L"isaac-ng.exe")) {
        const auto& profile = engine::loaderProfile(version->backend);
        if (!build::checkFile(game / L"isaac-ng.exe", false, profile).empty() ||
            !build::checkMemory(reinterpret_cast<std::uintptr_t>(image), profile).empty())
            return skipped;
    }
#endif
    std::filesystem::path fallback;
    updates::GameTarget target{};
    if (version) {
        target.backend = version->backend;
        target.build = version->version;
        const auto backends = game / "isaac-lan/backends";
        fallback = backends / version->backend / updates::payloadFile;
        // Single-backend development packages and isolated fixtures use a flat directory.
        std::error_code error;
        if (std::filesystem::symlink_status(backends, error).type() ==
                std::filesystem::file_type::not_found &&
            std::filesystem::is_regular_file(game / updates::payloadFile, error))
            fallback = game / updates::payloadFile;
    }
    updates::Selection selection;
    // netfix-seam:begin S35 netfix product: the extension DLL only from the installation
    if (isolated || netfix::product::installedExtensionOnly) {
        // netfix-seam:end S35
        selection.candidates.push_back(fallback);
    } else {
        target.matchesMarker = [image, imageSize](std::string_view build, std::uint32_t rva) {
            return engine::matchesGameVersion(image, imageSize, build, rva);
        };
        selection = updates::select(game, updates::workshopSource(game), baselineVersion, target,
                                    updates::fileHash, fallback);
    }
    if (!selection.detail.empty())
        OutputDebugStringA(("Isaac LAN update: " + selection.detail + "\n").c_str());
    if (selection.candidates.empty() && !version)
        return unsupported;
    Extension last;
    for (const auto& path : selection.candidates) {
        last = loadInstalled(path);
        if (!last.module)
            continue;
        bool compatible = true;
        if (path != fallback) {
            using ABI = unsigned(__cdecl*)();
            ABI abi{};
            const auto proc = GetProcAddress(last.module, "IsaacLanLoaderABI");
            std::memcpy(&abi, &proc, sizeof(proc));
            compatible = abi && abi() == updates::loaderABI;
        }
        if (compatible)
            return last;
        FreeLibrary(last.module);
        last = {};
    }
    return last;
}
Extension loadInstalled(const std::filesystem::path& path) {
    return resolve(
        LoadLibraryExW(path.c_str(), nullptr,
                       LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS),
        path);
}
std::wstring failureMessage(const Extension& extension, DWORD code) {
    if (!code)
        return {};
    // Optional ABI-1 export. Older payloads still use the stable code catalog.
    if (extension.module && extension.bootstrap) {
        using ErrorText = const wchar_t*(__cdecl*)();
        ErrorText errorText{};
        const auto proc = GetProcAddress(extension.module, "IsaacLanBootstrapError");
        std::memcpy(&errorText, &proc, sizeof(proc));
        if (errorText) {
            const auto text = errorText();
            if (text && *text)
                return text;
        }
    }
    auto failure = extension.failure;
    failure.code = static_cast<startup::Code>(code);
    return startup::message(failure);
}
} // namespace isaac::loader
