#!/bin/zsh
# Fanfold를 이 맥에서 빌드해 ~/Applications에 설치한다. 다시 실행하면 새 버전으로 업데이트하고, 만든 폴더와 앱 목록은 그대로 둔다.
set -euo pipefail
cd "${0:A:h}"
DEST=${FANFOLD_DEST:-$HOME/Applications}; APP=$DEST/Fanfold.app; IN="Contents/Library/LoginItems/Fanfold 도우미.app"
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
die() { echo "$1" >&2; exit 1; }
idof() { plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null || true; }
stop() { local p; for p in $(lsof -t "$1" 2>/dev/null || true); do kill $p 2>/dev/null && sleep 0.5 || true; done; }

[[ $(sw_vers -productVersion | cut -d. -f1) -ge 14 ]] || die "macOS 14 이상이 필요해요."
xcode-select -p >/dev/null 2>&1 && xcrun --find swiftc >/dev/null 2>&1 || die "애플 개발 도구가 필요해요. 터미널에서 'xcode-select --install'을 실행해 설치한 뒤 다시 해 주세요."
[[ ! -e $APP || $(idof "$APP") == local.dockfoldermaker ]] || die "$APP 은 다른 앱이에요. 옮긴 뒤 다시 해 주세요."

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
TARGET=$(uname -m)-apple-macosx14.0
echo "빌드하는 중… (1분쯤 걸려요)"

# plist <파일> <이름> <식별자> <실행 파일> [추가 항목]
plist() { cat > "$1" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$2</string>
<key>CFBundleIdentifier</key><string>$3</string>
<key>CFBundleExecutable</key><string>$4</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
${5:-}
</dict></plist>
P
}

# 1. Fanfold 앱. 새 폴더는 이 앱을 복사해서 만든다.
C=$T/Fanfold.app/Contents; mkdir -p $C/MacOS $C/Resources
swiftc -O -swift-version 5 -target $TARGET main.swift -o $C/MacOS/DockFolder
cp icons/*.svg icons/icon.png icons/LICENSE-RemixIcon.txt $C/Resources/
echo '[]' > $C/Resources/default.json
plist $C/Info.plist Fanfold local.dockfoldermaker DockFolder '<key>DockFolderMaker</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>None</string>
<key>LSItemContentTypes</key><array><string>com.apple.application-bundle</string></array>
</dict></array>'
codesign --force --sign - $T/Fanfold.app 2>/dev/null           # 서명 전에는 묶음 안의 그림을 못 읽을 수 있다
$C/MacOS/DockFolder --makericon $C/Resources/icon.icns

# 2. 도우미(마우스를 올리면 펼치기). 내용이 같으면 설치된 것을 그대로 쓴다. 다시 만들면 손쉬운 사용 권한이 풀린다.
SUM=$(cat hover.swift icons/icon.png | shasum | cut -d' ' -f1); H=$T/Fanfold.app/$IN; mkdir -p "${H:h}"; NEWHELPER=1
if [[ $(cat "$APP/$IN/Contents/Resources/source.sum" 2>/dev/null) == $SUM ]]; then ditto "$APP/$IN" "$H"; NEWHELPER=
else
  mkdir -p "$H/Contents/MacOS" "$H/Contents/Resources"
  swiftc -O -swift-version 5 -target $TARGET hover.swift -o "$H/Contents/MacOS/DockFolderHover"
  cp $C/Resources/icon.icns "$H/Contents/Resources/"; echo $SUM > "$H/Contents/Resources/source.sum"
  plist "$H/Contents/Info.plist" "Fanfold 도우미" local.dockfolderhover DockFolderHover
  codesign --force --sign - "$H" 2>/dev/null
fi
codesign --force --sign - $T/Fanfold.app 2>/dev/null
codesign --verify --strict $T/Fanfold.app

# 3. 이미 만든 폴더들을 새 코드로 바꾼다. 이름, 식별자, 앱 목록은 그대로다.
mkdir -p "$DEST"
for A in "$DEST"/*.app(N); do
  [[ $(idof "$A") == local.dockfolder.* ]] || continue
  N=$T/new.app; O=$T/old.app; rm -rf $N $O; ditto "$A" $N                 # 사본을 고친 뒤 맞바꾼다
  rm -f $N/Icon$'\r'; xattr -d com.apple.FinderInfo $N 2>/dev/null || true
  cp $C/MacOS/DockFolder $N/Contents/MacOS/; cp $C/Resources/{*.svg,icon.png,LICENSE-RemixIcon.txt} $N/Contents/Resources/
  codesign --force --sign - $N 2>/dev/null
  stop "$A/Contents/MacOS/DockFolder"; mv "$A" $O; mv $N "$A"; stop $O/Contents/MacOS/DockFolder
  "$A/Contents/MacOS/DockFolder" --seticon
  [[ -n ${FANFOLD_DEST:-} ]] || open -g "$A" --args --idle
  echo "업데이트: ${A:t:r}"
done

# 4. Fanfold를 제자리에 놓는다. 예전 이름('폴더 만들기')으로 설치된 것은 휴지통으로 옮긴다.
OLD=$DEST/"폴더 만들기.app"
if [[ $(idof "$OLD") == local.dockfoldermaker ]]; then
  stop "$OLD/Contents/Library/LoginItems/폴더 도우미.app/Contents/MacOS/DockFolderHover"
  $C/MacOS/DockFolder --uninstall "$OLD"
fi
stop "$APP/$IN/Contents/MacOS/DockFolderHover"; [[ ! -e $APP ]] || mv "$APP" $T/old-maker.app
mv $T/Fanfold.app "$APP"
"$APP/Contents/MacOS/DockFolder" --seticon
echo "설치했어요: $APP"
[[ -z ${FANFOLD_DEST:-} ]] || exit 0                                       # 시험용 위치면 여기까지

$LSREG -f "$APP"
if [[ -n $NEWHELPER ]]; then
  tccutil reset Accessibility local.dockfolderhover >/dev/null 2>&1 || true   # 옛 도우미의 권한이 남아 있으면 스위치를 켜도 듣지 않는다
  open -g "$APP/$IN"; sleep 2                                              # 도우미가 켜져야 목록에 나타난다
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
  echo
  echo "마우스를 올려 펼치려면 권한이 필요해요."
  echo "방금 열린 '손쉬운 사용' 화면에서 'Fanfold 도우미'를 켜 주세요. 나중에 켜도 돼요."
  if [[ -t 0 ]]; then read -r "?켰거나 건너뛰려면 엔터를 누르세요. " || true; fi
else
  open -g "$APP/$IN"
fi
FOLDERS=(); for A in "$DEST"/*.app(N); do [[ $(idof "$A") != local.dockfolder.* ]] || FOLDERS+=("$A"); done
if (( ! $#FOLDERS )); then echo "첫 폴더의 이름을 적어 주세요."; open "$APP"; fi
