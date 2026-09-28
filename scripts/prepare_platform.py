#!/usr/bin/env python3
"""Applies Portainer Manager customisations to the toolchain-generated platform folders.

Run after:

    flutter create --platforms=android,ios --org dev.jugal --project-name ptmanager .

The script is idempotent: running it twice produces the same files, so it is
safe to re-run after a Flutter upgrade regenerates platform files.
"""

from __future__ import annotations

import plistlib
import re
import sys
from pathlib import Path

# Short enough to fit under a home-screen icon; the app itself says
# "Portainer Manager".
APP_LABEL = "PTR Manager"
ORG = "dev.jugal"
APPLICATION_ID = "dev.jugal.ptmanager"
MIN_ANDROID_SDK = "26"
IOS_DEPLOYMENT_TARGET = "15.0"

NETWORK_SECURITY_CONFIG = """<?xml version="1.0" encoding="utf-8"?>
<!-- Portainer Manager talks to a user-specified self-hosted Portainer.
     Such servers are frequently reachable only over plain HTTP on a LAN, so
     cleartext is permitted here instead of a blanket usesCleartextTraffic
     attribute. Every request goes to the single server the user configured. -->
<network-security-config>
    <base-config cleartextTrafficPermitted="true">
        <trust-anchors>
            <certificates src="system" />
            <certificates src="user" />
        </trust-anchors>
    </base-config>
</network-security-config>
"""

IC_LAUNCHER_BACKGROUND = """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#0E2A47</color>
</resources>
"""

IC_LAUNCHER_FOREGROUND = """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:fillColor="#5CB8FF" android:pathData="M36,62 h36 v10 h-36 z" />
    <path android:fillColor="#9AD4FF" android:pathData="M40,49 h28 v10 h-28 z" />
    <path android:fillColor="#D6EEFF" android:pathData="M44,36 h20 v10 h-20 z" />
    <path android:fillColor="#0E2A47" android:pathData="M41,65 h2 v4 h-2 z M47,65 h2 v4 h-2 z M53,65 h2 v4 h-2 z M59,65 h2 v4 h-2 z M65,65 h2 v4 h-2 z" />
</vector>
"""

ADAPTIVE_ICON = """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@drawable/ic_launcher_foreground" />
</adaptive-icon>
"""


def log(message: str) -> None:
    print(f"[prepare_platform] {message}")


def write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists() and path.read_text(encoding="utf-8") == content:
        return
    path.write_text(content, encoding="utf-8")
    log(f"wrote {path}")


def patch_android(root: Path) -> None:
    app = root / "android" / "app"
    if not app.exists():
        log("android/app not found; skipping Android platform patch")
        return

    manifest_path = app / "src" / "main" / "AndroidManifest.xml"
    if manifest_path.exists():
        manifest = manifest_path.read_text(encoding="utf-8")
        if "android.permission.INTERNET" not in manifest:
            manifest = manifest.replace(
                "<application",
                '    <uses-permission android:name="android.permission.INTERNET"/>\n'
                "    <uses-permission android:name=\"android.permission.ACCESS_NETWORK_STATE\"/>\n\n"
                "    <application",
                1,
            )
        manifest = re.sub(
            r'android:label="[^"]*"',
            f'android:label="{APP_LABEL}"',
            manifest,
            count=1,
        )
        if "networkSecurityConfig" not in manifest:
            manifest = manifest.replace(
                'android:label="{}"'.format(APP_LABEL),
                'android:label="{}"\n        android:networkSecurityConfig="@xml/network_security_config"'.format(
                    APP_LABEL
                ),
                1,
            )
        manifest_path.write_text(manifest, encoding="utf-8")
        log(f"patched {manifest_path}")
    else:
        log("AndroidManifest.xml not found; skipping manifest patch")

    res = app / "src" / "main" / "res"
    write(res / "xml" / "network_security_config.xml", NETWORK_SECURITY_CONFIG)
    write(res / "values" / "ic_launcher_background.xml", IC_LAUNCHER_BACKGROUND)
    write(res / "drawable" / "ic_launcher_foreground.xml", IC_LAUNCHER_FOREGROUND)
    write(res / "mipmap-anydpi-v26" / "ic_launcher.xml", ADAPTIVE_ICON)
    write(res / "mipmap-anydpi-v26" / "ic_launcher_round.xml", ADAPTIVE_ICON)

    gradle = app / "build.gradle.kts"
    if gradle.exists():
        text = gradle.read_text(encoding="utf-8")
        text = re.sub(
            r"applicationId\s*=\s*\"[^\"]*\"",
            f'applicationId = "{APPLICATION_ID}"',
            text,
            count=1,
        )
        text = re.sub(
            r"minSdk\s*=\s*flutter\.minSdkVersion",
            f"minSdk = {MIN_ANDROID_SDK}",
            text,
            count=1,
        )
        gradle.write_text(text, encoding="utf-8")
        log(f"patched {gradle}")
    else:
        log("android/app/build.gradle.kts not found; skipping Gradle patch")


