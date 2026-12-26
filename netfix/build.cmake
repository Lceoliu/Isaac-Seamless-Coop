# netfix base, included once from the upstream CMakeLists.txt (seam S01). Portable tests are
# registered here for every build; the engine wiring waits for the end of the top-level directory,
# where the upstream engine targets exist.
file(STRINGS "${CMAKE_CURRENT_LIST_DIR}/VERSION" NETFIX_BUILD LIMIT_COUNT 1)
if(NOT NETFIX_BUILD MATCHES "^[0-9A-Za-z][0-9A-Za-z.-]*$")
    message(FATAL_ERROR "netfix/VERSION must hold one short token such as 1")
endif()
set(NETFIX_SESSION_VERSION "${ISAAC_LAN_VERSION}+coop.${NETFIX_BUILD}")
set_property(
    DIRECTORY
    APPEND
    PROPERTY CMAKE_CONFIGURE_DEPENDS "${CMAKE_CURRENT_LIST_DIR}/VERSION")

# Product names (netfix/PRODUCT) and the shipped switches (netfix/netfix.product.ini) for the
# product DLL: generated/netfix/product_names.h. src/netfix/product.h explains the product build.
foreach(netfix_key name name_zh)
    file(
        STRINGS "${CMAKE_CURRENT_LIST_DIR}/PRODUCT" netfix_line
        REGEX "^${netfix_key} = "
        ENCODING UTF-8)
    string(REGEX REPLACE "^${netfix_key} = " "" netfix_value "${netfix_line}")
    string(FIND "${netfix_value}" "\"" netfix_quote)
    if(netfix_value STREQUAL "" OR NOT netfix_quote EQUAL -1)
        message(FATAL_ERROR "netfix/PRODUCT needs a plain '${netfix_key} = ...' line")
    endif()
    string(TOUPPER "NETFIX_PRODUCT_${netfix_key}" netfix_variable)
    set(${netfix_variable} "${netfix_value}")
endforeach()
file(READ "${CMAKE_CURRENT_LIST_DIR}/netfix.product.ini" NETFIX_PRODUCT_INI)
configure_file("${CMAKE_CURRENT_LIST_DIR}/product_names.h.in"
               "${PROJECT_BINARY_DIR}/generated/netfix/product_names.h" @ONLY)
set_property(
    DIRECTORY
    APPEND
    PROPERTY CMAKE_CONFIGURE_DEPENDS "${CMAKE_CURRENT_LIST_DIR}/PRODUCT"
             "${CMAKE_CURRENT_LIST_DIR}/netfix.product.ini")

