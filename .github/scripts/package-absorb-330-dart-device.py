#!/usr/bin/env python3
"""Replace only the Flutter reader bundle in the pinned native device IPA."""

from copy import copy
import gzip
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import plistlib
import struct
import sys
import zipfile

BASELINE = "ff35807f11cf0f1fd25ff4205946683a6c3fc2e0"
SOURCE = "937e3880b9c8cd9cc32ca900d20349a5422f4813"
ZIP_SHA = "2501a7e5797c5751c936f2662815c5289225782d32501daa91abe493ac5b1aa1"
IPA_SHA = "0a5d4d2e79208622d1a559fed2cffbe59a5bdd514f8e80d7cf74132ee11166dc"
ICON_SHA = "80cf25b62ffa035c771ac4fa2c8a25ec4d6a8ea1bde0445e678e9ff207207ad3"
BASELINE_IPA = "Absorb-Duo-Read-Along-Capture-1.15.1-329-Device-Diagnostic.ipa"
IPA = "Absorb-Duo-Read-Along-Classic-1.15.1-330.ipa"
APP = "Payload/Runner.app/"
FRAMEWORK = APP + "Frameworks/App.framework/"
ASSETS = FRAMEWORK + "flutter_assets/"
MATERIAL_FONT = "fonts/MaterialIcons-Regular.otf"
BUNDLE = "com.gibby503.absorbduo"


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def verify_macho(data, file_type, sdk_version=None):
    """Validate the one iOS device arm64 slice and return its linked dylibs."""
    if data[:4] == bytes.fromhex("cafebabe"):
        count, cpu, _, start, length, _ = struct.unpack_from(">6I", data, 4)
        assert count == 1 and cpu == 0x100000C
        data = data[start : start + length]
    magic, cpu, _, kind, command_count, _, _, _ = struct.unpack_from("<8I", data)
    assert (magic, cpu, kind) == (0xFEEDFACF, 0x100000C, file_type)
    offset = 32
    builds, libraries = [], []
    for _ in range(command_count):
        command, size = struct.unpack_from("<2I", data, offset)
        assert size >= 8 and offset + size <= len(data)
        if command == 0x32:  # LC_BUILD_VERSION, where 2 is iOS device.
            builds.append(struct.unpack_from("<3I", data, offset + 8))
        if command in (0x0C, 0x0D, 0x80000018, 0x8000001C, 0x8000001F):
            start = offset + struct.unpack_from("<I", data, offset + 8)[0]
            assert offset < start < offset + size
            libraries.append((command, data[start : offset + size].split(b"\0")[0]))
        offset += size
    assert len(builds) == 1 and builds[0][0] == 2, builds
    if sdk_version is not None:
        assert builds[0][2] == sdk_version, builds
    return builds[0][1], libraries


def verify_baseline(artifact):
    assert sha256(artifact.read_bytes()) == ZIP_SHA
    with zipfile.ZipFile(artifact) as archive:
        assert f"Source commit: {BASELINE}\n" in archive.read("build-info.txt").decode()
        assert archive.read(BASELINE_IPA + ".sha256").split()[0].decode() == IPA_SHA
        ipa = archive.read(BASELINE_IPA)
    assert sha256(ipa) == IPA_SHA
    return zipfile.ZipFile(BytesIO(ipa))


def verify_bundle(package, version):
    info = plistlib.loads(package.read(APP + "Info.plist"))
    expected = {
        "CFBundleIdentifier": BUNDLE,
        "CFBundleDisplayName": "Absorb Duo",
        "CFBundleShortVersionString": "1.15.1",
        "CFBundleVersion": version,
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "MinimumOSVersion": "15.0",
        "DTSDKName": "iphoneos27.1",
    }
    assert all(info.get(key) == value for key, value in expected.items()), info
    widget_path = APP + "PlugIns/NowPlayingWidgetExtension.appex/"
    widget = plistlib.loads(package.read(widget_path + "Info.plist"))
    assert widget["CFBundleIdentifier"] == BUNDLE + ".NowPlayingWidget"
    assert sha256(package.read(APP + "AppIcon60x60@2x.png")) == ICON_SHA
    assert APP + "_CodeSignature/CodeResources" not in package.namelist()
    assert not any(name.endswith("/embedded.mobileprovision") for name in package.namelist())
    runner = package.read(APP + info["CFBundleExecutable"])
    assert b"com.absorb.reader-hinge" in runner
    verify_macho(runner, 2, 0x1B0100)
    verify_macho(package.read(widget_path + widget["CFBundleExecutable"]), 2, 0x1B0100)
    return info


