"""Our Lua modules wrap or call upstream runtime names that no seam marks (netfix/README.md, "runtime
wraps"). An upstream rename would only show up in the field, as a module that logs DISABLED or a
nil call. These checks read the upstream sources and fail at the merge instead.
"""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
MAIN_LUA = ROOT / "src/bridge/app/main.lua"
SESSION_CPP = ROOT / "src/runtime/session.cpp"
ROOMS_CPP = ROOT / "src/engine/versions/common/rooms.cpp"
WORLD_LUA = ROOT / "src/bridge/app/world.lua"
DEDICATED = ROOT / "src/netfix/lua/dedicated_host.lua"
ROSTER = ROOT / "src/netfix/lua/roster.lua"
BINDING = ROOT / "src/netfix/lua_binding.cpp"
UI = ROOT / "src/netfix/lua/ui.lua"


def read(path):
    return path.read_text(encoding="utf-8")


def test_runtime_registers_the_natives_our_modules_use():
    session = read(SESSION_CPP)
    for name in ("net_poll", "net_gate", "net_engine_exit", "net_phases", "api_info"):
        assert re.search(r'function\("%s",' % name, session), name
    assert re.search(r'function\("rooms_heads",', read(ROOMS_CPP))
    # dedicated_host item 10 asks each player's seat: native.player_owner(player) -> seat + 1.
    assert re.search(r"function native\.player_owner\(player\)", read(WORLD_LUA))


def test_frame_polls_through_native_net_poll_every_call():
    # dedicated_host wraps native.net_poll; upstream must look it up on the native table at each
    # call (not keep a local copy taken before our module ran).
    main = read(MAIN_LUA)
    frame = re.search(r"function _IsaacLanFrame\(\)(.*?)\nend\n", main, re.S)
    assert frame, "_IsaacLanFrame missing"
    assert re.search(r"status = native\.net_poll\(", frame[1])
    assert not re.search(r"local\s+\w+\s*=\s*native\.net_poll\b", main)


def test_gate_gets_the_capture_function_first():
    # dedicated_host wraps native.net_gate and replaces its first argument (the input capture).
    main = read(MAIN_LUA)
    call = re.search(r"native\.net_gate\(\s*(\w+)\s*,", main)
    assert call and call[1] == "capture"
    assert re.search(r"local function capture\(\)\s*\n\s*return .*native\.input_capture\(", main)
    assert not re.search(r"local\s+\w+\s*=\s*native\.net_gate\b", main)


def test_poll_status_fields_used_by_the_lobby_automation():
    session = read(SESSION_CPP)
    for field in ("phase", "hosting", "players", "connected"):
        assert re.search(r'integer\("%s",' % field, session), field
    for prefix in ("choice", "ready"):
        assert re.search(r'integer\(\("%s" \+ std::to_string\(i\)\)' % prefix, session), prefix


def test_lobby_commands_used_by_the_lobby_automation():
    main = read(MAIN_LUA)
    assert re.search(r'action == "choose"', main) and re.search(r'action == "start"', main)
    assert re.search(r"function _IsaacLanStatus\(\)", main)


def test_view_committed_callback_name_wrapped_by_victim_hits():
    assert '"_IsaacLanViewCommitted"' in read(SESSION_CPP)


def test_dedicated_host_lists_what_it_wraps():
    source = read(DEDICATED)
    assert re.search(r'WRAPPED = \{ "net_poll", "net_gate", "sound_events" \}', source)


