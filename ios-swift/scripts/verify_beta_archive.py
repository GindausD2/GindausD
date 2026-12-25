"""Check archive metadata before handing a build to App Store Connect."""
import argparse
import plistlib
import re
from pathlib import Path

APP_IDS = {
    "Max": "com.gindausd.max",
    "MaxWatch": "com.gindausd.max.watch",
    "MaxMac": "com.gindausd.max.mac",
}
PROJECT_URL = "https://omcboajliacdnhrroijb.supabase.co"
PRODUCTION_API = f"{PROJECT_URL}/functions/v1/max-api"
PRIVACY_POLICY = "https://max-ai-legal.vercel.app/privacy"
STORE_VERSION = "1.0.6"
STORE_TEAM = "56ZT72AZ82"
BETA_API = f"{PRODUCTION_API}-beta"
SUBTARGETS = {
    "Max": {
        "MaxLiveActivity": "com.gindausd.max.liveactivity",
        "MaxWidget": "com.gindausd.max.widget",
    },
    "MaxWatch": {"MaxWatchWidget": "com.gindausd.max.watch.capture"},
    "MaxMac": {},
}


def read_plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify(archive, scheme, build_number, distribution="internal-beta"):
    require(distribution != "app-store" or scheme == "Max", "App Store mode is for the iOS app.")
    archive_info = read_plist(archive / "Info.plist")
    properties = archive_info.get("ApplicationProperties", {})
    relative = properties.get("ApplicationPath")
    require(relative, "Archive does not contain a distributable app.")
    require(properties.get("Team"), "Archive metadata does not identify a signing team.")
    app = archive / "Products" / relative
    if distribution == "app-store":
        require(properties["Team"] == STORE_TEAM, "App Store archive has the wrong signing team.")
    verify_payload(app, scheme, build_number, distribution)


def verify_payload(app, scheme, build_number, distribution):
    """Validate packaged products, including on CI where there is no signing identity."""
    mac = scheme == "MaxMac"
    info = read_plist(app / ("Contents/Info.plist" if mac else "Info.plist"))
    require(info.get("CFBundleIdentifier") == APP_IDS[scheme], "Unexpected app bundle ID.")
    require(info.get("CFBundleVersion") == build_number, "Archive build number does not match MAX_BUILD_NUMBER.")
    require(bool(info.get("NSMicrophoneUsageDescription")), "Missing microphone purpose string.")

    if scheme == "Max":
        if distribution == "app-store":
            voice_preview = str(info.get("MAX_QWEN_VOICE_PREVIEW", "")).lower()
            require(voice_preview not in {"yes", "true", "1"},
                    "Signature voice preview requires a TestFlight Internal Only archive.")
            require(info.get("MAX_API_BASE_URL") == PRODUCTION_API,
                    "App Store archive must use the Max production API.")
            require(info.get("CFBundleShortVersionString") == STORE_VERSION, "Wrong App Store version.")
            require(info.get("MAX_PRIVACY_POLICY_URL") == PRIVACY_POLICY, "Check the Max privacy policy URL.")
            require(info.get("SUPABASE_URL") == PROJECT_URL and
                    re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]+", str(info.get("SUPABASE_ANON_KEY", ""))),
                    "Check the production Supabase project and public key.")
            watch = app / "Watch/MaxWatch.app"
            verify_payload(watch, "MaxWatch", build_number, distribution)
        else:
            require(info.get("MAX_API_BASE_URL") == BETA_API, "iPhone/iPad archive must use the Max beta API.")
        require(bool(info.get("NSAlarmKitUsageDescription")), "Missing alarm purpose string.")
    if scheme == "MaxWatch":
        if distribution == "app-store":
            require(info.get("CFBundleShortVersionString") == STORE_VERSION, "Wrong MaxWatch version.")
            require(info.get("WKApplication") is True and not info.get("WKWatchOnly") and
                    info.get("WKCompanionAppBundleIdentifier") == APP_IDS["Max"] and
                    info.get("WKRunsIndependentlyOfCompanionApp") is True,
                    "MaxWatch must be an independent companion for the Max iOS app.")
        else:
            require(info.get("WKWatchOnly") is True, "MaxWatch must be a standalone watchOS app.")
        schemes = {scheme for item in info.get("CFBundleURLTypes", []) for scheme in item.get("CFBundleURLSchemes", [])}
        require("max-watch" in schemes, "Missing the Watch capture URL scheme.")

    for name, bundle_id in SUBTARGETS[scheme].items():
        extension = read_plist(app / "PlugIns" / f"{name}.appex" / "Info.plist")
        require(extension.get("CFBundleIdentifier") == bundle_id, f"Wrong bundle ID for {name}.")
        require(extension.get("CFBundleVersion") == build_number, f"Build number mismatch in {name}.")
        require(extension.get("CFBundleShortVersionString") == info.get("CFBundleShortVersionString"),
                f"Version mismatch in {name}.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("scheme", choices=APP_IDS)
    parser.add_argument("build_number")
    parser.add_argument("--distribution", choices=("internal-beta", "app-store"), default="internal-beta")
    args = parser.parse_args()
    try:
        verify(args.archive, args.scheme, args.build_number, args.distribution)
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"Archive check failed: {error}\n")
