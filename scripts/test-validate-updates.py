"""Regression tests for Git source update configuration and release consistency."""
import copy
from pathlib import Path
import runpy
import tempfile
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
      "MARKETING_VERSION": "0.6", "CURRENT_PROJECT_VERSION": "1",
      "DIMIT_SOURCE_REVISION": "",
    }},
    "sources": [{"path": check["HELPER"], "buildPhase": "resources"}],
    "dependencies": [{"package": "KeyboardShortcuts"}],
  }},
  "packages": {"KeyboardShortcuts": {"url": "https://github.com/sindresorhus/KeyboardShortcuts"}},
}
CONFIG = '    static let bundleID = "app.dimit.mac"'
REVISION = "a" * 40
BUILT = {**INFO, "CFBundleIdentifier": check["BUNDLE"],
         "CFBundleShortVersionString": "0.6", "CFBundleVersion": "1",
         "DimitSourceRevision": REVISION}


class UpdateTests(unittest.TestCase):
  def test_valid_metadata(self):
    self.assertEqual(check["check_metadata"](PROJECT, INFO, CONFIG), "0.6")
    for revision in ("", REVISION):
      check["check_metadata"](PROJECT, INFO, CONFIG, {**BUILT, "DimitSourceRevision": revision})

  def test_insecure_settings(self):
    for key, value in (
      ("SUFeedURL", "https://example.com/appcast.xml"),
      ("SUPublicEDKey", "obsolete"),
      ("SUEnableAutomaticChecks", False),
      ("SUPublicDSAKeyFile", "legacy.pem"),
      ("NSAppTransportSecurity", {"NSAllowsArbitraryLoads": True}),
    ):
      with self.subTest(key=key), self.assertRaises(ValueError):
        check["check_metadata"](PROJECT, {**INFO, key: value}, CONFIG)
      with self.subTest(built=key), self.assertRaises(ValueError):
        check["check_metadata"](PROJECT, INFO, CONFIG, {**BUILT, key: value})

  def test_bundle_drift(self):
    with self.assertRaises(ValueError):
      check["check_metadata"](PROJECT, INFO, CONFIG.replace("app.dimit.mac", "app.other"))
    project = copy.deepcopy(PROJECT)
    project["targets"]["Dimit"]["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"] = "app.other"
    with self.assertRaises(ValueError):
      check["check_metadata"](project, INFO, CONFIG)
    for key, value in (("CFBundleVersion", "2"), ("CFBundleShortVersionString", "0.7"),
                       ("DimitSourceRevision", "abc"), ("DimitSourceRevision", None)):
      with self.subTest(key=key, value=value), self.assertRaises(ValueError):
        check["check_metadata"](PROJECT, INFO, CONFIG, {**BUILT, key: value})

  def test_source_update_contract(self):
    for revision in ("", "abc", None, REVISION):
      with self.subTest(revision=revision), self.assertRaises(ValueError):
        check["check_metadata"](PROJECT, {**INFO, "DimitSourceRevision": revision}, CONFIG)
    for revision in (None, "HEAD", "a" * 39, "A" * 40):
      with self.subTest(built_revision=revision), self.assertRaises(ValueError):
        check["check_metadata"](PROJECT, INFO, CONFIG, {**BUILT, "DimitSourceRevision": revision})
    for change in ("helper", "missing_helper", "package", "dependency", "revision", "invalid_revision"):
      project = copy.deepcopy(PROJECT)
      target = project["targets"]["Dimit"]
      if change == "helper":
        target["sources"][0]["buildPhase"] = "sources"
      elif change == "missing_helper":
        target["sources"] = []
      elif change == "package":
        project["packages"]["Sparkle"] = {"url": "https://github.com/sparkle-project/Sparkle"}
      elif change == "dependency":
        target["dependencies"].append({"package": "Sparkle"})
      elif change == "invalid_revision":
        target["settings"]["base"]["DIMIT_SOURCE_REVISION"] = "HEAD"
      else:
        del target["settings"]["base"]["DIMIT_SOURCE_REVISION"]
      with self.subTest(change=change), self.assertRaises(ValueError):
        check["check_metadata"](project, INFO, CONFIG)
    project = copy.deepcopy(PROJECT)
    project["targets"]["Dimit"]["settings"]["base"]["DIMIT_SOURCE_REVISION"] = REVISION
    check["check_metadata"](project, INFO, CONFIG, BUILT)
    with self.assertRaises(ValueError):
      check["check_metadata"](project, INFO, CONFIG, {**BUILT, "DimitSourceRevision": "b" * 40})

  def test_helper(self):
    with tempfile.TemporaryDirectory() as directory:
      root = Path(directory)
      source = root / "source-update.sh"
      bundle = root / "Dimit.app"
      helper = bundle / "Contents/Resources/source-update.sh"
      with self.assertRaises(ValueError):
        check["check_helper"](source)
      source.write_text("#!/bin/bash\n")
      check["check_helper"](source)
      with self.assertRaises(ValueError):
        check["check_helper"](source, bundle)
      helper.parent.mkdir(parents=True)
      helper.write_bytes(source.read_bytes())
      check["check_helper"](source, bundle)
      helper.write_text("different")
      with self.assertRaises(ValueError):
        check["check_helper"](source, bundle)

  def test_legacy_artifacts(self):
    with tempfile.TemporaryDirectory() as directory:
      root = Path(directory)
      bundle = root / "Dimit.app"
      appcast = root / "docs/appcast.xml"
      framework = bundle / "Contents/Frameworks/Sparkle.framework"
      check["check_legacy_artifacts"](root, bundle)
      appcast.parent.mkdir(parents=True)
      appcast.touch()
      with self.assertRaises(ValueError):
        check["check_legacy_artifacts"](root)
      appcast.unlink()
      framework.mkdir(parents=True)
      with self.assertRaises(ValueError):
        check["check_legacy_artifacts"](root, bundle)

  def test_landing(self):
    html = (f'<a class="cta" href="{check["RELEASES"]}/download/v0.6/Dimit-0.6.dmg">Download</a>'
            '<span class="req">v0.6 beta</span>') * 3
    check["check_landing"](html, "0.6")
    for stale in (html.replace("v0.6 beta", "v0.5 beta", 1),
                  html.replace("Dimit-0.6.dmg", "Dimit-0.5.dmg", 1),
                  html.replace("JFWooten4/dimit", "azakapro/dimit", 1)):
      with self.assertRaises(ValueError):
        check["check_landing"](stale, "0.6")


if __name__ == "__main__":
  unittest.main()
