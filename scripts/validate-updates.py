#!/usr/bin/env python3
"""Offline consistency checks for the Git source updater and release downloads.

No network access, signing credentials, or publishing are required.
"""

import argparse
from html.parser import HTMLParser
from pathlib import Path
import plistlib
import re
import runpy
import sys

ROOT = Path(__file__).resolve().parents[1]
RELEASES = "https://github.com/JFWooten4/dimit/releases"
BUNDLE = "app.dimit.mac"
HELPER = "scripts/source-update.sh"


def require(condition, message):
  if not condition:
    raise ValueError(message)


def version_tuple(value):
  require(isinstance(value, str) and re.fullmatch(r"[0-9]+\.[0-9]+(?:\.[0-9]+)?", value),
          "invalid marketing version")
  parts = tuple(map(int, value.split(".")))
  return parts + (0,) * (3 - len(parts))


def build_number(value):
  require(isinstance(value, str) and re.fullmatch(r"[1-9][0-9]*", value),
          "invalid positive build number")
  return int(value)


def check_update_settings(info):
  require(not any(key.startswith("SU") for key in info),
          "obsolete Sparkle settings must not be present")
  require(not info.get("NSAppTransportSecurity"),
          "update configuration must not weaken App Transport Security")


def check_revision(revision):
  require(isinstance(revision, str) and (
    revision == "" or re.fullmatch(r"[0-9a-f]{40}", revision)),
    "source revision must be empty or a full Git commit SHA")


class Landing(HTMLParser):
  def __init__(self):
    super().__init__(convert_charrefs=True)
    self.downloads = []
    self.labels = []
    self.in_label = False

  def handle_starttag(self, tag, attrs):
    attrs = dict(attrs)
    classes = (attrs.get("class") or "").split()
    if tag == "a" and "cta" in classes:
      self.downloads.append(attrs.get("href"))
    if tag == "span" and "req" in classes:
      self.labels.append("")
      self.in_label = True

  def handle_endtag(self, tag):
    if tag == "span":
      self.in_label = False

  def handle_data(self, data):
    if self.in_label:
      self.labels[-1] += data


def check_landing(html, version):
  page = Landing()
  page.feed(html)
  page.close()
  expected = f"{RELEASES}/download/v{version}/Dimit-{version}.dmg"
  require(page.downloads == [expected] * 3, "localized download URLs must match marketing version")
  require(len(page.labels) == 3 and all(
    re.findall(r"\bv([0-9]+(?:\.[0-9]+)+)\b", label) == [version]
    for label in page.labels), "localized release labels must match marketing version")


def check_metadata(project, info, config, built=None):
  settings = project["targets"]["Dimit"]["settings"]["base"]
  require(settings.get("PRODUCT_BUNDLE_IDENTIFIER") == BUNDLE, "unexpected application bundle ID")
  require(settings.get("INFOPLIST_FILE") == "Dimit/Info.plist", "unexpected application plist")
  require(re.findall(r'^\s*static let bundleID\s*=\s*"([^"]+)"', config, re.M) == [BUNDLE],
          "Swift bundle ID differs from project")
  version = settings["MARKETING_VERSION"]
  build = str(settings["CURRENT_PROJECT_VERSION"])
  version_tuple(version)
  build_number(build)
  expected = {
    "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
  }
  for key, value in expected.items():
    require(info.get(key) == value, f"source plist must use project setting for {key}")
  target = project["targets"]["Dimit"]
  require(not any(name.lower() == "sparkle" or
                  "sparkle-project/sparkle" in package.get("url", "").lower()
                  for name, package in project.get("packages", {}).items())
          and not any(dependency.get("package", "").lower() == "sparkle"
                      for dependency in target.get("dependencies", [])),
          "application must not link the superseded Sparkle package")
  require({"path": HELPER, "buildPhase": "resources"} in target.get("sources", []),
          "source update helper must be bundled as a resource")
  require(info.get("DimitSourceRevision") == "$(DIMIT_SOURCE_REVISION)",
          "source plist must use the Git revision build setting")
  require("DIMIT_SOURCE_REVISION" in settings, "missing source revision build setting")
  check_revision(settings["DIMIT_SOURCE_REVISION"])
  check_update_settings(info)
  if built is not None:
    check_update_settings(built)
    for key, value in {
      "CFBundleIdentifier": BUNDLE,
      "CFBundleShortVersionString": version,
      "CFBundleVersion": build,
    }.items():
      require(built.get(key) == value, f"built application differs for {key}")
    # Direct Xcode builds may have an empty revision; scripts/build.sh embeds HEAD.
    check_revision(built.get("DimitSourceRevision"))
    if settings["DIMIT_SOURCE_REVISION"]:
      require(built["DimitSourceRevision"] == settings["DIMIT_SOURCE_REVISION"],
              "built application differs for DimitSourceRevision")
  return version


def check_helper(source, bundle=None):
  require(source.is_file() and not source.is_symlink() and source.stat().st_size > 0,
          "missing source update helper")
  if bundle is not None:
    helper = bundle / "Contents/Resources/source-update.sh"
    require(helper.is_file() and not helper.is_symlink()
            and helper.read_bytes() == source.read_bytes(),
            "built source update helper missing or differs from source")


def check_legacy_artifacts(root, bundle=None):
  appcast = root / "docs/appcast.xml"
  require(not appcast.exists() and not appcast.is_symlink(),
          "obsolete appcast must not be published")
  if bundle is not None:
    framework = bundle / "Contents/Frameworks/Sparkle.framework"
    require(not framework.exists() and not framework.is_symlink(),
            "built application must not embed Sparkle")


def read_plist(path):
  with path.open("rb") as stream:
    return plistlib.load(stream)


def main(bundle=None):
  project = runpy.run_path(str(ROOT / "scripts/validate-resources.py"))["read_project"](ROOT / "project.yml")
  version = check_metadata(project, read_plist(ROOT / "Dimit/Info.plist"),
                           (ROOT / "Dimit/App/Config.swift").read_text(encoding="utf-8"),
                           read_plist(bundle / "Contents/Info.plist") if bundle else None)
  check_landing((ROOT / "docs/index.html").read_text(encoding="utf-8"), version)
  check_helper(ROOT / HELPER, bundle)
  check_legacy_artifacts(ROOT, bundle)
  print("Git source update configuration and release consistency passed.")


if __name__ == "__main__":
  parser = argparse.ArgumentParser(description=__doc__)
  parser.add_argument("--bundle", type=Path, help="also check an Xcode Release build (without version overrides)")
  try:
    main(parser.parse_args().bundle)
  except (ValueError, OSError, KeyError, TypeError, AttributeError) as error:
    sys.exit(f"Update validation failed: {error}")