def patch_ios(root: Path) -> None:
    ios = root / "ios"
    if not ios.exists():
        log("ios/ not found; skipping iOS platform patch")
        return

    plist_path = ios / "Runner" / "Info.plist"
    if plist_path.exists():
        with plist_path.open("rb") as handle:
            info = plistlib.load(handle)
        info["CFBundleDisplayName"] = APP_LABEL
        info["CFBundleName"] = APP_LABEL
        info.pop("UIRequiresFullScreen", None)
        orientations = [
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationPortraitUpsideDown",
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
        ]
        info["UISupportedInterfaceOrientations~ipad"] = orientations
        # iOS 14+ asks before an app talks to a LAN address; explain why.
        info["NSLocalNetworkUsageDescription"] = (
            "Portainer Manager connects to the Portainer server on your local network."
        )
        with plist_path.open("wb") as handle:
            plistlib.dump(info, handle)
        log(f"patched {plist_path}")
    else:
        log("ios/Runner/Info.plist not found; skipping Info.plist patch")

    framework_plist = ios / "Flutter" / "AppFrameworkInfo.plist"
    if framework_plist.exists():
        with framework_plist.open("rb") as handle:
            info = plistlib.load(handle)
        info["MinimumOSVersion"] = IOS_DEPLOYMENT_TARGET
        with framework_plist.open("wb") as handle:
            plistlib.dump(info, handle)
        log(f"patched {framework_plist}")

    podfile = ios / "Podfile"
    if podfile.exists():
        text = podfile.read_text(encoding="utf-8")
        text = re.sub(
            r"^#?\s*platform :ios, '[^']*'",
            f"platform :ios, '{IOS_DEPLOYMENT_TARGET}'",
            text,
            count=1,
            flags=re.MULTILINE,
        )
        podfile.write_text(text, encoding="utf-8")
        log(f"patched {podfile}")

    pbxproj = ios / "Runner.xcodeproj" / "project.pbxproj"
    if pbxproj.exists():
        text = pbxproj.read_text(encoding="utf-8")
        text = re.sub(
            r"IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+;",
            f"IPHONEOS_DEPLOYMENT_TARGET = {IOS_DEPLOYMENT_TARGET};",
            text,
        )
        pbxproj.write_text(text, encoding="utf-8")
        log(f"patched {pbxproj}")

    display_name = ios / "Runner" / "Base.lproj" / "Main.storyboard"
    if display_name.exists():
        text = display_name.read_text(encoding="utf-8")
        text = text.replace('title="ptmanager"', f'title="{APP_LABEL}"')
        display_name.write_text(text, encoding="utf-8")


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    log(f"project root: {root}")
    patch_android(root)
    patch_ios(root)
    log("done")
    return 0


if __name__ == "__main__":
    sys.exit(main())