def test_sound_events_looked_up_at_each_capture():
    # dedicated_host wraps native.sound_events (seat 0's death sounds stay with the host). The
    # bridge's audio capture must take it from the native table at each call, with the event layout
    # the wrap filters.
    world = read(ROOT / "src/bridge/app/world.lua")
    assert re.search(r"local native = assert\(_IsaacLan\)", world)
    assert re.search(r'modules\["presentation/audio"\]\)\(native,', world)
    audio = read(ROOT / "src/bridge/presentation/audio.lua")
    assert re.search(r"local bytes, levels = native\.sound_events\(", audio)
    assert not re.search(r"local\s+\w+\s*=\s*native\.sound_events\b", audio)
    assert '">I4I4I4fI4Bff"' in audio
    assert 'SOUND_EVENT_FORMAT = ">I4I4I4fI4Bff"' in read(DEDICATED)
    assert re.search(
        r'lua\.setField\(L, -2, "sound_events"\)',
        read(ROOT / "src/engine/versions/common/audio.cpp"),
    )


def test_roster_view_moves_every_per_seat_status_field():
    # netfix/lua/roster.lua M.view renumbers the per-seat fields of the poll status for the menu
    # (seam S74). A new per-seat field upstream adds to net_poll must be added to SEAT_FIELDS, or
    # the menu would read it for the wrong seat on a dedicated host.
    session = read(SESSION_CPP)
    upstream = set(re.findall(r'\(\s*"(\w+)" \+ std::to_string\(i\)\)', session))
    listed = re.search(r"M\.SEAT_FIELDS =\s*\{([^}]*)\}", read(ROSTER))
    assert listed, "SEAT_FIELDS missing"
    ours = set(re.findall(r'"(\w+)"', listed[1]))
    assert upstream == ours, (sorted(upstream), sorted(ours))
    for field in ("slot", "players", "connected", "pauseOwner", "roomOptions", "challenge"):
        assert re.search(r'integer\("%s",' % field, session), field


def test_roster_natives():
    # roster.lua asks native.netfix.hidden_seats; dedicated_host.lua reads the rule and challenge
    # catalogues to switch off what a dedicated session does not offer.
    assert re.search(r'\{"hidden_seats", hiddenSeatsMask\}', read(BINDING))
    session = read(SESSION_CPP)
    for name in ("net_room_options", "net_challenges"):
        assert re.search(r'function\("%s",' % name, session), name
    assert re.search(r'action == "room_options"', read(MAIN_LUA))
    assert re.search(r'action == "challenge"', read(MAIN_LUA))
    rules = read(ROOT / "src/core/room_options.h")
    for key in ("lootRoll", "autoTeleport"):
        assert '"%s"' % key in rules, key
    assert '"battle_royale"' in read(ROOT / "src/compat/challenges/catalog.h")


def test_join_goes_through_native_net_join_every_call():
    # netfix/ui wraps native.net_join to know the address being joined (connecting text, failures,
    # the last server). Upstream's "join" command must call it on the native table with the address
    # and the port first, and no local copy may be taken before our module ran.
    main = read(MAIN_LUA)
    command = re.search(r"function _IsaacLanCommand\(action, value\)(.*?)\nend\n", main, re.S)
    assert command, "_IsaacLanCommand missing"
    assert re.search(r"native\.net_join\(ip, port, ", command[1])
    assert re.search(r"local ip, port = endpoint\.parse\(value\)", command[1])
    assert not re.search(r"local\s+\w+\s*=\s*native\.net_join\b", main)
    assert re.search(r'function\("net_join",', read(SESSION_CPP))
    assert "native.net_join = function(ip, port, ...)" in read(UI)


def test_steam_goes_through_native_net_steam_every_call():
    # netfix/ui wraps native.net_steam so a Steam room replaces the direct join's attempt (and Back
    # on the Steam page, "steam_cancel", puts a kept failure away).
    main = read(MAIN_LUA)
    command = re.search(r"function _IsaacLanCommand\(action, value\)(.*?)\nend\n", main, re.S)
    assert command, "_IsaacLanCommand missing"
    assert re.search(r"native\.net_steam\(operation, ", command[1])
    for operation in ("create", "join", "accept", "rejoin"):
        assert 'operation == "%s"' % operation in command[1], operation
    assert not re.search(r"local\s+\w+\s*=\s*native\.net_steam\b", main)
    assert re.search(r'function\("net_steam",', read(SESSION_CPP))
    assert "native.net_steam = function(operation, ...)" in read(UI)
    menu = read(ROOT / "src/bridge/presentation/menu.lua")
    assert '"steam_cancel"' in menu


