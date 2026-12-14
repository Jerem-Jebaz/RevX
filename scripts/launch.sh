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

command -v jq >/dev/null || fail 'Install jq to read the GitHub release metadata.'
repo=jebarson-caleb/RevX
curl_https=(curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https')
metadata_headers=()
if [[ -n ${REVX_GITHUB_TOKEN:-} ]]; then
    metadata_headers=(--header "Authorization: Bearer $REVX_GITHUB_TOKEN")
fi
releases=$("${curl_https[@]}" "${metadata_headers[@]}" "https://api.github.com/repos/$repo/releases?per_page=100") ||
    fail 'Could not fetch release metadata from GitHub.'
latest=$(jq -ce 'map(select(.draft == false and .published_at != null)) | max_by(.published_at)' <<< "$releases") ||
    fail 'No published RevX release was found.'
release=$(jq -r '.tag_name' <<< "$latest")
[[ $release =~ ^v[0-9][a-zA-Z0-9._-]*$ ]] || fail 'The published release has an invalid tag.'

edition=
if "$boot_enabled"; then
    edition=-boot-enabled
fi
package="nousb-${release}-x86_64-linux${edition}"
asset="$package.tar.gz"
digest=$(jq -er --arg asset "$asset" '.assets[] | select(.name == $asset and .state == "uploaded") | .digest' <<< "$latest") ||
    fail "Release $release has no verifiable $asset archive."
[[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || fail "Release $release has no valid SHA-256 for $asset."

umask 077
temp_dir=$(mktemp -d)
trap 'rm -rf -- "$temp_dir"' EXIT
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
    if "$boot_enabled" && (( EUID != 0 )); then
        sudo --preserve-env=NOUSB_PROJECT_DIR,DISPLAY,XAUTHORITY,WAYLAND_DISPLAY,XDG_RUNTIME_DIR -- "$desktop"
    else
        "$desktop"
    fi
fi
