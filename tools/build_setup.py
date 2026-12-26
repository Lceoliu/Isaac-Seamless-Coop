"""Wrap the already verified dual-backend ZIP; no downloads, no admin elevation."""

import argparse
import os
from pathlib import Path
import subprocess


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("archive", type=Path)
    args = cli.parse_args()
    archive = args.archive.resolve(strict=True)
    exe = archive.with_name(archive.stem + "-Setup.exe")
    csc = Path(os.environ["SystemRoot"]) / "Microsoft.NET/Framework/v4.0.30319/csc.exe"
    package = Path(__file__).resolve().parents[1] / "package"
    subprocess.run(
        [
            str(csc),
            "/nologo",
            "/codepage:65001",
            "/platform:anycpu",
            "/target:winexe",
            "/win32icon:" + str(package / "Setup.ico"),
            "/win32manifest:" + str(package / "Setup.manifest"),
            "/r:System.Drawing.dll",
            "/r:System.Web.Extensions.dll",
            "/r:System.Windows.Forms.dll",
            "/r:System.IO.Compression.dll",
            "/r:System.IO.Compression.FileSystem.dll",
            "/resource:" + str(archive) + ",Payload.zip",
            "/out:" + str(exe),
            str(package / "Setup.cs"),
            str(package / "OnlineUpdate.cs"),
            str(package / "InstallerHome.cs"),
        ],
        check=True,
    )
    print(exe)


if __name__ == "__main__":
    main()