def test_session_guard_natives_and_status_fields():
    # netfix/session_guard calls these natives (canStart through seam S107, the host-left watch in
    # its net_poll wrap); netfix/ui reads these poll fields and recognises these errors.
    session = read(SESSION_CPP)
    for name in ("net_leave", "net_fail", "net_poll"):
        assert re.search(r'function\("%s",' % name, session), name
    assert 'std::string("Game initialization failed: ")' in session
    for field in ('"steamBusy"', '"steamInvite"', '"recovering"', '"transport"'):
        assert field in session, field
    assert re.search(r'\{"loading", loadingSeats\}', read(BINDING))
    main = read(MAIN_LUA)
    assert "guard.canStart(native)" in main
    assert re.search(r"local guard = rawget\(_G, \"_NetfixSessionGuard\"\)", main)
    net = read(ROOT / "src/net/session.cpp")
    assert '"Player loading timed out"' in net and '"Peer: "' in net
    assert '"Steam 房主已离开"' in read(ROOT / "src/net/steam_rooms.cpp")
    guard = read(ROOT / "src/netfix/lua/session_guard.lua")
    reason = re.search(r'M\.REASON = "([^"]+)"', guard)
    assert reason and ('"Game initialization failed: %s"' % reason[1]) in read(UI)


def test_ui_natives_and_menu_inputs():
    # netfix/ui reads the last server through our natives, the session's error and compatibility
    # failure from the poll status, and recognises upstream's join errors by their text.
    binding = read(BINDING)
    assert re.search(r'\{"last_server", lastServer\}', binding)
    assert re.search(r'\{"remember_server", rememberServer\}', binding)
    session = read(SESSION_CPP)
    for field in ('"error"', '"compatibilityError"', '"localVersion"', '"remoteVersion"', '"port"'):
        assert field in session, field
    net = read(ROOT / "src/net/session.cpp")
    for message in (
        "Host connection timed out",
        "Handshake timed out",
        "Only original players can rejoin",
        "Peer left the session",
    ):
        assert '"%s"' % message in net, message


def test_ui_in_run_natives_and_status_fields():
    # netfix/ui in a run (DESIGN_UI 4.5) calls these upstream natives each frame and reads these
    # poll status fields; the pause menu's root page and Resume row are upstream's constants.
    presentation = read(ROOT / "src/engine/versions/common/presentation.cpp")
    for name in ("presentation_player_huds", "presentation_minimap"):
        assert re.search(r'lua\.setField\(L, -2, "%s"\)' % name, presentation), name
    rooms = read(ROOMS_CPP)
    for name in ("rooms_positions", "rooms_heads"):
        assert re.search(r'function\("%s",' % name, rooms), name
    session = read(SESSION_CPP)
    assert re.search(r'function\("pause_menu_state",', session)
    for field in ('"pause"', '"pauseOwner"', '"tick"', '"runId"', '"network"', '"slot"'):
        assert field in session, field
    assert "status.prepared = lifecycle.ready()" in read(MAIN_LUA)
    # Root page 1 and Resume selection 0 on Repentance+ (netfix/ui checks page == 1).
    states = read(ROOT / "src/engine/versions/repentance_plus/menu_state.h")
    assert re.search(r"root = 1, options = 2", states)
    # The minimap views' fields and the vote masks the ring is drawn from.
    assert '{"cellWidth", view.cellWidth}' in presentation.replace("std::pair", "")
    restart = read(ROOT / "src/bridge/runtime/restart.lua")
    assert "status.restartVotes" in restart and "status.restartMembers" in restart
