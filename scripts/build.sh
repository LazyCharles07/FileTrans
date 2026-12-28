#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
target=${1:-linux}
case "$target" in
  check|test|linux|android|all|deb|appimage) ;;
  *) echo "用法 $0 check|test|linux|android|all|deb|appimage"; exit 2 ;;
esac
needs=(cargo rustc flutter dart flutter_rust_bridge_codegen cargo-expand python3)
linux=false
android=false
case "$target" in
  linux|all|deb|appimage|check) linux=true; needs+=(clang cmake ninja pkg-config) ;;
esac
case "$target" in
  android|all|check) android=true; needs+=(java cargo-ndk) ;;
esac
case "$target" in
  deb|all) needs+=(dpkg-deb) ;;
esac
case "$target" in
  appimage|all) needs+=(appimagetool) ;;
esac
missing=0
for tool in "${needs[@]}"; do
  if ! command -v "$tool" >/dev/null; then echo "缺少 $tool" >&2; missing=1; fi
done
if $linux && ! pkg-config --exists gtk+-3.0; then echo "缺少 libgtk-3-dev" >&2; missing=1; fi
if $android && [[ ! -d "${ANDROID_HOME:-}/platform-tools" ]]; then echo "请设置 ANDROID_HOME" >&2; missing=1; fi
if $android && [[ ! -d "${ANDROID_NDK_HOME:-}/toolchains" ]]; then echo "请设置 ANDROID_NDK_HOME" >&2; missing=1; fi
if (( missing )); then exit 1; fi
if [[ $target == check ]]; then flutter doctor -v; exit; fi

mkdir -p dist
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [[ ! -d app/linux || ! -d app/android ]]; then
  flutter create --no-pub --platforms=linux,android --org org.filetrans --project-name filetrans "$work/filetrans"
  for os in linux android; do
    if [[ ! -d app/$os ]]; then cp -R "$work/filetrans/$os" app/; fi
  done
fi
project=app/android/app
cp android/AndroidManifest.xml "$project/src/main/"
mkdir -p "$project/src/main/kotlin/org/filetrans/filetrans"
cp android/*.kt "$project/src/main/kotlin/org/filetrans/filetrans/"
sed -i -E 's/minSdk = flutter.minSdkVersion/minSdk = 29/' "$project/build.gradle.kts"
grep -q 'minSdk = 29' "$project/build.gradle.kts" || { echo "请使用 README 指定的 Flutter SDK"; exit 1; }
sed -i -e 's/"filetrans"/"FileTrans"/g' app/linux/runner/my_application.cc
(
  cd app
  flutter pub get
  flutter_rust_bridge_codegen generate
)
cargo test --manifest-path core/Cargo.toml
(
  cd app
  flutter analyze --no-fatal-infos
  flutter test
)
if [[ $target == test ]]; then exit; fi
if $linux; then
  cargo build --manifest-path core/Cargo.toml --features bridge --release
  (cd app && flutter build linux --release)
  bundle=app/build/linux/x64/release/bundle
  cp core/target/release/libfiletrans_core.so "$bundle/lib/"
  test -x "$bundle/filetrans"
  dart --packages=app/.dart_tool/package_config.json app/tool/check_bridge.dart "$root/$bundle/lib/libfiletrans_core.so"
  tar -czf dist/FileTrans-linux-x86_64.tar.gz -C "$bundle" .
  if [[ $target == all || $target == deb ]]; then
    scripts/package-deb.sh "$bundle"
  fi
  if [[ $target == all || $target == appimage ]]; then
    dir="$work/FileTrans.AppDir"
    mkdir -p "$dir"
    cp -a "$bundle/." "$dir/"
    cp scripts/filetrans.{desktop,svg} "$dir/"
    ln -s filetrans "$dir/AppRun"
    ARCH=x86_64 appimagetool "$dir" "$root/dist/FileTrans-x86_64.AppImage"
  fi
fi
if $android; then
  out="$root/$project/src/main/jniLibs"
  (cd core && cargo ndk --platform 29 -t arm64-v8a -t x86_64 -o "$out" build --features bridge --release)
  (cd app && flutter build apk --release --target-platform android-arm64,android-x64)
  cp app/build/app/outputs/flutter-apk/app-release.apk dist/FileTrans-test.apk
fi
