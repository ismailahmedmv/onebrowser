#!/usr/bin/env python3
"""Builds legal/app/licenses.json, the list behind Settings > About > Open-Source Licenses.

It joins two sources:
  - every Go module linked into the network engine (netcore/), found with
    `go list -deps` for each platform (so modules only the tests use stay out),
    with the LICENSE file from the module cache, plus the Go standard library
    and gomobile's runtime;
  - legal/sources/extra.json: everything else (blocklists, Tor and its libraries,
    app libraries), with texts in legal/sources/texts/. "versionFrom" names the
    project file, and the pattern in it, that a library's version is read from.

Run it after changing netcore/go.mod or the app's libraries, then commit the
result: python3 tools/build_licenses.py
`--check` writes nothing and fails if the committed file is out of date.

The LICENSE file isn't trusted blindly: every linked Go source file's header is
checked, and a GPL file in any of them stops the build.
"""
import hashlib
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NETCORE = os.path.join(ROOT, "netcore")
LEGAL = os.path.join(ROOT, "legal")
APP = os.path.join(LEGAL, "app")
SOURCES = os.path.join(LEGAL, "sources")
SELF_MODULE = "github.com/ismailahmedmv/onebrowser/netcore"
# gomobile links its own runtime into the library (not on Windows).
ALWAYS_GO = ["golang.org/x/mobile"]
# App platform -> (package, GOOS, GOARCH) builds. The Mac app shows the "ios" list.
TARGETS = {
    "ios": [(".", "ios", "arm64"), (".", "darwin", "arm64")],
    "android": [(".", "android", "arm64"), (".", "android", "arm"), (".", "android", "amd64")],
    "windows": [("./cmd/onecore-host", "windows", "amd64"), ("./cmd/onecore-host", "windows", "arm64")],
}

GPL_HEADER = re.compile(r"GNU (Affero )?General Public License", re.I)

LICENSE_FILES = re.compile(r"^(licen[cs]e|copying)(\.(md|txt))?$", re.I)


def go(*args, env=None):
    return subprocess.run(
        ["go", *args], cwd=NETCORE, check=True, capture_output=True, text=True,
        env={**os.environ, **(env or {})},
    ).stdout


def classify(text):
    t = " ".join(text.split())
    head = t[:300]
    # Checked first: the MPL's own text names the GNU licences.
    if "Mozilla Public License Version 2.0" in t:
        return "MPL-2.0"
    if "GNU GENERAL PUBLIC LICENSE" in t.upper() or "GNU General Public License" in t:
        if "Lesser" in t or "LGPL" in t:
            return "LGPL-3.0 with linking exception" if "exception" in t.lower() else "LGPL-3.0"
        return "GPL-3.0-or-later" if "version 3" in t else "GPL"
    if "Apache License" in head and "Version 2.0" in head:
        return "Apache-2.0"
    if "Apache License" in t and "MIT" in t:
        return "MIT and Apache-2.0"
    if "CC0 1.0 Universal" in t:
        return "CC0-1.0"
    if "BSD Zero Clause" in t:
        return "0BSD"
    if "Permission is hereby granted, free of charge" in t:
        return "MIT"
    if "Redistribution and use in source and binary forms" in t:
        return "BSD-3-Clause" if "Neither the name" in t or "neither the name" in t.lower() else "BSD-2-Clause"
    if "Permission to use, copy, modify, and/or distribute" in t:
        return "ISC"
    return "See license text"


def module_license(directory):
    for name in sorted(os.listdir(directory)):
        if LICENSE_FILES.match(name):
            with open(os.path.join(directory, name), encoding="utf-8", errors="replace") as f:
                return f.read()
    return None


def linked_gpl_packages(packages):
    """Module -> set of linked packages (relative) holding a file with a GPL header."""
    found = {}
    for module, files in packages.items():
        for relative, path in files:
            with open(path, encoding="utf-8", errors="replace") as f:
                if GPL_HEADER.search(f.read(4000)):
                    found.setdefault(module, set()).add(relative)
    return found