if(BUILD_TESTING)
    add_executable(netfix_core_test tests/netfix/core_test.cpp src/net/netfix/link.cpp
                                    src/core/netfix/trace.cpp)
    target_include_directories(netfix_core_test PRIVATE src tests)
    if(MINGW)
        target_link_options(netfix_core_test PRIVATE -static-libgcc -static-libstdc++)
        target_compile_options(netfix_core_test PRIVATE -Wall -Wextra -Werror)
    endif()
    foreach(
        test_case
        wire
        kinds
        switches
        caps-codec
        caps-negotiation
        quotas
        link-lanes
        link-limits
        link-fence
        link-passthrough
        link-caps
        channel
        experimental-kinds
        diagnostics-off
        trace-writer
        mark-catalog
        lab-show
        dedicated-host
        roster
        last-server
        product-defaults
        mark-colors
        steam-invites
        world
        pause-row
        hud
        hud-lease
        code-patch
        steam-ice)
        add_test(NAME netfix.${test_case} COMMAND netfix_core_test ${test_case})
        set_tests_properties(netfix.${test_case} PROPERTIES TIMEOUT 30 LABELS "offline;netfix")
    endforeach()
    add_executable(netfix_host_perf_test tests/netfix/host_perf_test.cpp)
    target_include_directories(netfix_host_perf_test PRIVATE src tests)
    if(MINGW)
        target_link_options(netfix_host_perf_test PRIVATE -static-libgcc -static-libstdc++)
        target_compile_options(netfix_host_perf_test PRIVATE -Wall -Wextra -Werror)
    endif()
    foreach(test_case switch-off-parity suppress-guest-pause skip-headless-ui headless-render-pacer
                      null-gl-policy)
        add_test(NAME netfix.host-perf-${test_case} COMMAND netfix_host_perf_test ${test_case})
        set_tests_properties(netfix.host-perf-${test_case} PROPERTIES TIMEOUT 30 LABELS
                                                                      "offline;netfix")
    endforeach()
    if(NOT ISAAC_LAN_BUILD_ENGINE)
        add_executable(
            netfix_wan_transport_portable_test tests/netfix/wan_transport_test.cpp
                                               src/core/record_delta.cpp src/net/netfix/link.cpp)
        target_include_directories(netfix_wan_transport_portable_test PRIVATE src tests vendor/zstd)
        target_compile_definitions(netfix_wan_transport_portable_test
                                   PRIVATE WAN_TRANSPORT_PORTABLE_ONLY)
        target_link_libraries(netfix_wan_transport_portable_test PRIVATE isaac_lan_zstd)
        if(MINGW)
            target_link_options(netfix_wan_transport_portable_test PRIVATE -static-libgcc
                                -static-libstdc++)
            target_compile_options(netfix_wan_transport_portable_test PRIVATE -Wall -Wextra -Werror)
        endif()
        foreach(test_case switches-and-caps a1-dependency-and-bundle a3-pacing b2-adaptive-parity
                          b3-d2-bulk-and-zstd a5-receipt-and-piggyback)
            add_test(NAME netfix.wan-${test_case} COMMAND netfix_wan_transport_portable_test
                                                          ${test_case})
            set_tests_properties(netfix.wan-${test_case} PROPERTIES TIMEOUT 30 LABELS
                                                                    "offline;netfix")
        endforeach()
    endif()
    # Lua: our embedded modules' pure parts (codec, decisions) with stubbed game globals.
    find_program(
        NETFIX_LUA
        NAMES lua5.3 lua
        NO_CMAKE_FIND_ROOT_PATH)
    if(NETFIX_LUA)
        add_test(
            NAME netfix.victim-hits-lua
            COMMAND "${NETFIX_LUA}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/netfix/victim_hits_test.lua"
                    "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua")
        set_tests_properties(netfix.victim-hits-lua PROPERTIES TIMEOUT 30 LABELS
                                                               "offline;lua;netfix")
        add_test(
            NAME netfix.dedicated-host-lua
            COMMAND
                "${NETFIX_LUA}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/netfix/dedicated_host_test.lua"
                "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua")
        set_tests_properties(netfix.dedicated-host-lua PROPERTIES TIMEOUT 30 LABELS
                                                                  "offline;lua;netfix")
        add_test(
            NAME netfix.roster-lua
            COMMAND
                "${NETFIX_LUA}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/netfix/roster_test.lua"
                "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua"
                "${CMAKE_CURRENT_SOURCE_DIR}/src/bridge")
        set_tests_properties(netfix.roster-lua PROPERTIES TIMEOUT 30 LABELS "offline;lua;netfix")
        add_test(
            NAME netfix.ui-lua
            COMMAND
                "${NETFIX_LUA}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/netfix/ui_test.lua"
                "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua"
                "${CMAKE_CURRENT_SOURCE_DIR}/src/bridge")
        set_tests_properties(netfix.ui-lua PROPERTIES TIMEOUT 30 LABELS "offline;lua;netfix")
        add_test(
            NAME netfix.online-entry-lua
            COMMAND
                "${NETFIX_LUA}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/netfix/online_entry_test.lua"
                "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua"
                "${CMAKE_CURRENT_SOURCE_DIR}/src/bridge")
        set_tests_properties(netfix.online-entry-lua PROPERTIES TIMEOUT 30 LABELS
                                                                "offline;lua;netfix")
        add_test(NAME netfix.world-lua
                 COMMAND "${NETFIX_LUA}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/netfix/world_test.lua"
                         "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua")
        set_tests_properties(netfix.world-lua PROPERTIES TIMEOUT 30 LABELS "offline;lua;netfix")
        add_test(
            NAME netfix.session-guard-lua
            COMMAND
                "${NETFIX_LUA}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/netfix/session_guard_test.lua"
                "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua")
        set_tests_properties(netfix.session-guard-lua PROPERTIES TIMEOUT 30 LABELS
                                                                 "offline;lua;netfix")
    endif()
