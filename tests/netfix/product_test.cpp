// netfix product build: the loader never takes our extension DLL from the Steam Workshop or the
// update cache (seams S34/S35 in src/app/extension_loader.cpp). Built twice from this file: once as
// upstream (NETFIX_PRODUCT undefined: the Workshop package wins, which proves the fixture is a real
// update) and once as our product build (NETFIX_PRODUCT=1: the installed DLL wins, nothing is
// cached). Arguments: the compatible extension fixture DLL.
#include "app/extension_loader.h"
#include "core/extension_package.h"
#include "netfix/product.h"
#include "runtime/extension_files.h"
#include "runtime/extension_update.h"
#include "supported_game_versions.h"
#include <algorithm>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
namespace fs = std::filesystem;
using namespace isaac::updates;
void require(bool value, const char* detail) {
    if (!value)
        throw std::runtime_error(detail);
}
void write(const fs::path& path, const std::string& value) {
    fs::create_directories(path.parent_path());
    std::ofstream(path, std::ios::binary) << value;
}
constexpr auto plus = &isaac::engine::supportedGameVersions[0];
// A Workshop package for `target`, version `version` (the same layout as Steam publishes).
void publish(const fs::path& directory, const fs::path& fixture, const std::string& version,
             const isaac::engine::GameVersion& target) {
    fs::create_directories(directory);
    fs::remove(directory / payloadFile);
    fs::copy_file(fixture, directory / payloadFile);
    const auto fields = "\nversion=" + version + "\ngame_build=" + std::string(target.version) +
                        "\nloader_abi=" + std::to_string(loaderABI) +
                        "\nsha256=" + fileHash(directory / payloadFile) + "\n";
    write(directory / manifestFile, manifestMagic + fields);
    write(directory / buildManifestFile,
          buildManifestMagic + fields + "backend=" + std::string(target.backend) +
              "\nversion_rva=" + std::to_string(target.markerRva) + "\n");
}
std::vector<char> gameImage(const isaac::engine::GameVersion& version) {
    const auto marker = std::string(version.version) + "-";
    std::vector<char> image(version.markerRva + marker.size());
    std::copy(marker.begin(), marker.end(), image.begin() + version.markerRva);
    return image;
}
// The path of the DLL the loader chose (the fixture exports it), or empty when it chose none.
fs::path chosen(const fs::path& game, const isaac::engine::GameVersion& version) {
    const auto image = gameImage(version);
    const auto loaded = isaac::loader::load(game, "0.6.3", image.data(), image.size());
    if (!loaded.module)
        return {};
    using ModulePath = const wchar_t*(__cdecl*)();
    const auto proc = GetProcAddress(loaded.module, "IsaacLanTestModulePath");
    ModulePath path{};
    std::memcpy(&path, &proc, sizeof(proc));
    require(path != nullptr, "fixture path export");
    const fs::path result = path();
    FreeLibrary(loaded.module);
    return result;
}
struct Temporary {
    fs::path root =
        fs::temp_directory_path() / ("netfix-product-" + std::to_string(std::random_device{}()));
    Temporary() {
        require(fs::create_directory(root), "reserve unique fixture");
    }
    ~Temporary() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};
} // namespace

int wmain(int argc, wchar_t** argv) {
    SetErrorMode(GetErrorMode() | SEM_FAILCRITICALERRORS);
    try {
        require(argc == 2, "expected the compatible extension fixture");
        wchar_t executable[32768]{};
        require(GetModuleFileNameW(nullptr, executable, std::size(executable)) != 0,
                "locate fixture build directory");
        const auto compatible = fs::path(executable).parent_path() / fs::path(argv[1]).filename();
        Temporary temporary;
        const auto game = temporary.root / "steamapps/common/Game";
        const auto source = temporary.root / "steamapps/workshop/content" / workshopApp /
                            workshopItem / workshopDirectory / plus->backend;
        const auto cache = game / "isaac-lan/versions";
        write(game / ".isaac-lan-install", "IsaacLAN/1\n");
        const auto installed = game / "isaac-lan/backends" / plus->backend / payloadFile;
        fs::create_directories(installed.parent_path());
        fs::copy_file(compatible, installed);
        // A newer package for the installed game build, and one for a game build we do not know.
        publish(source, compatible, "0.6.4", *plus);
        const auto current = chosen(game, *plus);
        const isaac::engine::GameVersion next{plus->backend, "1.9.7.21.J987", 0x180};
        if constexpr (isaac::netfix::product::enabled) {
            require(fs::equivalent(current, installed),
                    "product: the installed DLL wins over a newer Workshop package");
            publish(source, compatible, "0.6.5", next);
            require(chosen(game, next).empty(),
                    "product: an unknown game build gets no Workshop DLL");
            const auto image = gameImage(next);
            const auto selected = [&](const fs::path& path) {
                return isaac::loader::load(path, "0.6.3", image.data(), image.size());
            };
            const auto fallback = selected(game);
            require(fallback.vanilla && !fallback.module && !fallback.bootstrap,
                    "product: resume vanilla before loading an unknown build");
            require(!selected(temporary.root).vanilla, "unmarked directories must not fail open");
            const auto lab = temporary.root / "game";
            write(lab / ".isaac-lan-install", "IsaacLAN/1\n");
            SetEnvironmentVariableW(L"ISAAC_LAN_LAB_ROOT", temporary.root.c_str());
            require(!selected(lab).vanilla, "an isolated run must never pass by loading vanilla");
            SetEnvironmentVariableW(L"ISAAC_LAN_LAB_ROOT", nullptr);
            const auto known = gameImage(*plus);
            require(!isaac::loader::load(lab, "0.6.3", known.data(), known.size()).vanilla,
                    "missing backend on a supported game is not a version mismatch");
            require(!fs::exists(cache) || fs::is_empty(cache), "product: nothing is cached");
            // Only the in-memory build marker matches. Reject before loading any backend.
            write(lab / "isaac-ng.exe", "not the expected game layout");
            const auto wrongLayout = isaac::loader::load(lab, "0.6.3", known.data(), known.size());
            require(wrongLayout.vanilla && !wrongLayout.module && !wrongLayout.bootstrap,
                    "product: known marker with incompatible executable layout must run vanilla");
            std::cout << "netfix product loader: installed DLL only\n";
        } else {
            require(!current.empty() && !fs::equivalent(current, installed) &&
                        current.parent_path().parent_path() == cache,
                    "upstream: the newer Workshop package is cached and wins");
            std::cout << "upstream loader: Workshop update taken (fixture is a real update)\n";
        }
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << "\n";
        return 1;
    }
}
