#!/usr/bin/env python3
"""Package matching build outputs; optionally sign and notarize downloads."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import zipfile
from urllib.parse import quote

from build_component import alp_sources, verify_alp_package, verify_package

ROOT = Path(__file__).resolve().parent
BUILD = ROOT / "build"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(*args):
    subprocess.run([str(a) for a in args], check=True)


def signing_identity(keychain, name):
    result = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning", str(keychain)],
                            check=True, capture_output=True, text=True)
    for line in result.stdout.splitlines():
        match = re.search(r'\b([0-9A-F]{40})\s+"([^"]+)"', line)
        if match and match[2] == name:
            return match[1]
    raise ValueError("Configured Developer ID identity is not valid in the release keychain")


def archive(folder, target):
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as output:
        for path in sorted(folder.rglob("*")):
            if path.is_symlink():
                raise ValueError(f"Unexpected package symlink: {path}")
            if path.is_file():
                output.write(path, path.relative_to(folder))


def copy_source_folders(kit, folders):
    # Include new source while excluding ignored fixture data and local caches.
    names = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *folders],
        cwd=ROOT, text=True).split("\0")
    for name in sorted(set(names) - {""}):
        source = ROOT / name
        if source.is_symlink():
            raise ValueError(f"Unexpected source symlink: {name}")
        if not source.is_file():
            continue
        target = kit / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)



def portable_document_links(kit, source_ref):
    # Maintainer-only files stay in the repository. Downloads link to the
    # matching public revision while keeping included integration docs local.
    source_url = "https://github.com/KyleKincer/4d-accessibility/blob/" + source_ref + "/"
    for doc in [*kit.joinpath("skills").rglob("*.md"), *kit.joinpath("tests/native-messages").rglob("*.md")]:
        def link(match):
            value = match[1]
            if re.match(r"\w+://", value) or value.startswith("mailto:"):
                return match[0]
            target, separator, anchor = value.partition("#")
            if not target:
                return match[0]
            resolved = (doc.parent / target).resolve()
            if not resolved.is_relative_to(kit.resolve()):
                raise ValueError(f"Document link leaves the kit: {doc.relative_to(kit)} -> {value}")
            if resolved.exists():
                return match[0]
            relative = resolved.relative_to(kit.resolve())
            if not (ROOT / relative).is_file():
                raise ValueError(f"Missing source document: {relative}")
            return "](" + source_url + quote(relative.as_posix()) + separator + anchor + ")"
        doc.write_text(re.sub(r"\]\(([^)]+)\)", link, doc.read_text()))


def verify_inputs():
    version = (ROOT / "VERSION").read_text().strip()
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError("Invalid VERSION")
    native = json.loads((BUILD / "build-report.json").read_text())
    component = json.loads((BUILD / "component-build-report.json").read_text())
    plugin = BUILD / "AccessibilityBridge.bundle"
    package = BUILD / "AccessibilityBridge.4dbase"
    verify_package(package)
    info = plistlib.loads((plugin / "Contents/Info.plist").read_bytes())
    if not component.get("passed") or native["version"] != version or component["version"] != version or info["CFBundleVersion"] != version:
        raise ValueError("Build outputs do not match VERSION")
    binary = plugin / "Contents/MacOS/AccessibilityBridge"
    if sha(binary) != native["binary_sha256"] or sha(binary) != component["native_sha256"]:
        raise ValueError("Native build differs from the component's dependency")
    architectures = subprocess.check_output(["xcrun", "lipo", "-archs", str(binary)], text=True).split()
    if set(architectures) != {"arm64", "x86_64"}:
        raise ValueError("Native plugin must contain both supported architectures")
    for report in [native, component]:
        for relative, digest in report["sources_sha256"].items():
            if sha(ROOT / relative) != digest:
                raise ValueError(f"Source changed since build: {relative}")
    for relative, digest in component["package_sha256"].items():
        if sha(package / relative) != digest:
            raise ValueError(f"Component changed since build: {relative}")
    return version, plugin, package


def verify_alp(version):
    """The AreaList Pro adapter built from this source, or None when none was built here.

    Building it needs the licensed AreaList Pro plugin, so only a Mac that has it can. A build
    that does not match this version or source fails rather than being left out quietly."""
    package = BUILD / "AccessibilityBridge_ALP.4dbase"
    report_path = BUILD / "alp-component-build-report.json"
    if not package.exists() and not report_path.exists():
        return None
    report = json.loads(report_path.read_text())
    if not report.get("passed") or report.get("version") != version:
        raise ValueError("AreaList Pro adapter build does not match VERSION")
    expected = {str(p.relative_to(ROOT)): sha(p) for p in alp_sources()}
    if report.get("sources_sha256") != expected:
        raise ValueError("Source changed since the AreaList Pro adapter was built")
    for relative, digest in report["package_sha256"].items():
        if sha(package / relative) != digest:
            raise ValueError(f"AreaList Pro adapter changed since build: {relative}")
    verify_alp_package(package)
    return package


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sign", help="Developer ID Application identity; requires --keychain and --notary-profile")
    parser.add_argument("--keychain", type=Path)
    parser.add_argument("--notary-profile")
    parser.add_argument("--require-area-list", action="store_true",
                        help="Fail unless the AreaList Pro adapter was built for this source (python3 build_component.py ... --area-list)")
    args = parser.parse_args()
    if any([args.sign, args.keychain, args.notary_profile]) and not all([args.sign, args.keychain, args.notary_profile]):
        parser.error("Signing requires all three signing options")
    version, plugin, component = verify_inputs()
    area_list = verify_alp(version)
    if args.require_area_list and area_list is None:
        parser.error("No AreaList Pro adapter for this source: build it with build_component.py --area-list on a Mac with AreaList Pro")
    identity = signing_identity(args.keychain, args.sign) if args.sign else None
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="release-", dir=BUILD) as temporary:
        stage = Path(temporary)
        kit = stage / "kit"
        kit.mkdir()
        shutil.copytree(plugin, kit / "Plugins/AccessibilityBridge.bundle")
        shutil.copytree(component, kit / "Components/AccessibilityBridge.4dbase")
        if area_list:
            shutil.copytree(area_list, kit / "Components/AccessibilityBridge_ALP.4dbase")
        copy_source_folders(kit, ["host", "skills", "validation", "tests/native-messages"])
        for name in ["install_host_methods.py", "inspect_ax.py", "inventory_forms.py", "LICENSE", "VERSION"]:
            shutil.copy2(ROOT / name, kit / name)
        (kit / "tests").mkdir(exist_ok=True)
        shutil.copy2(ROOT / "tests/mac_ax.py", kit / "tests/mac_ax.py")
        notices = kit / "Components/AccessibilityBridge.4dbase/Resources"
        notices.mkdir(exist_ok=True)
        shutil.copy2(ROOT / "LICENSE", notices / "LICENSE")
        shutil.copy2(ROOT / "vendor/4DPluginAPI/LICENSE.md", kit / "4D-SDK-LICENSE.md")
        (kit / "README.md").write_text(
            f"# 4D Accessibility {version}\n\n"
            "Read `skills/4d-accessibility/references/STATUS.md` for supported form families, tested platforms and known limits.\n\n"
            "1. Close the entire 4D host. Copy the included `Plugins/AccessibilityBridge.bundle` and "
            "`Components/AccessibilityBridge.4dbase` beside your application's `Project` folder.\n"
            + ("   For AreaList Pro areas, also copy `Components/AccessibilityBridge_ALP.4dbase`. It needs the AreaList Pro plugin, which is not included.\n" if area_list else "") +
            "2. Run `python3 install_host_methods.py --project-dir /path/to/MyApp/Project --form Customer --dry-run`, then repeat without `--dry-run`. Add `--area-list` for AreaList Pro. "
            "Use the same `--compiler-method` as earlier installations.\n"
            "3. Reopen 4D and follow `skills/4d-accessibility/references/AREA-INTEGRATION.md` for optional central configuration and live validation. Existing form methods need no startup/shutdown hooks.\n\n"
            + ("Developer ID signed and submitted for notarization by the release workflow.\n" if args.sign else
               "Development build: ad hoc signed, not notarized. Do not treat this artifact as a production release.\n"))
        source_ref = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        portable_document_links(kit, source_ref)
        if args.sign:
            signed = [kit / "Components/AccessibilityBridge.4dbase/Libraries/lib4d-arm64.dylib", kit / "Plugins/AccessibilityBridge.bundle"]
            if area_list:
                signed.append(kit / "Components/AccessibilityBridge_ALP.4dbase/Libraries/lib4d-arm64.dylib")
            for path in signed:
                run("codesign", "--force", "--timestamp", "--options", "runtime", "--keychain", args.keychain, "--sign", identity, path)
                run("codesign", "--verify", "--strict", path)
        manifest = {
            "version": version, "architectures": ["arm64", "x86_64"],
            "signing": "Developer ID" if args.sign else "ad hoc; not notarized",
            "files": {str(p.relative_to(kit)): sha(p) for p in sorted(kit.rglob("*")) if p.is_file()},
        }
        (kit / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        full = dist / f"4d-accessibility-{version}-macos.zip"
        component_zip = dist / "4d-accessibility.zip"
        archive(kit, full)
        # 4D's Dependency Manager takes this file as one component: only the bridge's own.
        with tempfile.TemporaryDirectory(prefix="component-", dir=BUILD) as only:
            shutil.copytree(kit / "Components/AccessibilityBridge.4dbase", Path(only) / "AccessibilityBridge.4dbase")
            archive(Path(only), component_zip)
        outputs = [full, component_zip]
        if area_list:
            area_list_zip = dist / f"4d-accessibility-area-list-{version}-macos.zip"
            with tempfile.TemporaryDirectory(prefix="area-list-", dir=BUILD) as only:
                shutil.copytree(kit / "Components/AccessibilityBridge_ALP.4dbase", Path(only) / "AccessibilityBridge_ALP.4dbase")
                archive(Path(only), area_list_zip)
            outputs.append(area_list_zip)
        if args.sign:
            dmg = dist / f"4d-accessibility-{version}-macos.dmg"
            run("hdiutil", "create", "-ov", "-format", "UDZO", "-volname", "4D Accessibility", "-srcfolder", kit, dmg)
            run("codesign", "--timestamp", "--keychain", args.keychain, "--sign", identity, dmg)
            # Submit every download first, so Apple notarizes them together, then wait for each.
            # A slow notary queue can take longer than a single default wait.
            notary = ["--keychain-profile", args.notary_profile, "--keychain", str(args.keychain), "--output-format", "json"]
            submissions = {}
            for path in [*outputs, dmg]:
                result = subprocess.run(["xcrun", "notarytool", "submit", str(path), *notary], capture_output=True, text=True)
                if result.returncode:
                    raise RuntimeError(f"Notarization submission failed for {path.name}: {result.stdout.strip()} {result.stderr.strip()}")
                submissions[path] = json.loads(result.stdout)["id"]
                print(f"Submitted {path.name} for notarization: {submissions[path]}", flush=True)
            for path, submission in submissions.items():
                result = subprocess.run(["xcrun", "notarytool", "wait", submission, "--timeout", "45m", *notary], capture_output=True, text=True)
                response = json.loads(result.stdout) if result.stdout.strip().startswith("{") else {}
                if result.returncode or response.get("status") != "Accepted":
                    raise RuntimeError(f"Notarization of {path.name} ({submission}) ended {response.get('status') or 'without a status'}: "
                                       f"{response.get('message', '')} {result.stderr.strip()}")
                print(f"Notarized {path.name}", flush=True)
            run("xcrun", "stapler", "staple", dmg)
            run("xcrun", "stapler", "validate", dmg)
            outputs.append(dmg)
        (dist / "SHA256SUMS").write_text("".join(f"{sha(p)}  {p.name}\n" for p in outputs))
    print(f"Packaged {len(outputs)} downloads in {dist}")


if __name__ == "__main__":
    main()