def dart_replacements(baseline, framework):
    original = baseline.read(FRAMEWORK + "App")
    updated = (framework / "App").read_bytes()
    assert verify_macho(original, 6) == verify_macho(updated, 6)
    assert sha256(original) != sha256(updated)
    for label in ("Start Read Along size capture", "Copy Read Along size capture"):
        assert label.encode() in updated or label.encode("utf-16-le") in updated, label
    for marker in ("classic-range", "absorb-ra-spoken", "com.absorb.reader-hinge",
                   "ereader_show_cover_when_folded"):
        assert marker.encode() in updated or marker.encode("utf-16-le") in updated, marker
    for marker in (b"DuoLaunchTrace", b"duo-launch-trace", b"ABSORB_DUO_LAUNCH_TRACE"):
        assert marker not in updated, marker

    assert plistlib.loads((framework / "Info.plist").read_bytes()) == plistlib.loads(
        baseline.read(FRAMEWORK + "Info.plist")
    )
    fresh_assets = framework / "flutter_assets"
    original_names = {
        name[len(ASSETS) :] for name in baseline.namelist()
        if name.startswith(ASSETS) and not name.endswith("/")
    }
    fresh_names = {
        path.relative_to(fresh_assets).as_posix()
        for path in fresh_assets.rglob("*") if path.is_file()
    }
    assert fresh_names == original_names, fresh_names.symmetric_difference(original_names)
    for name in original_names - {MATERIAL_FONT, "NOTICES.Z", "NativeAssetsManifest.json"}:
        assert (fresh_assets / name).read_bytes() == baseline.read(ASSETS + name), name
    assert json.loads((fresh_assets / "NativeAssetsManifest.json").read_bytes()) == json.loads(
        baseline.read(ASSETS + "NativeAssetsManifest.json")
    )
    assert gzip.decompress((fresh_assets / "NOTICES.Z").read_bytes()) == gzip.decompress(
        baseline.read(ASSETS + "NOTICES.Z")
    )
    return {
        FRAMEWORK + "App": updated,
        ASSETS + MATERIAL_FONT: (fresh_assets / MATERIAL_FONT).read_bytes(),
    }


def create_ipa(baseline, replacements, output):
    dropped = {n for n in baseline.namelist() if n.startswith(FRAMEWORK + "_CodeSignature/")}
    with zipfile.ZipFile(output, mode="w") as target:
        for item in baseline.infolist():
            if item.filename not in dropped:
                data = replacements.get(item.filename)
                target.writestr(copy(item), baseline.read(item) if data is None else data)

    with zipfile.ZipFile(output) as target:
        assert target.testzip() is None
        assert set(target.namelist()) == set(baseline.namelist()) - dropped
        verify_bundle(target, "330")
        for name in target.namelist():
            data = replacements.get(name)
            assert target.read(name) == (baseline.read(name) if data is None else data), name


def copy_framework(artifact, framework):
    with verify_baseline(artifact) as baseline:
        verify_bundle(baseline, "329")
        prefix = FRAMEWORK
        for name in baseline.namelist():
            if name.startswith(prefix) and not name.endswith("/") and name != prefix + "App":
                relative = Path(name[len(prefix):])
                assert ".." not in relative.parts and not relative.is_absolute()
                file = framework / relative
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_bytes(baseline.read(name))


def main():
    if sys.argv[1] == "--copy-framework":
        copy_framework(Path(sys.argv[2]), Path(sys.argv[3]))
        return
    artifact, framework, output_dir = map(Path, sys.argv[1:])
    output_dir.mkdir(parents=True, exist_ok=True)
    output = output_dir / IPA
    with verify_baseline(artifact) as baseline:
        info = verify_bundle(baseline, "329")
        replacements = dart_replacements(baseline, framework)
        info["CFBundleVersion"] = "330"
        replacements[APP + "Info.plist"] = plistlib.dumps(info, fmt=plistlib.FMT_BINARY)
        create_ipa(baseline, replacements, output)

    checksum = sha256(output.read_bytes())
    (output_dir / (IPA + ".sha256")).write_text(f"{checksum}  {IPA}\n")
    receipt = (
        f"Source commit: {SOURCE}\nNative baseline: {BASELINE} (build 329)\n"
        f"Bundle: {BUNDLE}\nVersion: 1.15.1 (330)\nPlatform: iPhoneOS arm64\n"
        "SDK: iphoneos27.1 (native bundle, preserved byte for byte)\n"
        "Flutter release build: pinned Flutter 3.47.0 iOS kernel on Linux and Mac arm64 AOT target with Xcode 26.6 tools\n"
        "Minimum iOS: 15.0\n"
        f"Icon SHA-256: {ICON_SHA}\n"
        f"CI commit: {os.environ.get('GITHUB_SHA', 'local')}\n"
        f"GitHub package run: {os.environ.get('GITHUB_RUN_ID', 'local')}\n"
        "Coverage: compile and IPA verification only. No simulator pass or device validation for 330.\n"
        f"Bytes: {output.stat().st_size}\nIPA SHA-256: {checksum}\n"
    )
    (output_dir / "build-info.txt").write_text(receipt)
    print(receipt, end="")


if __name__ == "__main__":
    main()