endif()

# Embed the platform bridge. Gameplay is built only by downstream projects.
macro(netfix_lua_modules)
    file(GLOB netfix_lua_files CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua/*.lua")
    foreach(netfix_lua_file IN LISTS netfix_lua_files)
        file(RELATIVE_PATH netfix_lua_name "${CMAKE_CURRENT_SOURCE_DIR}/src/netfix/lua"
             "${netfix_lua_file}")
        string(REGEX REPLACE "[.]lua$" "" netfix_lua_name "${netfix_lua_name}")
        file(READ "${netfix_lua_file}" netfix_lua_source)
        set_property(
            DIRECTORY
            APPEND
            PROPERTY CMAKE_CONFIGURE_DEPENDS "${netfix_lua_file}")
        string(APPEND ISAAC_LAN_INTEGRATION_MODULES
               "{\"netfix/${netfix_lua_name}\", \"@isaac-lan/netfix/${netfix_lua_name}.lua\", "
               "R\"IsaacLAN(${netfix_lua_source})IsaacLAN\"},\n")
    endforeach()
endmacro()

function(netfix_engine)
    target_sources(isaac_lan_net PRIVATE src/net/netfix/link.cpp src/net/netfix/enet_link.cpp)
    target_sources(
        isaac_lan_probe
        PRIVATE src/netfix/lua_binding.cpp
                src/core/netfix/trace.cpp
                src/netfix/diag/trace_session.cpp
                src/netfix/lab/lab_hooks.cpp
                src/netfix/host_half_input.cpp
                src/netfix/steam_invites.cpp
                src/netfix/code_patch.cpp
                src/netfix/headless_gl.cpp)
    # Native room placement (switch world) exists for Repentance+ only (src/netfix/world/world.h).
    if(ISAAC_LAN_BACKEND STREQUAL "repentance_plus")
        target_sources(
            isaac_lan_probe
            PRIVATE src/netfix/world/world_repentance_plus.cpp
                    src/netfix/pause/pause_row_repentance_plus.cpp
                    src/netfix/hud/hud_repentance_plus.cpp src/netfix/text/text_repentance_plus.cpp)
    else()
        target_sources(
            isaac_lan_probe
            PRIVATE src/netfix/world/world_none.cpp src/netfix/pause/pause_row_none.cpp
                    src/netfix/hud/hud_none.cpp src/netfix/text/text_none.cpp)
    endif()
    # Lab start-up timing (NETFIX_LAB_HOOK_TIMING): MinHook's enable calls go through
    # netfix/lab/lab_hooks.cpp. The names are the i686 stdcall symbols.
    target_link_options(isaac_lan_probe PRIVATE "-Wl,--wrap=MH_EnableHook@4"
                        "-Wl,--wrap=MH_ApplyQueued@0")
    target_compile_definitions(isaac_lan_probe
                               PRIVATE NETFIX_SESSION_VERSION="${NETFIX_SESSION_VERSION}")
    # The shipped engine targets are the product build (src/netfix/product.h); test executables
    # compile the same sources without it and keep upstream's behaviour.
    target_compile_definitions(isaac_lan_probe PRIVATE NETFIX_PRODUCT=1)
    target_compile_definitions(isaac_lan_loader PRIVATE NETFIX_PRODUCT=1)
    if(NOT BUILD_TESTING)
        return()
    endif()
    # The loader's extension choice, built as upstream and as our product
    # (tests/netfix/product_test.cpp).
    foreach(netfix_variant upstream product)
        add_executable(
            netfix_loader_${netfix_variant}_test
            tests/netfix/product_test.cpp src/app/extension_loader.cpp
            src/runtime/extension_update.cpp src/runtime/extension_files.cpp
            src/engine/game_version.cpp)
        target_include_directories(netfix_loader_${netfix_variant}_test
                                   PRIVATE src "${PROJECT_BINARY_DIR}/generated")
        target_compile_definitions(netfix_loader_${netfix_variant}_test PRIVATE WIN32_LEAN_AND_MEAN
                                                                                NOMINMAX)
        target_link_libraries(netfix_loader_${netfix_variant}_test PRIVATE bcrypt)
        if(MINGW)
            target_compile_options(netfix_loader_${netfix_variant}_test PRIVATE -Wall -Wextra
                                                                                -Werror)
            target_link_options(netfix_loader_${netfix_variant}_test PRIVATE -static-libgcc
                                -static-libstdc++ -municode)
        endif()
        add_test(NAME netfix.loader-${netfix_variant}
                 COMMAND netfix_loader_${netfix_variant}_test
                         $<TARGET_FILE:isaac_lan_extension_compatible_fixture>)
        set_tests_properties(netfix.loader-${netfix_variant} PROPERTIES TIMEOUT 30 LABELS
                                                                        "offline;native;netfix")
    endforeach()
    target_compile_definitions(netfix_loader_product_test PRIVATE NETFIX_PRODUCT=1)
    target_link_libraries(netfix_loader_product_test PRIVATE isaac_lan_build)
    target_link_libraries(isaac_lan_loader PRIVATE isaac_lan_build)
    add_executable(netfix_transport_test tests/netfix/transport_test.cpp)
    target_include_directories(netfix_transport_test PRIVATE src tests)
    target_include_directories(netfix_transport_test SYSTEM PRIVATE vendor/steamnet)
    target_compile_definitions(netfix_transport_test PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX)
    target_link_libraries(netfix_transport_test PRIVATE isaac_lan_net winmm)
    if(MINGW)
        target_link_options(netfix_transport_test PRIVATE -static-libgcc -static-libstdc++)
        target_compile_options(netfix_transport_test PRIVATE -Wall -Wextra -Werror)
    endif()
    # In-memory platform route (the Steam path): no operating-system sockets.
    foreach(
        test_case
        route-off
        route-caps
        route-messages
        route-fence
        route-reconnect
        route-choice-race
        route-product
        steam-ice-options)
        add_test(NAME netfix.${test_case} COMMAND netfix_transport_test ${test_case})
        set_tests_properties(netfix.${test_case} PROPERTIES TIMEOUT 45 LABELS
                                                            "offline;network;netfix")
    endforeach()
    # Real UDP sockets on loopback: direct LAN and through a datagram relay.
    foreach(test_case udp-lan udp-relay)
        add_test(NAME netfix.${test_case} COMMAND netfix_transport_test ${test_case})
        set_tests_properties(netfix.${test_case} PROPERTIES TIMEOUT 45 LABELS
                                                            "offline;network;udp;netfix")
    endforeach()
    add_executable(netfix_wan_transport_test tests/netfix/wan_transport_test.cpp)
    target_include_directories(netfix_wan_transport_test PRIVATE src tests vendor/zstd)
    target_compile_definitions(netfix_wan_transport_test PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX)
    target_link_libraries(netfix_wan_transport_test PRIVATE isaac_lan_net winmm)
    if(MINGW)
        target_link_options(netfix_wan_transport_test PRIVATE -static-libgcc -static-libstdc++)
        target_compile_options(netfix_wan_transport_test PRIVATE -Wall -Wextra -Werror)
    endif()
    foreach(test_case switches-and-caps a1-dependency-and-bundle a3-pacing b2-adaptive-parity
                      b3-d2-bulk-and-zstd a5-receipt-and-piggyback)
        add_test(NAME netfix.wan-${test_case} COMMAND netfix_wan_transport_test ${test_case})
        set_tests_properties(netfix.wan-${test_case} PROPERTIES TIMEOUT 45 LABELS
                                                                "offline;network;netfix")
    endforeach()
endfunction()

if(ISAAC_LAN_BUILD_ENGINE)
    cmake_language(DEFER CALL netfix_engine)
endif()
