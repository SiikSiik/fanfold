#!/bin/zsh
# Fanfold와 만든 폴더를 휴지통으로 옮기고 독에서 뺀다. 폴더 안에 넣었던 앱들은 지우지 않는다.
set -euo pipefail
DEST=${FANFOLD_DEST:-$HOME/Applications}; APP=$DEST/Fanfold.app; H="$APP/Contents/Library/LoginItems/Fanfold 도우미.app/Contents/MacOS/DockFolderHover"
idof() { plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null || true; }
stop() { local p; for p in $(lsof -t "$1" 2>/dev/null || true); do kill $p 2>/dev/null && sleep 0.5 || true; done; }
[[ $(idof "$APP") == local.dockfoldermaker ]] || { echo "Fanfold가 설치되어 있지 않아요." >&2; exit 1; }
LIST=(); for A in "$DEST"/*.app(N); do [[ $(idof "$A") != local.dockfolder.* ]] || LIST+=("$A"); done
echo "휴지통으로 옮길 것:"; for A in "$APP" $LIST; do echo "  ${A:t:r}"; done
[[ ${1:-} == --yes ]] || { read -q "R?계속할까요? (y/n) " || { echo; exit 1; }; echo; }
[[ -n ${FANFOLD_DEST:-} ]] || { "$H" --unregister || true; }
stop "$H"; for A in $LIST; do stop "$A/Contents/MacOS/DockFolder"; done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; ditto "$APP" $T/Fanfold.app       # 자기 자신도 지워야 하므로 사본으로 실행
$T/Fanfold.app/Contents/MacOS/DockFolder --uninstall "$APP" $LIST
[[ -n ${FANFOLD_DEST:-} ]] || tccutil reset Accessibility local.dockfolderhover >/dev/null 2>&1 || true
echo "지웠어요. 앱 목록은 ~/Library/Application Support/DockFolder에 남아 있어요. 필요 없으면 그 폴더도 지우세요."
