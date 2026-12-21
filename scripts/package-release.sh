#!/usr/bin/env bash
set -euo pipefail

target=$1
tag=$2
target_flags=()
release_dir=release
case "$target" in
  x86_64-linux)
    binary=nousb
    desktop=nousb-desktop
    boot_feature=real-linux-boot
    archive=tar.gz
    ;;
  x86_64-windows)
    binary=nousb.exe
    desktop=nousb-desktop.exe
    boot_feature=real-windows-boot
    archive=zip
    # Build the native dependencies and both executables with the static MSVC CRT.
    triple=x86_64-pc-windows-msvc
    target_flags=(--target "$triple")
    release_dir="$triple/release"
    export CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS="-C target-feature=+crt-static"
    objdump="$(cygpath -u "$(rustc --print sysroot)")/lib/rustlib/$triple/bin/llvm-objdump.exe"
    ;;
  *)
    echo "Unsupported release target: $target" >&2
    exit 1
    ;;
esac

mkdir -p dist
scratch=$(mktemp -d dist/.revx-package.XXXXXX)
trap 'rm -rf -- "$scratch"' EXIT

for edition in safe boot-enabled; do
  cli_flags=()
  desktop_flags=()
  adapters=disabled
  suffix=
  if [ "$edition" = boot-enabled ]; then
    cli_flags=(--features "$boot_feature")
    desktop_flags=(--features real-boot)
    adapters=compiled-in
    suffix=-boot-enabled
  fi
  cargo build --release --locked --no-default-features -p nousb "${target_flags[@]}" "${cli_flags[@]}"
  cli="target/$release_dir/$binary"
  "$cli" --json doctor > "$RUNNER_TEMP/nousb-doctor.json"
  "$cli" --json boot plan windows-11 > "$RUNNER_TEMP/nousb-windows-plan.json"
  python - "$adapters" "$RUNNER_TEMP" <<'PY'
import json
import pathlib
import sys

adapters, temp = sys.argv[1:]
root = pathlib.Path(temp)
doctor = json.loads((root / "nousb-doctor.json").read_text())
assert doctor["real_boot_adapters"] == adapters, doctor
windows_plan = json.loads((root / "nousb-windows-plan.json").read_text())
assert windows_plan["execution_enabled"] is False, windows_plan
PY
  (cd apps/desktop && npx --yes pnpm@10.18.3 tauri build --no-bundle "${target_flags[@]}" "${desktop_flags[@]}" -- --locked)
  name="nousb-${tag}-$target$suffix"
  staged="$scratch/$name"
  mkdir -p "$staged"
  desktop_binary="apps/desktop/src-tauri/target/$release_dir/$desktop"
  if [ "$target" = x86_64-windows ]; then
    for binary_path in "$cli" "$desktop_binary"; do
      imports=$("$objdump" -p "$binary_path")
      if grep -Ei 'DLL Name:[[:space:]]*(vcruntime|msvcp|concrt|vcomp)[0-9]' <<<"$imports"; then
        echo "Unexpected Visual C++ runtime dependency in $binary_path" >&2
        exit 1
      fi
    done
  fi
  cp "$cli" "$desktop_binary" \
    README.md LICENSE-APACHE LICENSE-MIT CHANGELOG.md docs/SAFETY_MODEL.md docs/PHYSICAL_TESTING.md "$staged/"
  loader="apps/desktop/src-tauri/target/$release_dir/WebView2Loader.dll"
  if [ "$archive" = "zip" ] && [ -f "$loader" ]; then
    cp "$loader" "$staged/"
  fi
  if [ "$archive" = "zip" ]; then
    (cd "$scratch" && 7z a "$name.zip" "$name" >/dev/null)
  else
    cp apps/desktop/src-tauri/icons/icon.png "$staged/revx-icon.png"
    tar -C "$scratch" -czf "$scratch/$name.tar.gz" "$name"
  fi
  mv -f -- "$scratch/$name.$archive" "dist/$name.$archive"
done
