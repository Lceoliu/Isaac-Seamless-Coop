"""netfix product build (M1): names, package name, notices, shipped switches. No build needed."""

from pathlib import Path
import importlib.util
import re
import sys

ROOT = Path(__file__).resolve().parents[2]


def package_module():
    spec = importlib.util.spec_from_file_location(
        "netfix_package", ROOT / "netfix/tools/package.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_product_names_and_package_name_do_not_collide_with_upstream():
    package = package_module()
    names = package.product()
    assert names["name"] and names["name_zh"] and names["package"]
    upstream, ours = package.versions()
    name = package.package_name(names, upstream, ours)
    sys.path.insert(0, str(ROOT / "tools"))
    from game_profiles import release_name

    assert name != release_name(f"v{upstream}") and not name.startswith("Isaac-LAN-")
    assert name == f"Isaac-Seamless-Coop-v{upstream}-windows-x86"


def test_notice_repeats_the_required_notice():
    package = package_module()
    license_text = (ROOT / "LICENSE").read_text(encoding="utf-8")
    notice_lines = package.required_notice(license_text)
    assert notice_lines == ["Required Notice: Copyright (c) 2026 Isaac LAN contributors"]
    names = package.product()
    text = package.notice(names, "0.13.1", "10", license_text)
    assert notice_lines[0] in text and "It may not be sold." in text


def test_shipped_switches_are_measured_ones_only():
    # netfix/netfix.product.ini: channel, victim_hits and victim_contact on, plus the display-only
    # switch ui (our menu screens) and the two local guards of the join path (steam_invites,
    # session_guard), Steam ICE, late host input sampling and negotiated WAN transport.
    source = (ROOT / "netfix/netfix.product.ini").read_text(encoding="utf-8")
    pairs = dict(re.findall(r"^([a-z_]+) = (true|false)$", source, re.MULTILINE))
    assert pairs == {
        "channel": "true",
        "victim_hits": "true",
        "victim_contact": "true",
        "ui": "true",
        "steam_invites": "true",
        "session_guard": "true",
        "steam_ice": "true",
        "host_half_input": "true",
        "wan_transport": "true",
    }


def test_product_flag_reaches_only_the_shipped_engine_targets():
    build = (ROOT / "netfix/build.cmake").read_text(encoding="utf-8")
    defined = re.findall(r"target_compile_definitions\((\w+) PRIVATE NETFIX_PRODUCT=1\)", build)
    assert sorted(defined) == ["isaac_lan_loader", "isaac_lan_probe", "netfix_loader_product_test"]
    upstream = (ROOT / "CMakeLists.txt").read_text(encoding="utf-8")
    assert "NETFIX_PRODUCT" not in upstream
