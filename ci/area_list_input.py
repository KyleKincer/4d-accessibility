#!/usr/bin/env python3
"""Carry the AreaList Pro adapter from a Mac that has AreaList Pro to the signed release build.

The adapter compiles only against the licensed AreaList Pro plugin, which no CI runner has and
this repository never holds. `ci/release.py` builds it on the maintainer's Mac and attaches it
to the release's draft as `area-list-input.zip`. The signed release workflow then fetches it,
checks it was built from the tagged source, and packages and signs it with everything else.

    python3 ci/area_list_input.py pack  OUTPUT.zip         # on the Mac, after build_component.py --area-list
    python3 ci/area_list_input.py fetch --tag vX.Y.Z       # in the workflow, with GH_TOKEN
    python3 ci/area_list_input.py remove --tag vX.Y.Z      # in the workflow, once packaged: delete that draft
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import urllib.error
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from build_component import BUILD, alp_sources, sha, verify_alp_package  # noqa: E402

ASSET = "area-list-input.zip"
PACKAGE = "AccessibilityBridge_ALP.4dbase"
REPORT = "alp-component-build-report.json"
REPOSITORY = os.environ.get("GITHUB_REPOSITORY", "KyleKincer/4d-accessibility")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def api(path, method="GET", data=None, accept="application/vnd.github+json", base="https://api.github.com"):
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if not token:
        raise SystemExit("Set GH_TOKEN")
    request = urllib.request.Request(path if path.startswith("http") else f"{base}{path}", method=method, data=data,
                                     headers={"Authorization": f"Bearer {token}", "Accept": accept,
                                              "X-GitHub-Api-Version": "2022-11-28"})
    if data is not None:
        request.add_header("Content-Type", "application/zip" if base != "https://api.github.com" else "application/json")
    try:
        # An asset download redirects to storage that refuses the token: follow it without one.
        with urllib.request.build_opener(NoRedirect).open(request, timeout=120) as response:
            body = response.read()
    except urllib.error.HTTPError as error:
        if error.code not in (301, 302, 307) or not error.headers.get("Location"):
            raise
        with urllib.request.urlopen(error.headers["Location"], timeout=120) as response:
            body = response.read()
    return json.loads(body) if accept.endswith("json") and body else body


def input_name(tag):
    return f"{tag} AreaList Pro input"


def input_tag(tag):
    """The input draft's own tag name. A draft creates no tag, and its own name keeps it apart
    from the release's preview and signed drafts, which use the release tag."""
    return f"area-list-input-{tag}"


def draft_for(tag):
    for page in range(1, 6):
        for release in api(f"/repos/{REPOSITORY}/releases?per_page=100&page={page}"):
            if release["tag_name"] == input_tag(tag) and release["draft"]:
                return release
    return None


def check_sources(report):
    expected = {str(p.relative_to(ROOT)): sha(p) for p in alp_sources()}
    if report.get("sources_sha256") != expected:
        raise SystemExit("The AreaList Pro adapter was built from other source than this checkout")


def pack(output):
    report = json.loads((BUILD / REPORT).read_text())
    if not report.get("passed"):
        raise SystemExit("The AreaList Pro adapter build did not pass")
    check_sources(report)
    verify_alp_package(BUILD / PACKAGE)
    output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.write(BUILD / REPORT, REPORT)
        for path in sorted((BUILD / PACKAGE).rglob("*")):
            if path.is_file():
                archive.write(path, Path(PACKAGE) / path.relative_to(BUILD / PACKAGE))
    print(f"Packed the AreaList Pro adapter: {output}")


def fetch(tag):
    release = draft_for(tag)
    asset = next((a for a in (release or {}).get("assets", []) if a["name"] == ASSET), None)
    if asset is None:
        raise SystemExit(f"No {ASSET} on a draft release for {tag}. Cut releases with ci/release.py on a Mac with "
                         "AreaList Pro: it builds the adapter and attaches it before pushing the tag.")
    data = api(asset["url"], accept="application/octet-stream")
    with tempfile.TemporaryDirectory() as temporary:
        archive_path = Path(temporary) / ASSET
        archive_path.write_bytes(data)
        with zipfile.ZipFile(archive_path) as archive:
            names = archive.namelist()
            if any(n.startswith("/") or ".." in Path(n).parts or not (n == REPORT or n.startswith(PACKAGE + "/")) for n in names):
                raise SystemExit(f"Unexpected entry in {ASSET}")
            archive.extractall(temporary)
        report = json.loads((Path(temporary) / REPORT).read_text())
        check_sources(report)
        verify_alp_package(Path(temporary) / PACKAGE)
        BUILD.mkdir(exist_ok=True)
        shutil.rmtree(BUILD / PACKAGE, ignore_errors=True)
        shutil.copytree(Path(temporary) / PACKAGE, BUILD / PACKAGE)
        shutil.copy2(Path(temporary) / REPORT, BUILD / REPORT)
    print(f"Fetched the AreaList Pro adapter for {tag}, built from this source")


def remove(tag):
    """Delete the input draft, once the signed draft holds every download."""
    release = draft_for(tag)
    if release is None:
        return
    if any(a["name"] != ASSET for a in release.get("assets", [])):
        raise SystemExit(f"The draft for {tag} holds more than {ASSET}; it is not this script's to delete")
    api(f"/repos/{REPOSITORY}/releases/{release['id']}", method="DELETE", accept="application/vnd.github+json")
    print(f"Deleted the input draft for {tag}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=("pack", "fetch", "remove"))
    parser.add_argument("output", nargs="?", type=Path)
    parser.add_argument("--tag")
    args = parser.parse_args(argv)
    if args.command == "pack":
        pack(args.output or ROOT / "dist" / ASSET)
    elif not args.tag:
        parser.error("--tag is required")
    elif args.command == "fetch":
        fetch(args.tag)
    else:
        remove(args.tag)


if __name__ == "__main__":
    main()
