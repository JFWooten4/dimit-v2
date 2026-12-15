"""Regression tests for update configuration and release consistency."""
import copy
from pathlib import Path
import runpy
import unittest

check = runpy.run_path(str(Path(__file__).with_name("validate-updates.py")))
INFO = {
  "DimitSourceRevision": "$(DIMIT_SOURCE_REVISION)",
  "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
  "CFBundleShortVersionString": "$(MARKETING_VERSION)",
  "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
}
PROJECT = {
  "targets": {"Dimit": {
    "settings": {"base": {
      "PRODUCT_BUNDLE_IDENTIFIER": check["BUNDLE"], "INFOPLIST_FILE": "Dimit/Info.plist",
      "MARKETING_VERSION": "0.6", "CURRENT_PROJECT_VERSION": "1", "DIMIT_SOURCE_REVISION": "",
    }},
    "dependencies": [{"package": "KeyboardShortcuts"}],
    "sources": [{"path": "scripts/source-update.sh", "buildPhase": "resources"}],
  }},
  "packages": {"KeyboardShortcuts": {}},
}
CONFIG = '    static let bundleID = "app.dimit.mac"'


class UpdateTests(unittest.TestCase):
  def test_valid_metadata(self):
    self.assertEqual(check["check_metadata"](PROJECT, INFO, CONFIG), "0.6")

  def test_insecure_settings(self):
    for key, value in (
      ("SUFeedURL", "https://example.com/appcast.xml"),
      ("SUPublicEDKey", "legacy"),
      ("SUEnableAutomaticChecks", False),
      ("DimitSourceRevision", "a" * 40),
      ("NSAppTransportSecurity", {"NSAllowsArbitraryLoads": True}),
      ("SUPublicDSAKeyFile", "legacy.pem"),
    ):
      with self.subTest(key=key, value=value), self.assertRaises(ValueError):
        check["check_update_settings"]({**INFO, key: value})

  def test_bundle_drift(self):
    with self.assertRaises(ValueError):
      check["check_metadata"](PROJECT, INFO, CONFIG.replace("app.dimit.mac", "app.other"))
    project = copy.deepcopy(PROJECT)
    project["targets"]["Dimit"]["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"] = "app.other"
    with self.assertRaises(ValueError):
      check["check_metadata"](project, INFO, CONFIG)
    built = {**INFO, "CFBundleIdentifier": check["BUNDLE"],
             "CFBundleShortVersionString": "0.6", "CFBundleVersion": "1",
             "DimitSourceRevision": ""}
    check["check_metadata"](PROJECT, INFO, CONFIG, built)
    for key, value in (("CFBundleVersion", "2"), ("CFBundleShortVersionString", "0.7"),
                       ("DimitSourceRevision", "invalid")):
      with self.subTest(key=key), self.assertRaises(ValueError):
        check["check_metadata"](PROJECT, INFO, CONFIG, {**built, key: value})

  def test_landing(self):
    html = (f'<a class="cta" href="{check["RELEASES"]}/download/v0.6/Dimit-0.6.dmg">Download</a>'
            '<span class="req">v0.6 beta</span>') * 3
    check["check_landing"](html, "0.6")
    for stale in (html.replace("v0.6 beta", "v0.5 beta", 1),
                  html.replace("Dimit-0.6.dmg", "Dimit-0.5.dmg", 1)):
      with self.assertRaises(ValueError):
        check["check_landing"](stale, "0.6")

  def test_local_update_contract(self):
    for revision in ("", "a" * 40):
      check["check_update_settings"]({"DimitSourceRevision": revision}, built=True)
    for revision in (None, "HEAD", "a" * 39, "A" * 40):
      with self.subTest(revision=revision), self.assertRaises(ValueError):
        check["check_update_settings"]({"DimitSourceRevision": revision}, built=True)
    for change in ("package", "dependency", "helper", "revision"):
      project = copy.deepcopy(PROJECT)
      target = project["targets"]["Dimit"]
      if change == "package":
        project["packages"]["Sparkle"] = {}
      elif change == "dependency":
        target["dependencies"].append({"package": "Sparkle"})
      elif change == "helper":
        target["sources"] = []
      else:
        target["settings"]["base"]["DIMIT_SOURCE_REVISION"] = "HEAD"
      with self.subTest(change=change), self.assertRaises(ValueError):
        check["check_metadata"](project, INFO, CONFIG)


if __name__ == "__main__":
  unittest.main()
