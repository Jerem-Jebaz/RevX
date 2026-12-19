#!/usr/bin/env bash
set -euo pipefail

fail() {
    printf 'RevX: %s\n' "$*" >&2
    exit 1
}

boot_enabled=false
doctor=false
for option in "$@"; do
    case "$option" in
        --boot-enabled) boot_enabled=true ;;
        --doctor) doctor=true ;;
        *) fail "Unknown option: $option. Use --boot-enabled or --doctor." ;;
    esac
done

[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || fail 'This launcher requires x86-64 Linux.'

command -v python3 >/dev/null || fail 'Python 3 is needed to read release metadata. Install it with your package manager (apt install python3 on Ubuntu/Debian, dnf install python3 on Fedora).'
if ! "$doctor"; then
    [[ -n ${DISPLAY:-} || -n ${WAYLAND_DISPLAY:-} ]] ||
        fail 'Use a graphical session for the desktop, or pass --doctor for a terminal-only check.'
    python3 -I -c 'import ctypes; ctypes.CDLL("libwebkit2gtk-4.1.so.0")' 2>/dev/null ||
        fail 'WebKitGTK 4.1 is needed for the desktop. Install libwebkit2gtk-4.1-0 on Ubuntu/Debian or webkit2gtk4.1 on Fedora, then rerun the launcher.'
fi

repo=jebarson-caleb/RevX
curl_https=(curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https')
metadata_headers=()
if [[ -n ${REVX_GITHUB_TOKEN:-} ]]; then
    metadata_headers=(--header "Authorization: Bearer $REVX_GITHUB_TOKEN")
fi
releases=$("${curl_https[@]}" "${metadata_headers[@]}" "https://api.github.com/repos/$repo/releases?per_page=100") ||
    fail 'Could not fetch release metadata from GitHub.'
edition=
if "$boot_enabled"; then
    edition=-boot-enabled
fi
read_release_metadata() {
    python3 -I -c '
import json
import re
import sys

def fail(message):
    sys.exit(f"RevX: {message}")

try:
    releases = json.load(sys.stdin)
except (ValueError, UnicodeError):
    fail("GitHub returned invalid release metadata.")
if not isinstance(releases, list):
    fail("GitHub returned invalid release metadata.")

latest = max(
    (item for item in releases if isinstance(item, dict)
     and item.get("draft") is False and isinstance(item.get("published_at"), str)),
    key=lambda item: item["published_at"],
    default=None,
)
if not latest:
    fail("No published RevX release was found.")
tag = latest.get("tag_name")
if not isinstance(tag, str) or not re.fullmatch(r"v[0-9][a-zA-Z0-9._-]*", tag):
    fail("The published release has an invalid tag.")

asset = f"nousb-{tag}-x86_64-linux{sys.argv[1]}.tar.gz"
assets = latest.get("assets")
matches = [item for item in assets if isinstance(item, dict) and item.get("name") == asset
           and item.get("state") == "uploaded"] if isinstance(assets, list) else []
if len(matches) != 1:
    fail(f"Release {tag} has no unique verifiable {asset} archive.")
digest = matches[0].get("digest")
if not isinstance(digest, str) or not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
    fail(f"Release {tag} has no valid SHA-256 for {asset}.")
print(tag, digest)
' "$edition"
}
metadata=$(read_release_metadata <<< "$releases") || exit 1
read -r release digest <<< "$metadata"
package="nousb-${release}-x86_64-linux${edition}"
asset="$package.tar.gz"

umask 077
temp_dir=$(mktemp -d -- "${TMPDIR:-/tmp}/revx-launch.XXXXXXXXXX")
temp_dir=$(cd -- "$temp_dir" && pwd -P)
desktop_entry=
cleanup() {
    if [[ -n $desktop_entry && -L $desktop_entry &&
          $(readlink -- "$desktop_entry") == "$temp_dir/nousb-desktop.desktop" ]]; then
        rm -f -- "$desktop_entry"
    fi
    rm -rf -- "$temp_dir"
}
trap cleanup EXIT
archive="$temp_dir/$asset"
"${curl_https[@]}" --output "$archive" "https://github.com/$repo/releases/download/$release/$asset" ||
    fail "Could not download $asset."
printf '%s  %s\n' "${digest#sha256:}" "$archive" | sha256sum --check --status ||
    fail "SHA-256 verification failed for $asset."
tar -xmzf "$archive" -C "$temp_dir"

if "$doctor"; then
    "$temp_dir/$package/nousb" --json doctor
else
    export NOUSB_PROJECT_DIR="${NOUSB_PROJECT_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/NoUSB}"
    mkdir -p -- "$NOUSB_PROJECT_DIR"
    desktop="$temp_dir/$package/nousb-desktop"
    icon="$temp_dir/$package/revx-icon.png"
    if [[ -f $icon ]]; then
        # GTK uses the executable name as the Wayland app ID.
        # Register only for this launch, without replacing an existing desktop entry.
        applications="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
        entry="$applications/nousb-desktop.desktop"
        link_target=$(readlink -- "$entry" 2>/dev/null || :)
        if [[ $link_target == */revx-launch.??????????/nousb-desktop.desktop && ! -e $entry &&
              $(readlink -- "$entry") == "$link_target" ]]; then
            rm -f -- "$entry"
        fi
        if python3 -I - "$temp_dir/nousb-desktop.desktop" "$desktop" "$icon" <<'PY'
from pathlib import Path
import sys

def string_value(value):
    return value.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")

entry, executable, icon = (Path(value).absolute() for value in sys.argv[1:])
command = str(executable).replace("%", "%%")
for character in ('\\', '"', '`', '$'):
    command = command.replace(character, '\\' + character)
exec_value = string_value('\"' + command + '\"')
entry.write_text(
    "[Desktop Entry]\nType=Application\nName=NoUSB OS Switcher\nNoDisplay=true\n"
    f'Exec={exec_value}\nIcon={string_value(str(icon))}\n'
    "StartupWMClass=nousb-desktop\n",
    encoding="utf-8",
)
PY
        then
            if mkdir -p -- "$applications" && ln -sT -- "$temp_dir/nousb-desktop.desktop" "$entry" 2>/dev/null; then
                desktop_entry=$entry
            fi
        fi
    fi
    if "$boot_enabled" && (( EUID != 0 )); then
        sudo --preserve-env=NOUSB_PROJECT_DIR,DISPLAY,XAUTHORITY,WAYLAND_DISPLAY,XDG_RUNTIME_DIR -- "$desktop"
    else
        "$desktop"
    fi
fi
