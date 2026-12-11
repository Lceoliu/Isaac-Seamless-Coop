"""netfix base contracts that span files: version identity seam and the switch example."""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]


def catalog():
    source = (ROOT / "src/core/netfix/features.h").read_text(encoding="utf-8")
    body = re.search(r"features\{\s*\{(.*?)\}\};", source, re.DOTALL)[1]
    return re.findall(r'\{"([a-z0-9._]+)", (\d+)\}', body)


def test_session_version_override_covers_only_the_session_identity():
    # Seam S09 redefines ISAAC_LAN_VERSION for the whole of runtime/session.cpp. Its uses
    # there must stay the session and Steam lobby identities; a new use needs a review.
    source = (ROOT / "src/runtime/session.cpp").read_text(encoding="utf-8")
    include = source.index('#include "netfix/runtime_seam.h"')
    uses = [m.start() for m in re.finditer(r"\bISAAC_LAN_VERSION\b", source)]
    assert len(uses) == 2 and all(use > include for use in uses)
    assert "std::make_unique<lan::Session>(ISAAC_LAN_VERSION," in source
    assert "steamRooms.poll({ISAAC_LAN_VERSION," in source


def test_suffix_token_is_valid():
    token = (ROOT / "netfix/VERSION").read_text(encoding="ascii").strip()
    upstream = (ROOT / "VERSION").read_text(encoding="ascii").strip()
    version = f"{upstream}+coop.{token}"
    # BuildIdentity::valid (src/net/compatibility.h): at most 32 of [0-9A-Za-z.+-].
    assert re.fullmatch(r"[0-9A-Za-z][0-9A-Za-z.-]*", token)
    assert len(version) <= 32 and re.fullmatch(r"[0-9A-Za-z.+-]+", version)


def test_example_switches_list_every_capability_off():
    text = (ROOT / "netfix/netfix.example.ini").read_text(encoding="utf-8")
    assert "[features]" in text
    listed = dict(re.findall(r"^([a-z0-9._]+) = (true|false)$", text, re.MULTILINE))
    assert listed == {name: "false" for name, _ in catalog()}


def test_steam_invites_marker_is_upstreams_room_marker():
    # core/netfix/steam_invites.h judges a lobby by the marker upstream's rooms publish
    # (net/steam_rooms.cpp); both must name the same key and value.
    ours = (ROOT / "src/core/netfix/steam_invites.h").read_text(encoding="utf-8")
    rooms = (ROOT / "src/net/steam_rooms.cpp").read_text(encoding="utf-8")
    key, value = re.search(r'markerKey = "([^"]+)", markerValue = "([^"]+)"', ours).groups()
    assert f'marker[] = "{key}", kind[] = "{value}"' in rooms
