#!/usr/bin/env python3
"""Builds and installs the command apps listed in commands.json.

Each command is its own tiny app, so Spotlight shows it with its own icon. The apps have no
window or Dock icon; macOS starts one when its action runs and stops it when idle.

    Commands/build.py            build, install and register every command
    Commands/build.py --no-install

Signs with DEVELOPMENT_TEAM from LocalConfig.xcconfig, or the installed MacTools' team (team
signing is required for Spotlight to run an action) and XcodeGen on PATH or in ~/.local/share/xcodegen-*.
"""
import glob
import json
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HERE = os.path.join(ROOT, "Commands")
WORK = os.path.join(ROOT, "build", "commands")
# ".noindex" keeps the apps out of Spotlight's file results; only their actions should show.
INSTALL = os.path.expanduser("~/Library/Application Support/MacTools/Commands.noindex")
LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/"
              "LaunchServices.framework/Versions/A/Support/lsregister")
SUBTITLE = "Commands"  # the app name Spotlight shows under each command


def local_config():
    values = {}
    with open(os.path.join(ROOT, "LocalConfig.xcconfig")) as config:
        for line in config:
            match = re.match(r"\s*(DEVELOPMENT_TEAM|BUNDLE_IDENTIFIER_PREFIX)\s*=\s*(\S+)", line)
            if match:
                values[match.group(1)] = match.group(2)
    # A placeholder team ("-" for ad-hoc) can't sign an app Spotlight will run: fall back to the
    # team of the installed MacTools, which must be team-signed for its own actions to run.
    if values.get("DEVELOPMENT_TEAM", "-") in ("-", ""):
        info = subprocess.run(["codesign", "-dv", "/Applications/MacTools.app"], capture_output=True, text=True).stderr
        match = re.search(r"TeamIdentifier=(\w+)", info)
        if match and match.group(1) != "not":
            values["DEVELOPMENT_TEAM"] = match.group(1)
    # The commands sit under the installed MacTools' identifier, e.g. cc.ggbond.mactools.command.quit-app.
    installed = subprocess.run(["defaults", "read", "/Applications/MacTools.app/Contents/Info.plist",
                                "CFBundleIdentifier"], capture_output=True, text=True).stdout.strip()
    if installed.endswith(".mactools"):
        values["BUNDLE_IDENTIFIER_PREFIX"] = installed[: -len(".mactools")]
    if values.get("DEVELOPMENT_TEAM", "-") in ("-", ""):
        sys.exit("Set DEVELOPMENT_TEAM in LocalConfig.xcconfig: Spotlight only runs actions from team-signed apps")
    return values


def xcodegen():
    found = shutil.which("xcodegen") or next(iter(sorted(glob.glob(
        os.path.expanduser("~/.local/share/xcodegen-*/xcodegen/bin/xcodegen")))), None)
    if not found:
        sys.exit("XcodeGen not found")
    return found


def target_name(command):
    return re.sub(r"[^A-Za-z0-9]", "", command["title"])


def main():
    install = "--no-install" not in sys.argv
    config = local_config()
    commands = json.load(open(os.path.join(HERE, "commands.json")))
    os.makedirs(WORK, exist_ok=True)

    renderer = os.path.join(WORK, "render-icon")
    subprocess.run(["swiftc", "-O", "-o", renderer, os.path.join(HERE, "render-icon.swift")], check=True)

    targets = {}
    for command in commands:
        iconset = os.path.join(WORK, "icons", command["id"], "AppIcon.iconset")
        shutil.rmtree(iconset, ignore_errors=True)
        subprocess.run([renderer, command["symbol"], *command["colors"], iconset], check=True)
        icns = os.path.join(WORK, "icons", command["id"], "AppIcon.icns")
        subprocess.run(["iconutil", "-c", "icns", iconset, "-o", icns], check=True)
        targets[target_name(command)] = {
            "type": "application",
            "platform": "macOS",
            "deploymentTarget": "27.0",
            "sources": [
                {"path": os.path.join(HERE, "Shared")},
                {"path": os.path.join(HERE, "Intents", command["intent"] + ".swift")},
                {"path": icns, "buildPhase": "resources"},
            ],
            "info": {
                "path": os.path.join(WORK, "plists", command["id"] + ".plist"),
                "properties": {
                    "CFBundleDisplayName": SUBTITLE,
                    "CFBundleName": SUBTITLE,
                    "CFBundleIconFile": "AppIcon",
                    "CFBundleShortVersionString": "1.0",
                    "CFBundleVersion": "1",
                    "LSUIElement": True,
                    "LSApplicationCategoryType": "public.app-category.utilities",
                },
            },
            "settings": {"base": {
                "PRODUCT_NAME": command["title"],
                "PRODUCT_BUNDLE_IDENTIFIER": f"{config['BUNDLE_IDENTIFIER_PREFIX']}.mactools.command.{command['id']}",
                "SWIFT_VERSION": "6.0",
                "MACOSX_DEPLOYMENT_TARGET": "27.0",
                "DEVELOPMENT_TEAM": config["DEVELOPMENT_TEAM"],
                "CODE_SIGN_STYLE": "Manual",
                "CODE_SIGN_IDENTITY": "Apple Development",
                "ENABLE_HARDENED_RUNTIME": "NO",
                "GENERATE_INFOPLIST_FILE": "NO",
            }},
        }

    spec = os.path.join(WORK, "project.yml")
    with open(spec, "w") as file:
        json.dump({"name": "Commands", "options": {"createIntermediateGroups": True}, "targets": targets}, file, indent=2)
    subprocess.run([xcodegen(), "generate", "--spec", spec, "--project", WORK, "--quiet"], check=True)

    built = os.path.join(WORK, "Build", "Products", "Release")
    for name in targets:
        subprocess.run(["xcodebuild", "-quiet", "-project", os.path.join(WORK, "Commands.xcodeproj"),
                        "-scheme", name, "-configuration", "Release", "-derivedDataPath", WORK, "build"], check=True)

    if not install:
        print(f"Built {len(targets)} command apps in {built}")
        return
    os.makedirs(INSTALL, exist_ok=True)
    wanted = {command["title"] + ".app" for command in commands}
    for existing in os.listdir(INSTALL):
        # A command removed from the list goes, so Spotlight stops offering it.
        if existing.endswith(".app") and existing not in wanted:
            path = os.path.join(INSTALL, existing)
            subprocess.run([LSREGISTER, "-u", path], check=False)
            shutil.rmtree(path)
    for command in commands:
        app = command["title"] + ".app"
        destination = os.path.join(INSTALL, app)
        shutil.rmtree(destination, ignore_errors=True)
        subprocess.run(["ditto", os.path.join(built, app), destination], check=True)
        subprocess.run([LSREGISTER, "-f", destination], check=True)
        print(f"Installed {app}")


if __name__ == "__main__":
    main()
