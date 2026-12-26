"""Build the same .NET Framework update reader as Setup and exercise it without a network."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import zipfile

import pytest

ROOT = Path(__file__).resolve().parents[1]
pytestmark = pytest.mark.skipif(os.name != "nt", reason="Windows .NET Framework installer")


@pytest.fixture(scope="module")
def updater_reader(tmp_path_factory):
    directory = tmp_path_factory.mktemp("update-reader")
    driver = directory / "Verify.cs"
    driver.write_text(
        """
using System;
using System.IO;
internal static class Verify {
    static int Main(string[] args) {
        try {
            var release=OnlineUpdate.Parse(Setup.Parse(File.ReadAllText(args[0])));
            release.Verify(File.ReadAllBytes(args[1]));
            release.Stage(args[2]);
            return 0;
        } catch(InvalidDataException ex) {
            Console.Error.WriteLine(ex.Message);
            return 1;
        }
    }
}
""",
        encoding="utf8",
    )
    package = ROOT / "package"
    target = directory / "Verify.exe"
    compiler = Path(os.environ["SystemRoot"]) / "Microsoft.NET/Framework/v4.0.30319/csc.exe"
    subprocess.run(
        [
            compiler,
            "/nologo",
            "/codepage:65001",
            "/main:Verify",
            "/out:" + str(target),
            "/r:System.IO.Compression.dll",
            "/r:System.IO.Compression.FileSystem.dll",
            "/r:System.Drawing.dll",
            "/r:System.Web.Extensions.dll",
            "/r:System.Windows.Forms.dll",
            package / "OnlineUpdate.cs",
            package / "Setup.cs",
            package / "InstallerHome.cs",
            driver,
        ],
        check=True,
    )
    return target


@pytest.mark.parametrize("failure", ["none", "digest", "draft", "foreign", "version", "missing"])
def test_online_package_admission(tmp_path, updater_reader, failure):
    stem = "Isaac-Seamless-Coop-v1.3.2-windows-x86"
    trusted = tmp_path / "embedded"
    trusted.mkdir()
    local_script = trusted / "install.ps1"
    local_script.write_bytes(b"trusted")
    archive = tmp_path / "package.zip"
    with zipfile.ZipFile(archive, "w") as zip_file:
        release = {
            "version": "9.9.9" if failure == "version" else "1.3.2",
            "product": "foreign" if failure == "foreign" else "Isaac-Seamless-Coop",
        }
        zip_file.writestr(stem + "/payload.json", json.dumps({"format": 3, "release": release}))
        zip_file.writestr(stem + "/winmm.dll", b"loader")
        zip_file.writestr(stem + "/install.ps1", b"not allowed")
        zip_file.writestr(stem + "/../outside.txt", b"not allowed")
        for edition in ("repentance", "repentance_plus"):
            backend = "backends/" + edition + "/"
            (trusted / backend).mkdir(parents=True)
            for name in ("isaac_lan_probe.dll", "isaac_lan_check.exe", "payload.json"):
                if failure == "missing" and name == "isaac_lan_check.exe":
                    continue
                zip_file.writestr(stem + "/" + backend + name, b"fixture")
    manifest = tmp_path / "release.json"
    digest = "0" * 64 if failure == "digest" else hashlib.sha256(archive.read_bytes()).hexdigest()
    manifest.write_text(
        json.dumps(
            {
                "tag_name": "v1.3.2",
                "prerelease": False,
                "draft": failure == "draft",
                "assets": [
                    {
                        "id": 42,
                        "digest": "sha256:" + digest,
                        "size": archive.stat().st_size,
                        "name": stem + ".zip",
                    }
                ],
            }
        )
    )
    code = subprocess.run([updater_reader, manifest, archive, trusted]).returncode
    assert code == (0 if failure == "none" else 1)
    assert local_script.read_bytes() == b"trusted"
    assert not (tmp_path / "outside.txt").exists()
    if failure in ("draft", "digest"):
        assert not (trusted / "winmm.dll").exists()
    if failure == "none":
        assert (trusted / "backends/repentance_plus/isaac_lan_check.exe").read_bytes() == b"fixture"