def go_entries():
    modules, platforms, packages = {}, {}, {}
    template = ("{{with .Module}}{{.Path}}|{{.Version}}|{{.Dir}}{{end}}|{{.ImportPath}}|{{.Dir}}|"
                "{{join .GoFiles \",\"}},{{join .CgoFiles \",\"}},{{join .SFiles \",\"}},{{join .CFiles \",\"}},{{join .HFiles \",\"}}")
    for platform, targets in TARGETS.items():
        for package, goos, goarch in targets:
            cgo = "0" if goos == "windows" else "1"
            out = go("list", "-deps", "-f", template, package,
                     env={"GOOS": goos, "GOARCH": goarch, "CGO_ENABLED": cgo})
            for line in out.splitlines():
                if line.startswith("|"):
                    continue  # the standard library
                path, version, directory, import_path, package_dir, files = line.split("|")
                if path == SELF_MODULE:
                    continue
                modules[path] = (version, directory)
                platforms.setdefault(path, set()).add(platform)
                relative = import_path[len(path):].strip("/")
                packages.setdefault(path, set()).update(
                    (relative, os.path.join(package_dir, name)) for name in files.split(",") if name)
    for path in ALWAYS_GO:
        # Downloads it if need be: nothing in the engine's own code brings it in.
        info = json.loads(go("mod", "download", "-json", path))
        modules[path] = (info["Version"], info["Dir"])
        platforms.setdefault(path, set()).update(("ios", "android"))

    gpl = linked_gpl_packages(packages)
    if gpl:
        sys.exit("GPL code would be linked into the apps, which their licence rules out: "
                 + "; ".join(f"{path} in {sorted(gpl[path])}" for path in sorted(gpl)))

    entries = []
    goroot = go("env", "GOROOT").strip()
    # No version: it's whichever Go the build machine has.
    with open(os.path.join(goroot, "LICENSE"), encoding="utf-8") as f:
        text = f.read()
    entries.append({"name": "The Go Programming Language", "license": classify(text), "url": "https://go.dev/",
                    "platforms": list(TARGETS), "text": text})
    for path in sorted(modules):
        version, directory = modules[path]
        text = module_license(directory)
        if text is None:
            sys.exit(f"No license file in {path} ({directory})")
        license_name = classify(text)
        url = "https://" + path if not path.startswith(("golang.org/x/", "google.golang.org/")) else "https://pkg.go.dev/" + path
        entries.append({"name": path, "version": version, "license": license_name, "url": url,
                        "platforms": [p for p in TARGETS if p in platforms[path]], "text": text})
    return entries


def version_from(name, source):
    path, pattern = source
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        match = re.search(pattern, f.read())
    if not match:
        sys.exit(f"{name}: no version found in {path}. If the library is gone or written another way there, "
                 "change its entry in legal/sources/extra.json.")
    return match.group(1)


def main():
    texts = {}

    def add_text(text):
        text = text.strip() + "\n"
        key = hashlib.sha256(text.encode()).hexdigest()[:12]
        texts[key] = text
        return key

    items = []
    with open(os.path.join(SOURCES, "extra.json"), encoding="utf-8") as f:
        for e in json.load(f):
            with open(os.path.join(SOURCES, "texts", e["text"]), encoding="utf-8") as t:
                item = {"name": e["name"]}
                if "versionFrom" in e:
                    item["version"] = version_from(e["name"], e["versionFrom"])
                items.append({**item, "license": e["license"], "url": e["url"],
                              "platforms": e["platforms"], "text": add_text(t.read())})
    for entry in go_entries():
        items.append({**entry, "text": add_text(entry["text"])})

    out = {"generatedBy": "tools/build_licenses.py", "items": items, "texts": texts}
    content = json.dumps(out, indent=1, ensure_ascii=False) + "\n"
    target = os.path.join(APP, "licenses.json")
    if "--check" in sys.argv[1:]:
        with open(target, encoding="utf-8") as f:
            if f.read() != content:
                sys.exit("legal/app/licenses.json is out of date: run python3 tools/build_licenses.py and commit it.")
        print("legal/app/licenses.json is up to date")
        return
    with open(target, "w", encoding="utf-8") as f:
        f.write(content)
    by_license = {}
    for i in items:
        by_license.setdefault(i["license"], []).append(i["name"])
    for lic, names in sorted(by_license.items()):
        print(f"{lic}: {len(names)}")
    for lic, names in sorted(by_license.items()):
        if ("GPL" in lic and "exception" not in lic) or lic == "See license text":
            for n in names:
                print(f"  check: {n} ({lic})")
    print(f"{len(items)} items, {len(texts)} distinct texts -> legal/app/licenses.json")


if __name__ == "__main__":
    main()
