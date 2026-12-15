#!/usr/bin/env python3
"""Offline consistency checks for local Git updates and optional releases.

No signing credentials, remote downloads, or publishing are required.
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


def check_update_settings(info, built=False):
  require(not any(key.startswith("SU") for key in info),
          "legacy Sparkle update settings must not be present")
  require(not info.get("NSAppTransportSecurity"),
          "update configuration must not weaken App Transport Security")
  revision = info.get("DimitSourceRevision")
  if built:
    # Direct Xcode builds have an empty revision; scripts/build.sh embeds HEAD.
    require(isinstance(revision, str) and (revision == "" or
            re.fullmatch(r"[0-9a-f]{40}", revision)),
            "invalid built source revision")
  else:
    require(revision == "$(DIMIT_SOURCE_REVISION)",
            "source plist must use the project revision setting")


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
  require("Sparkle" not in project.get("packages", {}) and
          not any(dep.get("package") == "Sparkle" for dep in target["dependencies"]),
          "local source updates must not link Sparkle")
  require(settings.get("DIMIT_SOURCE_REVISION") == "",
          "direct Xcode builds must default to an empty source revision")
  require({"path": "scripts/source-update.sh", "buildPhase": "resources"} in target["sources"],
          "application must bundle the source update helper")
  check_update_settings(info)
  if built is not None:
    check_update_settings(built, built=True)
    for key, value in {
      "CFBundleIdentifier": BUNDLE,
      "CFBundleShortVersionString": version,
      "CFBundleVersion": build,
    }.items():
      require(built.get(key) == value, f"built application differs for {key}")
  return version


def read_plist(path):
  with path.open("rb") as stream:
    return plistlib.load(stream)


def main(bundle=None):
  project = runpy.run_path(str(ROOT / "scripts/validate-resources.py"))["read_project"](ROOT / "project.yml")
  version = check_metadata(project, read_plist(ROOT / "Dimit/Info.plist"),
                           (ROOT / "Dimit/App/Config.swift").read_text(encoding="utf-8"),
                           read_plist(bundle / "Contents/Info.plist") if bundle else None)
  check_landing((ROOT / "docs/index.html").read_text(encoding="utf-8"), version)
  helper = ROOT / "scripts/source-update.sh"
  require(helper.is_file(), "missing source update helper")
  require(not (ROOT / "docs/appcast.xml").exists(), "obsolete appcast must not be published")
  if bundle:
    packaged = bundle / "Contents/Resources/source-update.sh"
    require(packaged.is_file() and packaged.read_bytes() == helper.read_bytes(),
            "built application must contain the checked-in source update helper")
    require(not (bundle / "Contents/Frameworks/Sparkle.framework").exists(),
            "built application must not embed Sparkle")
  print("Local source update configuration and release consistency passed.")


if __name__ == "__main__":
  parser = argparse.ArgumentParser(description=__doc__)
  parser.add_argument("--bundle", type=Path, help="also check an Xcode Release build (without version overrides)")
  try:
    main(parser.parse_args().bundle)
  except (ValueError, OSError, KeyError, TypeError) as error:
    sys.exit(f"Update validation failed: {error}")
