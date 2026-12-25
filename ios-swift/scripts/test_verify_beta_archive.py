import plistlib
import tempfile
import unittest
from pathlib import Path

from verify_beta_archive import BETA_API, PRODUCTION_API, verify


class ArchiveVerificationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.archive = Path(directory.name)
        self.app = self.archive / "Products/Applications/Max.app"
        self.write(self.archive / "Info.plist", {
            "ApplicationProperties": {"ApplicationPath": "Applications/Max.app", "Team": "MYTEST1234"}
        })
        self.info = {
            "CFBundleIdentifier": "com.gindausd.max",
            "CFBundleVersion": "12",
            "CFBundleShortVersionString": "1.0.0",
            "NSMicrophoneUsageDescription": "Record your thought.",
            "NSAlarmKitUsageDescription": "Schedule your alarm.",
            "MAX_API_BASE_URL": BETA_API,
        }
        self.write(self.app / "Info.plist", self.info)
        self.add_extension("MaxLiveActivity", "com.gindausd.max.liveactivity")
        self.add_extension("MaxWidget", "com.gindausd.max.widget")

    @staticmethod
    def write(path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(plistlib.dumps(value))

    def add_extension(self, name, bundle_id, build=None, parent=None):
        self.write((parent or self.app) / "PlugIns" / f"{name}.appex" / "Info.plist", {
            "CFBundleIdentifier": bundle_id,
            "CFBundleShortVersionString": self.info["CFBundleShortVersionString"],
            "CFBundleVersion": build if build is not None else self.info["CFBundleVersion"],
        })

    def prepare_app_store_archive(self, team="56ZT72AZ82", version="1.0.6", **overrides):
        self.write(self.archive / "Info.plist", {
            "ApplicationProperties": {"ApplicationPath": "Applications/Max.app", "Team": team}
        })
        self.info.update({
            "CFBundleVersion": "42",
            "CFBundleShortVersionString": version,
            "MAX_API_BASE_URL": PRODUCTION_API,
            "MAX_PRIVACY_POLICY_URL": "https://max-ai-legal.vercel.app/privacy",
            "SUPABASE_URL": "https://omcboajliacdnhrroijb.supabase.co",
            "SUPABASE_ANON_KEY": "sb_publishable_test_fixture",
            **overrides,
        })
        self.write(self.app / "Info.plist", self.info)
        self.add_extension("MaxLiveActivity", "com.gindausd.max.liveactivity")
        self.add_extension("MaxWidget", "com.gindausd.max.widget")
        self.watch = self.app / "Watch/MaxWatch.app"
        self.write(self.watch / "Info.plist", {
            "CFBundleIdentifier": "com.gindausd.max.watch",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "42",
            "WKApplication": True,
            "WKCompanionAppBundleIdentifier": "com.gindausd.max",
            "WKRunsIndependentlyOfCompanionApp": True,
            "WKWatchOnly": False,
            "NSMicrophoneUsageDescription": "Record a thought.",
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["max-watch"]}],
        })
        self.add_extension("MaxWatchWidget", "com.gindausd.max.watch.capture", parent=self.watch)

    def verify_app_store(self):
        verify(self.archive, "Max", "42", distribution="app-store")

    def test_accepts_ios_archive_targeting_beta(self):
        verify(self.archive, "Max", "12")

    def test_rejects_production_backend(self):
        self.info["MAX_API_BASE_URL"] = PRODUCTION_API
        self.write(self.app / "Info.plist", self.info)
        with self.assertRaisesRegex(ValueError, "beta API"):
            verify(self.archive, "Max", "12")

    def test_accepts_app_store_archive_targeting_production(self):
        self.prepare_app_store_archive()
        self.verify_app_store()

    def test_rejects_signature_voice_preview_in_app_store_archive(self):
        self.prepare_app_store_archive(MAX_QWEN_VOICE_PREVIEW="YES")
        with self.assertRaisesRegex(ValueError, "TestFlight Internal Only"):
            self.verify_app_store()

    def test_accepts_signature_voice_preview_in_beta_archive(self):
        self.info["MAX_QWEN_VOICE_PREVIEW"] = "YES"
        self.write(self.app / "Info.plist", self.info)
        verify(self.archive, "Max", "12")

    def test_rejects_beta_backend_in_app_store_archive(self):
        self.prepare_app_store_archive(MAX_API_BASE_URL=BETA_API)
        with self.assertRaisesRegex(ValueError, "production API"):
            self.verify_app_store()

    def test_rejects_wrong_app_store_team(self):
        self.prepare_app_store_archive(team="MYTEST1234")
        with self.assertRaises(ValueError):
            self.verify_app_store()

    def test_rejects_wrong_app_store_version_even_when_all_bundles_match(self):
        self.prepare_app_store_archive(version="1.0.4")
        with self.assertRaises(ValueError):
            self.verify_app_store()

    def test_rejects_invalid_app_store_public_settings(self):
        for key, value in [
            ("MAX_PRIVACY_POLICY_URL", "https://max-ai-legal.vercel.app/terms"),
            ("SUPABASE_URL", "https://other.supabase.co"),
            ("SUPABASE_ANON_KEY", ""),
            ("SUPABASE_ANON_KEY", "sb_publishable_"),
            ("SUPABASE_ANON_KEY", "sb_secret_test_fixture"),
        ]:
            with self.subTest(setting=key, value=value):
                self.prepare_app_store_archive(**{key: value})
                with self.assertRaises(ValueError):
                    self.verify_app_store()

    def test_rejects_missing_embedded_watch_app(self):
        self.prepare_app_store_archive()
        self.watch.rename(self.archive / "MaxWatch.app")
        with self.assertRaises((ValueError, OSError)):
            self.verify_app_store()

    def test_rejects_missing_nested_watch_widget(self):
        self.prepare_app_store_archive()
        widget = self.watch / "PlugIns/MaxWatchWidget.appex"
        widget.rename(self.app / "PlugIns/MaxWatchWidget.appex")
        with self.assertRaises((ValueError, OSError)):
            self.verify_app_store()

    def test_rejects_invalid_embedded_watch_properties(self):
        self.prepare_app_store_archive()
        path = self.watch / "Info.plist"
        valid = plistlib.loads(path.read_bytes())
        for key, value in {
            "WKWatchOnly": True,
            "WKApplication": False,
            "WKCompanionAppBundleIdentifier": "com.example.other",
            "WKRunsIndependentlyOfCompanionApp": False,
            "NSMicrophoneUsageDescription": "",
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["other"]}],
        }.items():
            with self.subTest(property=key):
                self.write(path, {**valid, key: value})
                with self.assertRaises(ValueError):
                    self.verify_app_store()

    def test_rejects_wrong_bundle_id_version_or_build_on_watch_and_widget(self):
        for bundle in ("MaxWatch.app", "MaxWatch.app/PlugIns/MaxWatchWidget.appex"):
            self.prepare_app_store_archive()
            path = self.app / "Watch" / bundle / "Info.plist"
            valid = plistlib.loads(path.read_bytes())
            for key, value in {
                "CFBundleIdentifier": "com.example.other",
                "CFBundleVersion": "41",
                "CFBundleShortVersionString": "1.0.5",
            }.items():
                with self.subTest(bundle=bundle, property=key):
                    self.write(path, {**valid, key: value})
                    with self.assertRaises(ValueError):
                        self.verify_app_store()

    def test_rejects_extension_build_mismatch(self):
        self.add_extension("MaxWidget", "com.gindausd.max.widget", build="11")
        with self.assertRaisesRegex(ValueError, "MaxWidget"):
            verify(self.archive, "Max", "12")

    def test_accepts_standalone_watch_and_capture_extension(self):
        self.info.update({
            "CFBundleIdentifier": "com.gindausd.max.watch",
            "WKWatchOnly": True,
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["max-watch"]}],
        })
        self.write(self.app / "Info.plist", self.info)
        self.add_extension("MaxWatchWidget", "com.gindausd.max.watch.capture")
        verify(self.archive, "MaxWatch", "12")

    def test_accepts_macos_info_inside_contents(self):
        self.info["CFBundleIdentifier"] = "com.gindausd.max.mac"
        self.write(self.app / "Contents/Info.plist", self.info)
        verify(self.archive, "MaxMac", "12")


if __name__ == "__main__":
    unittest.main()
