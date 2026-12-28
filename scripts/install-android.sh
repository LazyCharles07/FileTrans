#!/usr/bin/env bash
# 手机和平板均从文件管理器或浏览器打开同一个 APK。
set -euo pipefail
cd "$(dirname "$0")/.."
apk=dist/FileTrans-test.apk
if [[ ! -s "$apk" ]]; then
  echo "未找到 $apk，请先执行 scripts/build.sh android" >&2
  exit 1
fi
if (( $# > 1 )) || [[ $# == 1 && "$1" != --share ]]; then
  echo '用法 ./scripts/install-android.sh [--share]' >&2
  exit 2
fi

echo "Android 测试安装包 $PWD/$apk"
sha256sum "$apk"
if [[ ${1:-} == --share ]]; then
  exec python3 scripts/share_apk.py
fi
echo '请将 APK 复制到手机或平板，在设备上点开安装。'
echo '在可信局域网内，可运行 ./scripts/install-android.sh --share 临时分享此安装包。'
