#!/usr/bin/env bash
set -euo pipefail

# Root of the zen_mods repository
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Auto-detect Zen profile if ZEN_PROFILE is not explicitly set
CANDIDATE_DIRS=()
if [[ -z "${ZEN_PROFILE:-}" ]]; then
  OS_NAME="$(uname -s)"
  case "$OS_NAME" in
    Darwin)
      CANDIDATE_DIRS=(
        "${HOME}/Library/Application Support/zen"
      )
      ;;
    Linux)
      CANDIDATE_DIRS=(
        "${XDG_CONFIG_HOME:-$HOME/.config}/zen"
        "${HOME}/.zen"
        "${HOME}/.var/app/app.zen_browser.zen/config/zen"
        "${HOME}/.var/app/app.zen_browser.zen/.zen"
      )
      ;;
    *)
      echo "Error: Unsupported OS '$OS_NAME'. Set ZEN_PROFILE=\"/path/to/profile\" manually." >&2
      exit 1
      ;;
  esac

  ZEN_PROFILE="$(python3 - "${CANDIDATE_DIRS[@]}" <<'PYEOF'
import configparser
import glob
import os
import sys


def resolve_ini_profile(base_dir):
    # 1. Check installs.ini for the active install's Default profile
    installs_ini = os.path.join(base_dir, "installs.ini")
    if os.path.isfile(installs_ini):
        cp = configparser.RawConfigParser()
        try:
            cp.read(installs_ini, encoding="utf-8")
            for section in cp.sections():
                default_rel = cp.get(section, "Default", fallback="").strip()
                if default_rel:
                    path = os.path.join(base_dir, default_rel)
                    if os.path.isdir(path):
                        return path
        except Exception:
            pass

    # 2. Check profiles.ini ([Install*] Default, then [Profile*] Default=1)
    profiles_ini = os.path.join(base_dir, "profiles.ini")
    fallback_profiles = []
    if os.path.isfile(profiles_ini):
        cp = configparser.RawConfigParser()
        try:
            cp.read(profiles_ini, encoding="utf-8")
            for section in cp.sections():
                if section.startswith("Install"):
                    default_rel = cp.get(section, "Default", fallback="").strip()
                    if default_rel:
                        path = os.path.join(base_dir, default_rel)
                        if os.path.isdir(path):
                            return path
            for section in cp.sections():
                if section.startswith("Profile"):
                    raw_path = cp.get(section, "Path", fallback="").strip()
                    is_rel = cp.get(section, "IsRelative", fallback="1").strip() == "1"
                    if not raw_path:
                        continue
                    path = os.path.join(base_dir, raw_path) if is_rel else raw_path
                    if not os.path.isdir(path):
                        continue
                    if cp.get(section, "Default", fallback="").strip() == "1":
                        return path
                    fallback_profiles.append(path)
        except Exception:
            pass
    return None, fallback_profiles


def resolve_glob_profile(base_dir):
    search_roots = [base_dir]
    profiles_sub = os.path.join(base_dir, "Profiles")
    if os.path.isdir(profiles_sub):
        search_roots.insert(0, profiles_sub)

    patterns = [
        "*.Default (release)",
        "*.default-release",
        "*.Default (twilight)",
        "*.Default (beta)",
        "*.default*",
        "*.Default*",
    ]
    for root in search_roots:
        for pat in patterns:
            matches = sorted(p for p in glob.glob(os.path.join(root, pat)) if os.path.isdir(p))
            if matches:
                return matches[0]
    return None


for candidate in sys.argv[1:]:
    if not os.path.isdir(candidate):
        continue
    ini_result = resolve_ini_profile(candidate)
    if isinstance(ini_result, str):
        print(ini_result)
        sys.exit(0)
    _, fallback_profiles = ini_result
    found = resolve_glob_profile(candidate) or (fallback_profiles[0] if fallback_profiles else None)
    if found:
        print(found)
        sys.exit(0)
PYEOF
  )"
fi

if [[ -z "${ZEN_PROFILE:-}" || ! -d "$ZEN_PROFILE" ]]; then
  echo "Error: Could not find a Zen profile directory." >&2
  if [[ "${#CANDIDATE_DIRS[@]}" -gt 0 ]]; then
    echo "Searched:" >&2
    for d in "${CANDIDATE_DIRS[@]}"; do
      echo "  - $d" >&2
    done
  fi
  echo "Set ZEN_PROFILE=\"/path/to/profile\" and try again." >&2
  exit 1
fi

CHROME_DIR="${ZEN_PROFILE}/chrome"
THEMES_DIR="${CHROME_DIR}/zen-themes"
THEMES_JSON="${ZEN_PROFILE}/zen-themes.json"
THEMES_CSS="${CHROME_DIR}/zen-themes.css"

mkdir -p "$THEMES_DIR"
[[ -f "$THEMES_JSON" ]] || echo "{}" > "$THEMES_JSON"

echo "Target Zen Profile: $ZEN_PROFILE"

# Copy each mod's chrome.css & theme.json into chrome/zen-themes/<id>/
# and merge its manifest entry into zen-themes.json
python3 - "$REPO_ROOT" "$THEMES_DIR" "$THEMES_JSON" "$THEMES_CSS" "$@" <<'PYEOF'
import json
import os
import shutil
import sys
from datetime import datetime

repo_root, themes_dir, themes_json_path, themes_css_path = sys.argv[1:5]
filter_mods = set(sys.argv[5:])

try:
    with open(themes_json_path, "r", encoding="utf-8") as f:
        installed_themes = json.load(f)
except Exception:
    installed_themes = {}

for entry in sorted(os.listdir(repo_root)):
    mod_dir = os.path.join(repo_root, entry)
    if not os.path.isdir(mod_dir) or entry.startswith(".") or entry == "dev":
        continue
    if filter_mods and entry not in filter_mods:
        continue

    theme_json_file = os.path.join(mod_dir, "theme.json")
    chrome_css_file = os.path.join(mod_dir, "chrome.css")
    if not (os.path.isfile(theme_json_file) and os.path.isfile(chrome_css_file)):
        continue

    with open(theme_json_file, "r", encoding="utf-8") as f:
        manifest = json.load(f)

    mod_id = manifest.get("id", entry)
    manifest["id"] = mod_id
    manifest.setdefault("enabled", True)

    # 1. Copy chrome.css and theme.json into <Profile>/chrome/zen-themes/<mod_id>/
    dest_mod_dir = os.path.join(themes_dir, mod_id)
    os.makedirs(dest_mod_dir, exist_ok=True)
    shutil.copy2(chrome_css_file, os.path.join(dest_mod_dir, "chrome.css"))
    shutil.copy2(theme_json_file, os.path.join(dest_mod_dir, "theme.json"))
    readme_file = os.path.join(mod_dir, "README.md")
    if os.path.isfile(readme_file):
        shutil.copy2(readme_file, os.path.join(dest_mod_dir, "readme.md"))

    # 2. Register/update mod in <Profile>/zen-themes.json
    existing = installed_themes.get(mod_id, {})
    if "enabled" in existing:
        manifest["enabled"] = existing["enabled"]
    installed_themes[mod_id] = manifest
    print(f"  ✓ Synced mod '{manifest.get('name', mod_id)}' ({mod_id}) -> {dest_mod_dir}")

with open(themes_json_path, "w", encoding="utf-8") as f:
    json.dump(installed_themes, f, indent=2)

# 3. Rebuild <Profile>/chrome/zen-themes.css from all enabled mods
lines = [
    "/* Zen Mods - Generated by zen_mods/dev/sync-mods.sh",
    f"* FILE GENERATED AT: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}",
    "*/",
    "",
]
for mod_id, mod_info in installed_themes.items():
    if not mod_info.get("enabled", True):
        continue
    mod_css_path = os.path.join(themes_dir, mod_id, "chrome.css")
    if os.path.isfile(mod_css_path):
        lines.append(f"/* Name: {mod_info.get('name', mod_id)} */")
        lines.append(f"/* Description: {mod_info.get('description', '')} */")
        lines.append(f"/* Author: @{mod_info.get('author', '')} */")
        lines.append("")
        with open(mod_css_path, "r", encoding="utf-8") as css_f:
            lines.append(css_f.read().rstrip())
        lines.append("")

lines.append("/* End of Zen Mods */")
with open(themes_css_path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")

print(f"  ✓ Updated {themes_json_path}")
print(f"  ✓ Rebuilt {themes_css_path}")
PYEOF

echo ""
echo "Done! To hot-reload in Zen without restarting:"
echo "  Open about:preferences#zenMarketplace and toggle the mod off/on (or restart Zen)."
