// Fanfold: 독에 넣어 쓰는 앱 폴더. 앱 하나가 폴더 하나입니다.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 'Fanfold' 앱(새 폴더를 만드는 앱)인지. 같은 프로그램을 Info.plist 표시로 구분한다.
let isMaker = Bundle.main.object(forInfoDictionaryKey: "DockFolderMaker") as? Bool == true

// MARK: - 저장소

final class Store: ObservableObject {
    @Published private(set) var apps: [String]
    private var saved: [String] = []                     // 파일에 저장된 목록
    let file: URL
    let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "DockFolder"

    init() {
        if let p = ProcessInfo.processInfo.environment["DOCKFOLDER_CONFIG"] {
            file = URL(fileURLWithPath: p)
        } else {
            let id = Bundle.main.bundleIdentifier ?? "dockfolder"
            file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("DockFolder/\(id).json")
        }
        let fallback = Bundle.main.url(forResource: "default", withExtension: "json")
        apps = Store.read(file) ?? fallback.flatMap(Store.read) ?? []
        saved = apps
    }

    static func read(_ url: URL) -> [String]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    }

    func add(_ urls: [URL]) {
        let new = urls.map { $0.resolvingSymlinksInPath().path }
            .filter { $0.hasSuffix(".app") && $0 != Bundle.main.bundlePath }
        var next = apps
        for p in new where !next.contains(p) { next.append(p) }
        onAdd(Array(next.dropFirst(apps.count)))
        save(next)
        DispatchQueue.main.async { self.onChange() }
    }

    var onAdd: ([String]) -> Void = { _ in }             // 새 앱이 목록에 들어가기 직전
    var onChange: () -> Void = {}                        // 개수가 바뀌어 창 크기를 다시 맞춰야 할 때

    /// 새 버전이 다른 위치에 설치되고 옛 앱이 지워졌으면(예: Photoshop 2026 -> 2027) 새 앱으로 바꾼다. 못 찾으면 그대로 둔다.
    func followMoved() {
        let fm = FileManager.default, key = "appIDs"
        let known = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        var next: [String] = [], ids: [String: String] = [:]
        for p in apps {
            var path = p, id = known[p]
            if fm.fileExists(atPath: p) { id = Bundle(path: p)?.bundleIdentifier ?? id }
            else if let q = Store.successor(of: p, id: id) { path = q; id = Bundle(path: q)?.bundleIdentifier }
            if !next.contains(path) { next.append(path) }
            if let id { ids[path] = id }
        }
        if ids != known { UserDefaults.standard.set(ids, forKey: key) }
        if next != apps { save(next) }
    }

    /// 사라진 앱의 새 위치. 식별자가 같은 앱을 먼저 찾고, 식별자를 모르면 연도만 뺀 이름이 같은 앱을 찾는다.
    static func successor(of path: String, id: String?) -> String? {
        let fm = FileManager.default, roots = ["/Applications", NSHomeDirectory() + "/Applications"]
        func bare(_ p: String) -> String { ((p as NSString).lastPathComponent as NSString).deletingPathExtension.replacingOccurrences(of: " 20[0-9]{2}$", with: "", options: .regularExpression) }
        var found: [String]
        if let id {
            found = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).map(\.path)
        } else {
            found = roots.flatMap { root in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).flatMap { n -> [String] in
                let d = root + "/" + n
                return n.hasSuffix(".app") ? [d] : ((try? fm.contentsOfDirectory(atPath: d)) ?? []).filter { $0.hasSuffix(".app") }.map { d + "/" + $0 }
            } }.filter { bare($0) == bare(path) }
        }
        found = found.filter { p in p != path && roots.contains { p.hasPrefix($0 + "/") } && Bundle(path: p)?.executableURL.map { fm.isExecutableFile(atPath: $0.path) } == true }   // 설치 중인 앱은 빼고
        func version(_ p: String) -> String { Bundle(path: p)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
        return found.max { version($0).compare(version($1), options: .numeric) == .orderedAscending }
    }

    /// 끄는 동안 화면의 순서만 바꾼다. 손을 떼면 commit()으로 저장한다.
    func move(_ path: String, to i: Int) {
        guard let from = apps.firstIndex(of: path), from != i, apps.indices.contains(i) else { return }
        apps.insert(apps.remove(at: from), at: i)
    }
    func commit() { save(apps) }
    func remove(_ path: String) {
        save(apps.filter { $0 != path })
        DispatchQueue.main.async { self.onChange() }
    }

    /// 반투명 아이콘은 사용자 지정 아이콘으로 넣어야 한다. 앱에 든 icns로 두면 macOS가 뒤에 회색 판을 깐다.
    func applyIcon(live: Bool = false) {
        guard ProcessInfo.processInfo.environment["DOCKFOLDER_CONFIG"] == nil else { return }
        cardArt = [:]                                    // 켜져 있는 동안 앱 그림이 바뀌었을 수 있다
        let icon = isMaker ? makerIcon() : folderIcon(apps)
        NSWorkspace.shared.setIcon(icon, forFile: Bundle.main.bundlePath)
        if live { DockRefresh.show(icon) }
    }
    func applyIconIfMissing() {
        if !FileManager.default.fileExists(atPath: Bundle.main.bundlePath + "/Icon\r") { applyIcon() }
    }

    private func save(_ next: [String]) {
        guard next != saved else { apps = next; return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            try enc.encode(next).write(to: file, options: .atomic)
            apps = next; saved = next
            applyIcon(live: true)
        } catch { NSAlert(error: error).runModal() }
    }
}

// MARK: - 아이콘 조정값

/// 모든 폴더가 함께 쓰는 아이콘 값. 그림자 값은 카드 한 변에 대한 비율이다.
/// 값을 다시 고를 때는 `DockFolder --tune`으로 슬라이더 창을 열고, 나온 값을 여기에 옮긴다.
struct IconStyle: Equatable {
    var shadowX = 0.09, shadowY = 0.015                  // 오른쪽, 아래쪽이 +
    var shadowAlpha = 0.18, shadowBlur = 0.20
    var light = 1.42                                     // 조명 세기
    var edge = 0.73                                      // 외곽선 진하기
}
var iconStyle = IconStyle()

// MARK: - 폴더 아이콘

/// 오른쪽으로 내려가는 큰 카드가 앞(왼쪽 아래)에서 뒤(오른쪽 위)로 이어지고, 폴더 밖은 잘리는 모습. 첫 번째 앱이 맨 앞이다.
/// 그림자와 번짐은 크기에 따라 달라지므로, 1024로 한 번 그린 뒤 그 그림을 줄여 각 크기를 만든다.
func folderIcon(_ apps: [String]) -> NSImage {
    let out = NSImage(size: NSSize(width: 1024, height: 1024))
    guard let full = png(drawFolder(apps), 1024), let big = NSImage(data: full) else { return out }
    for px in [1024, 512, 256, 128, 64, 32] {
        guard let d = png(big, px), let rep = NSBitmapImageRep(data: d) else { continue }
        rep.size = NSSize(width: px, height: px)
        out.addRepresentation(rep)
    }
    return out
}

/// 구도는 폴더 한 변을 1로 본 비율(사용자가 그린 시안을 잰 값).
enum StackLayout {
    static let maxCards = 5
    static let side: CGFloat = 0.76                      // 카드 한 변
    static let cosT: CGFloat = 0.866, sinT: CGFloat = 0.5 // 30도 기울기
    static let step = CGPoint(x: 0.14, y: 0.08)          // 뒤 카드로 갈수록 오른쪽, 위로
    static let front = CGPoint(x: -0.02, y: 0.28)        // 맨 앞 카드의 왼쪽 위 모서리(위에서부터)
}

func drawFolder(_ apps: [String]) -> NSImage {
    NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
        let box = NSRect(x: 100, y: 100, width: 824, height: 824), f = box.width
        let shape = NSBezierPath(roundedRect: box, xRadius: 250, yRadius: 250)
        NSGradient(starting: NSColor(white: 1, alpha: 0.42), ending: NSColor(white: 1, alpha: 0.22))!.draw(in: shape, angle: -90)
        let rim = NSBezierPath(roundedRect: box.insetBy(dx: 5, dy: 5), xRadius: 245, yRadius: 245)
        defer { NSColor(white: 1, alpha: 0.75).setStroke(); rim.lineWidth = 10; rim.stroke() }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return true }
        shape.addClip()
        typealias L = StackLayout
        let cards = Array(apps.prefix(L.maxCards)), s = L.side * f
        let spare = CGFloat(L.maxCards - cards.count) / 2   // 앱이 적으면 남는 만큼 가운데로 옮긴다
        for (i, path) in cards.enumerated().reversed() {
            let k = CGFloat(i) + spare
            let one = cards.count == 1                   // 하나뿐이면 정가운데
            let x = box.minX + (one ? 0.5 - L.side * L.cosT / 2 : L.front.x + k * L.step.x) * f
            let top = box.maxY - (one ? 0.5 - L.side * (1 + L.sinT) / 2 : L.front.y - k * L.step.y) * f
            ctx.saveGState()
            ctx.translateBy(x: x, y: top - s)
            ctx.concatenate(CGAffineTransform(a: L.cosT, b: -L.sinT, c: 0, d: 1, tx: 0, ty: 0))
            drawCard(path, in: CGRect(x: 0, y: 0, width: s, height: s), ctx)
            ctx.restoreGState()
        }
        return true
    }
}

/// 시스템이 아이콘을 아직 못 불러왔으면 빈 그림을 줄 때가 있어서, 그림이 채워질 때까지 잠깐 다시 시도한다.
var shadowScale: CGFloat = 1                             // 그림자는 그리는 크기를 따라가지 않아서, 1024보다 작게 그릴 때 맞춰 준다
var cardArt: [String: (icon: NSImage, tint: NSColor)] = [:]
private func art(_ path: String) -> (icon: NSImage, tint: NSColor) {
    if let a = cardArt[path] { return a }
    let i = loadedIcon(path), a = (icon: i, tint: edgeTint(i))
    cardArt[path] = a
    return a
}

private func loadedIcon(_ path: String) -> NSImage {
    var last = NSImage()
    for _ in 0..<12 {
        last = NSWorkspace.shared.icon(forFile: path)
        if let d = png(last, 512), let rep = NSBitmapImageRep(data: d) {
            var filled = 0
            for y in stride(from: 16, to: 512, by: 32) { for x in stride(from: 16, to: 512, by: 32) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { filled += 1 } }
            if filled > 40, let img = NSImage(data: d) { return img }   // 256곳 중 40곳 이상 칠해져 있으면 정상
        }
        usleep(40_000)
    }
    return last
}

private func cardPath(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: r.width * radius, cornerHeight: r.width * radius, transform: nil)
}

func drawCard(_ path: String, in rect: CGRect, _ ctx: CGContext, shadow: Bool = true, shade: Bool = true, radius: CGFloat = 0.235) {
    let s = rect.width
    ctx.saveGState()                                     // 빛의 반대쪽(오른쪽 아래)으로 지는 은은한 그림자. 이 그림에서는 세로 +가 아래쪽
    if shadow { ctx.setShadow(offset: CGSize(width: s * iconStyle.shadowX * shadowScale, height: s * iconStyle.shadowY * shadowScale), blur: s * iconStyle.shadowBlur * shadowScale, color: NSColor.black.withAlphaComponent(iconStyle.shadowAlpha).cgColor) }
    ctx.addPath(cardPath(rect, radius)); ctx.setFillColor(NSColor.darkGray.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(cardPath(rect, radius)); ctx.clip()
    let (icon, tint) = art(path)
    // 덜 둥글면 앱 그림의 원래 둥근 모서리 밖이 비므로, 크게 키운 그림을 먼저 깔아 바탕색으로 채운다
    if radius < 0.235 { icon.draw(in: rect.insetBy(dx: -s * 0.32, dy: -s * 0.32)); ctx.addPath(cardPath(rect, 0.26)); ctx.clip() }
    icon.draw(in: rect.insetBy(dx: -s * 0.14, dy: -s * 0.14))
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(cardPath(rect, radius)); ctx.clip()
    light(rect, ctx, shade: shade)
    ctx.restoreGState()
    // 가장자리: 앱 색을 밝힌 얇은 선. 빛을 받는 위쪽은 또렷하고 아래로 갈수록 흐려진다
    let line = s * 0.013
    ctx.saveGState()
    ctx.addPath(cardPath(rect.insetBy(dx: line / 2, dy: line / 2), radius)); ctx.setLineWidth(line)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    let e = CGFloat(iconStyle.edge)
    fade(ctx, [(1, e, 0), (1, 0.8 * e, 0.35), (1, 0.45 * e, 1)], tint: tint, from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.maxX * 0.5, y: rect.minY))
    ctx.restoreGState()
}

/// 아이콘 바탕의 가장자리 색을 뽑아, 같은 계열에서 밝기를 올린 색.
private func edgeTint(_ icon: NSImage) -> NSColor {
    let n = 128
    guard let d = png(icon, n), let rep = NSBitmapImageRep(data: d) else { return .white }
    var sum = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0)), count: CGFloat = 0
    // 투명 여백(약 10%) 바로 안쪽 띠에서, 둥근 모서리를 뺀 네 변을 찍는다
    for i in stride(from: 40, to: 88, by: 3) { for k in 18...21 {
        for (x, y) in [(i, k), (i, n - 1 - k), (k, i), (n - 1 - k, i)] {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.9 else { continue }
            sum.r += c.redComponent; sum.g += c.greenComponent; sum.b += c.blueComponent; count += 1
        }
    } }
    guard count > 0 else { return .white }
    let c = NSColor(deviceRed: sum.r / count, green: sum.g / count, blue: sum.b / count, alpha: 1)
    return NSColor(deviceHue: c.hueComponent, saturation: c.saturationComponent * 0.6, brightness: min(1, c.brightnessComponent * 0.6 + 0.5), alpha: 1)
}

/// (밝기, 불투명도, 위치)로 된 그러데이션. tint를 주면 밝기 대신 그 색을 쓴다.
private func fade(_ ctx: CGContext, _ stops: [(CGFloat, CGFloat, CGFloat)], tint: NSColor? = nil, from: CGPoint, to: CGPoint) {
    let colors = stops.map { (tint?.withAlphaComponent($0.1) ?? NSColor(white: $0.0, alpha: $0.1)).usingColorSpace(.deviceRGB)!.cgColor } as CFArray
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: stops.map(\.2))!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// 왼쪽 위에서 비치는 은은한 조명: 위쪽은 살짝 밝게, 아래쪽은 살짝 어둡게.
private func light(_ r: CGRect, _ ctx: CGContext, shade: Bool) {
    let s = r.width, v = CGFloat(iconStyle.light)
    fade(ctx, [(1, 0.17 * v, 0), (1, 0.045 * v, 0.35), (1, 0, 0.55)], from: CGPoint(x: r.minX + s * 0.35, y: r.maxY), to: CGPoint(x: r.minX + s * 0.55, y: r.minY))
    if shade { fade(ctx, [(0, 0, 0.45), (0, 0.20 * v, 1)], from: CGPoint(x: r.minX + s * 0.35, y: r.maxY), to: CGPoint(x: r.minX + s * 0.65, y: r.minY)) }
}

func png(_ image: NSImage, _ px: Int) -> Data? { bitmap(image, px)?.representation(using: .png, properties: [:]) }

func bitmap(_ image: NSImage, _ px: Int) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

// MARK: - 격자 창

// 아이콘 그림은 자체 투명 여백이 약 10% 있어서, 88pt 칸이면 눈에 보이는 크기는 약 72pt.
let iconSize: CGFloat = 88, labelHeight: CGFloat = 15, cellGap: CGFloat = 8, sidePad: CGFloat = 18, corner: CGFloat = 32
let headerHeight: CGFloat = 46                          // 오른쪽 위 버튼 줄
let margin: CGFloat = 40                                // 창 둘레의 투명한 여백(그림자 자리)
let trashSize: CGFloat = 56, trashSpace: CGFloat = 70   // 폴더 위 지우기 원과 그 자리

/// 앱 개수에 따른 격자 배치 계산. 좌표는 폴더 왼쪽 위 기준.
struct GridMetrics {
    let count: Int
    var cols: Int { min(max(count, 1), count > 12 ? 5 : count == 4 ? 2 : 3) }
    var rows: Int { max(1, (count + cols - 1) / cols) }
    var pitch: CGSize { CGSize(width: iconSize + cellGap, height: iconSize + labelHeight + cellGap) }
    var size: CGSize {
        let w = count == 0 ? 220 : sidePad * 2 + CGFloat(cols) * pitch.width - cellGap
        return CGSize(width: w, height: headerHeight + CGFloat(rows) * pitch.height - cellGap + sidePad + 7)
    }
    func center(_ i: Int) -> CGPoint {
        CGPoint(x: sidePad + CGFloat(i % cols) * pitch.width + iconSize / 2,
                y: headerHeight + CGFloat(i / cols) * pitch.height + (iconSize + labelHeight) / 2)
    }
    func index(at p: CGPoint) -> Int {
        let c = min(max(Int((p.x - sidePad + cellGap / 2) / pitch.width), 0), cols - 1)
        let r = min(max(Int((p.y - headerHeight + cellGap / 2) / pitch.height), 0), rows - 1)
        return min(r * cols + c, count - 1)
    }
    var trash: CGPoint { CGPoint(x: size.width / 2, y: -trashSpace / 2) }
    func overTrash(_ p: CGPoint) -> Bool { hypot(p.x - trash.x, p.y - trash.y) < trashSize / 2 + 22 }
}

/// Remix Icon (https://remixicon.com) 아이콘
func remix(_ name: String) -> Image {
    let img = Bundle.main.url(forResource: name, withExtension: "svg").flatMap(NSImage.init(contentsOf:)) ?? NSImage()
    img.isTemplate = true
    return Image(nsImage: img).resizable().renderingMode(.template)
}

/// AppKit으로 직접 그릴 때 쓰는, 색을 입힌 아이콘
func tinted(_ name: String, _ color: NSColor, _ side: CGFloat) -> NSImage {
    let img = Bundle.main.url(forResource: name, withExtension: "svg").flatMap(NSImage.init(contentsOf:)) ?? NSImage()
    return NSImage(size: NSSize(width: side, height: side), flipped: false) { r in img.draw(in: r); color.setFill(); r.fill(using: .sourceAtop); return true }
}

struct HeaderButton: View {
    let icon: String, help: String
    var size: CGFloat = 18                               // 아이콘 크기. 누르는 원은 10 더 크다
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            remix(icon).frame(width: size, height: size).frame(width: size + 10, height: size + 10)
                .background(Circle().fill(.primary.opacity(hover ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).opacity(0.8).onHover { hover = $0 }.help(help).accessibilityLabel(help)
    }
}

/// 좁은 칸에 맞게 줄인 이름. 정확한 버전은 마우스를 올리면 경로로 보인다.
func appLabel(_ path: String) -> String {
    var n = FileManager.default.displayName(atPath: path)
    if n.hasSuffix(".app") { n.removeLast(4) }
    return n.replacingOccurrences(of: "Adobe ", with: "").replacingOccurrences(of: " 20[0-9]{2}$", with: "", options: .regularExpression)
}

struct AppCell: View {
    let path: String
    let lifted: Bool
    let open: () -> Void
    let remove: () -> Void
    @State private var hover = false

    var label: String { appLabel(path) }
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: iconSize, height: iconSize)
            Text(label).font(.system(size: 11, weight: .regular)).lineLimit(1).truncationMode(.middle)
                .shadow(color: Color(nsColor: .windowBackgroundColor).opacity(0.7), radius: 3)
                .frame(height: labelHeight).opacity(lifted ? 0 : 1)
        }
        .frame(width: iconSize, height: iconSize + labelHeight)
        .background(RoundedRectangle(cornerRadius: 18).fill(.primary.opacity(hover && !lifted ? 0.12 : 0)))
        .contentShape(Rectangle())
        .opacity(FileManager.default.fileExists(atPath: path) ? 1 : 0.35)
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .help(path)
        .contextMenu { Button("폴더에서 제거", action: remove) }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction(.default, open)
    }
}

struct FolderActions {
    var open: (String) -> Void = { _ in }
    var addApp: () -> Void = {}
    var newFolder: () -> Void = {}
    var rename: () -> Void = {}
    var dragging: (Bool) -> Void = { _ in }
}

/// 끄는 동안 나타나는 지우기 원
func trashCircle(hot: Bool, shown: Bool) -> some View {
    remix("delete-bin-line").frame(width: 24, height: 24)
        .foregroundStyle(hot ? Color.white : Color.black.opacity(0.75))
        .frame(width: trashSize, height: trashSize)
        .background(Circle().fill(hot ? Color.black : Color.white).shadow(color: .black.opacity(0.25), radius: 8, y: 3))
        .scaleEffect(!shown ? 0.6 : hot ? 1.18 : 1).opacity(shown ? 1 : 0)
        .animation(.spring(duration: 0.22), value: hot).animation(.spring(duration: 0.22), value: shown)
        .allowsHitTesting(false)
}

struct FolderView: View {
    @ObservedObject var store: Store
    let actions: FolderActions
    @State private var drag: (path: String, at: CGPoint)?

    var body: some View {
        let g = GridMetrics(count: store.apps.count)
        let hot = drag.map { g.overTrash($0.at) } ?? false
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: corner, style: .circular).strokeBorder(.white.opacity(0.9), lineWidth: 1.5).allowsHitTesting(false)
            HStack(spacing: 2) {
                HeaderButton(icon: "pencil-fill", help: "폴더 이름 바꾸기", action: actions.rename)
                HeaderButton(icon: "folder-add-fill", help: "새 폴더 만들기", action: actions.newFolder)
                HeaderButton(icon: "add-line", help: "앱 추가", action: actions.addApp)
            }
            .frame(width: g.size.width - sidePad - 4, height: headerHeight + 6, alignment: .trailing)
            if store.apps.isEmpty {
                Text("＋를 눌러 앱을 추가하세요").font(.system(size: 12, weight: .medium)).opacity(0.7)
                    .frame(width: g.size.width, height: g.size.height)
                    .allowsHitTesting(false)
            }
            trashCircle(hot: hot, shown: drag != nil).position(g.trash)
            ForEach(Array(store.apps.enumerated()), id: \.element) { i, p in
                let mine = drag?.path == p
                AppCell(path: p, lifted: mine, open: { actions.open(p) }, remove: { store.remove(p) })
                    .scaleEffect(mine ? (hot ? 0.5 : 1.08) : 1)
                    .shadow(color: .black.opacity(mine ? 0.3 : 0), radius: 10, y: 5)
                    .position(mine ? drag!.at : g.center(i))
                    .zIndex(mine ? 1 : 0)
                    .animation(mine ? nil : .spring(duration: 0.25), value: i)
                    .gesture(reorder(p, g))
            }
        }
        .frame(width: g.size.width, height: g.size.height)
        .coordinateSpace(name: "folder")
        .padding(margin).padding(.top, trashSpace)
    }

    func reorder(_ p: String, _ g: GridMetrics) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("folder"))
            .onChanged { v in
                if drag == nil { actions.dragging(true) }
                drag = (p, v.location)
                // 지우기 원 쪽으로 올리는 동안에는 순서를 건드리지 않는다.
                if v.location.y > 0 { store.move(p, to: g.index(at: v.location)) }
            }
            .onEnded { v in
                let out = g.overTrash(v.location)
                withAnimation(.spring(duration: 0.25)) { drag = nil }
                if out { store.remove(p) } else { store.commit() }
                actions.dragging(false)
            }
    }
}

/// 시스템 블러에서 불투명한 막을 걷어낸 배경.
/// 레이어 이름(fill, tone)은 공개 API가 아니라서, macOS가 바뀌어 못 찾으면 기본 재질로 보인다.
let blurRadius: CGFloat = 18                            // 시스템 기본은 30. 작을수록 뒤가 또렷하다
let fillStrength: Float = 0.1                           // 흰(다크 모드는 검은) 막의 세기. 0 = 블러만, 1 = 시스템 기본

/// 폴더와 이름 창의 배경. thin()은 시스템 재질의 값을 우리 값으로 다시 맞춘다.
protocol Backdrop: NSView {
    var strength: Float { get set }
    var layerState: String { get }
    func thin()
}

final class ClearBlurView: NSVisualEffectView, Backdrop {
    var strength = fillStrength
    override func updateLayer() { super.updateLayer(); thin() }
    override func layout() { super.layout(); thin() }
    func thin() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in layer?.sublayers?.flatMap({ $0.sublayers ?? [] }) ?? [] {
            if l.name?.lowercased() == "backdrop", l.filters?.contains(where: { ($0 as? NSObject)?.value(forKey: "name") as? String == "gaussianBlur" }) == true {
                l.setValue(blurRadius, forKeyPath: "filters.gaussianBlur.inputRadius")
            }
            if l.name == "fill" { l.opacity = strength }
            if l.name == "tone" || l.name == "Chameleon" { l.isHidden = true }
        }
        CATransaction.commit()
    }
    var layerState: String {
        (layer?.sublayers?.flatMap { $0.sublayers ?? [] } ?? []).filter { ["backdrop", "fill", "tone"].contains($0.name?.lowercased()) }
            .map { "\($0.name!) op=\($0.opacity) hidden=\($0.isHidden) r=\($0.value(forKeyPath: "filters.gaussianBlur.inputRadius") ?? "-")" }.joined(separator: ", ")
    }
}

/// 리퀴드 글라스 값. 시스템 기본은 굴절 60, 폭 20, 블러 4.
struct GlassStyle: Equatable {
    var bend: CGFloat = 76                               // 가장자리에서 뒤가 휘는 정도
    var depth: CGFloat = 32                              // 휘어지는 테두리의 폭
    var blur: CGFloat = 7
    var milk: CGFloat = 0.73                             // 뿌연 정도(흰 막)
    var color: CGFloat = 3                               // 비치는 색의 진하기(1 = 그대로)
}
var glassStyle = GlassStyle()
private func currentGlass() -> GlassStyle { glassStyle }
/// 버튼 막대는 좁아서 휘는 폭을 좁히고, 뒤가 더 비치게 한다.
let barGlass = GlassStyle(bend: 46, depth: 16, blur: 4, milk: 0.22, color: 1.6)

/// 굴절이 큰 리퀴드 글라스 배경. 필터 이름과 값은 공개 API가 아니라서, 못 찾으면 기본 글라스로 보인다.
@available(macOS 26, *)
final class GlassView: NSView, Backdrop {
    var strength = fillStrength
    private let glass = NSGlassEffectView(), veil = NSView()
    private let own: GlassStyle?                         // 없으면 모두가 쓰는 glassStyle을 따른다
    init(corner: CGFloat = corner, style: GlassStyle? = nil) {
        own = style
        super.init(frame: .zero)
        wantsLayer = true
        glass.cornerRadius = corner
        veil.wantsLayer = true; veil.layer?.backgroundColor = .white; veil.layer?.cornerRadius = corner
        for v in [glass, veil] { v.frame = bounds; v.autoresizingMask = [.width, .height]; addSubview(v) }
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); thin() }
    private func lens(_ l: CALayer?) -> CALayer? {
        guard let l else { return nil }
        if l.filters?.contains(where: { ($0 as? NSObject)?.value(forKey: "name") as? String == "glassBackground" }) == true { return l }
        return l.sublayers?.lazy.compactMap { self.lens($0) }.first
    }
    func thin() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let glassStyle = own ?? currentGlass()
        veil.layer?.opacity = max(Float(glassStyle.milk), strength)   // 글을 읽는 창은 너무 투명하지 않게
        if let l = lens(glass.layer) {
            let v: [String: Any] = ["inputInnerRefractionAmount": -glassStyle.bend, "inputInnerRefractionHeight": glassStyle.depth,
                                    "inputBlurRadius": glassStyle.blur, "inputFaceColorMatrixWhite": 1.0, "inputFaceColorMatrixBlack": 0.08,
                                    "inputFaceColorMatrixSaturation": glassStyle.color, "inputFaceColorMatrixFillColor": NSColor.clear.cgColor]
            for (k, x) in v { l.setValue(x, forKeyPath: "filters.glassBackground.\(k)") }
        }
        CATransaction.commit()
    }
    var layerState: String {
        guard let l = lens(glass.layer) else { return "렌즈 없음" }
        return ["inputInnerRefractionAmount", "inputInnerRefractionHeight", "inputBlurRadius", "inputFaceColorMatrixBlack"]
            .map { "\($0.dropFirst(5))=\(l.value(forKeyPath: "filters.glassBackground.\($0)") ?? "-")" }.joined(separator: " ") + " 막=\(veil.layer?.opacity ?? -1)"
    }
}

/// 블러 둘레에 부드러운 그림자만 그린다. 시스템 창 그림자는 어두운 테두리 선이 같이 붙어서 쓰지 않는다.
final class ShadowView: NSView {
    var onClick: () -> Void = {}
    var topSpace: CGFloat = 0                            // 위쪽에 더 비워 둘 자리(지우기 원)
    var folderRect: NSRect { NSRect(x: margin, y: margin, width: bounds.width - margin * 2, height: bounds.height - margin * 2 - topSpace) }
    /// 내용 뷰가 누름을 여기까지 넘겨주기도 하므로, 폴더 바깥을 눌렀을 때만 닫는다.
    override func mouseDown(with event: NSEvent) {
        if !folderRect.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: folderRect, xRadius: corner, yRadius: corner)
        let outside = NSBezierPath(rect: bounds)
        outside.append(shape); outside.windingRule = .evenOdd
        outside.addClip()                                // 반투명한 안쪽이 어두워지지 않게 바깥만
        let sh = NSShadow()
        sh.shadowColor = .black.withAlphaComponent(0.28); sh.shadowBlurRadius = 24; sh.shadowOffset = NSSize(width: 0, height: -6)
        sh.set()
        NSColor.black.setFill(); shape.fill()
    }
    override func setFrameSize(_ n: NSSize) { super.setFrameSize(n); needsDisplay = true }
}

final class FolderPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    /// 입력을 받는 창이 아닐 때의 첫 누르기는 SwiftUI가 버려서 카드가 안 잡힌다. 누르는 순간 먼저 입력을 받게 한다.
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown || e.type == .rightMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(e)
    }
}

/// false면 전에 쓰던 반투명 블러로 돌아간다.
let useGlass = true

func blurBackdrop(corner: CGFloat = corner) -> ClearBlurView {
    let fx = ClearBlurView()
    fx.material = .hudWindow; fx.blendingMode = .behindWindow; fx.state = .active
    let mask = NSImage(size: NSSize(width: corner * 2 + 1, height: corner * 2 + 1), flipped: false) {
        NSBezierPath(roundedRect: $0, xRadius: corner, yRadius: corner).fill(); return true
    }
    mask.capInsets = NSEdgeInsets(top: corner, left: corner, bottom: corner, right: corner)
    mask.resizingMode = .stretch
    fx.maskImage = mask
    return fx
}

/// 배경(글라스 또는 블러)과 둘레에 직접 그린 그림자.
func blurBox(_ content: NSView, topSpace: CGFloat) -> (ShadowView, Backdrop) {
    let fx: Backdrop
    if #available(macOS 26, *), useGlass { fx = GlassView() } else { fx = blurBackdrop() }
    let box = ShadowView()
    box.topSpace = topSpace
    for v in [fx, content] { box.addSubview(v); v.translatesAutoresizingMaskIntoConstraints = false }
    // 내용은 지우기 원과 끌고 있는 아이콘이 폴더 밖으로 나올 수 있게 창 전체를 덮는다.
    NSLayoutConstraint.activate([
        fx.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: margin),
        fx.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -margin),
        fx.topAnchor.constraint(equalTo: box.topAnchor, constant: margin + topSpace),
        fx.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -margin),
        content.leadingAnchor.constraint(equalTo: box.leadingAnchor),
        content.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        content.topAnchor.constraint(equalTo: box.topAnchor),
        content.bottomAnchor.constraint(equalTo: box.bottomAnchor),
    ])
    return (box, fx)
}

/// 'Fanfold' 앱 아이콘.
/// icons/icon.png를 폴더와 같은 둥근 네모에 담는다. 그림이 없으면 더하기 모양으로 그린다.
func makerIcon() -> NSImage {
    let base = folderIcon([]), art = Bundle.main.url(forResource: "icon", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    return NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { r in
        let box = NSRect(x: 100, y: 100, width: 824, height: 824), shape = NSBezierPath(roundedRect: box, xRadius: 250, yRadius: 250)
        NSColor(white: art == nil ? 0.86 : 0.97, alpha: 1).setFill(); shape.fill()   // 흰 배경(Spotlight)에서도 보이게
        if let art {
            NSGraphicsContext.saveGraphicsState(); shape.addClip()
            NSGraphicsContext.current?.imageInterpolation = .high; art.draw(in: box)
            NSGraphicsContext.restoreGraphicsState()
            let line = NSBezierPath(roundedRect: box.insetBy(dx: 4, dy: 4), xRadius: 246, yRadius: 246); line.lineWidth = 8
            NSColor(white: 0, alpha: 0.1).setStroke(); line.stroke()
            return true
        }
        base.draw(in: r)
        let p = NSBezierPath(); p.lineWidth = 64; p.lineCapStyle = .round
        p.move(to: NSPoint(x: 512, y: 342)); p.line(to: NSPoint(x: 512, y: 682))
        p.move(to: NSPoint(x: 342, y: 512)); p.line(to: NSPoint(x: 682, y: 512))
        NSColor(white: 0.2, alpha: 0.85).setStroke(); p.stroke()
        return true
    }
}

// MARK: - 이름 입력 창

/// 알약 모양 버튼.
func pill(_ t: String, _ fg: Color, _ bg: Color, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(t).font(.system(size: 13, weight: .medium)).foregroundStyle(fg)
            .frame(maxWidth: .infinity).frame(height: 32).background(Capsule().fill(bg)).contentShape(Capsule())
    }.buttonStyle(.plain)
}

/// 개발용 아이콘 조정 창(--tune): 미리보기를 보면서 슬라이더로 값을 고른다. 저장은 하지 않는다.
struct TuneView: View {
    let apps: [String]
    let done: (Bool) -> Void
    @State private var style = iconStyle
    @State private var preview: NSImage?
    private let halo = Color(nsColor: .windowBackgroundColor).opacity(0.7)

    func redraw() {
        iconStyle = style
        shadowScale = 0.375; defer { shadowScale = 1 }   // 끄는 동안 매끄럽게 보이도록 384로 그린다
        guard let big = bitmap(drawFolder(apps), 384) else { return }
        let i = NSImage(size: big.size); i.addRepresentation(big); preview = i
    }
    var body: some View {
        VStack(spacing: 0) {
            Text("아이콘 조정").font(.system(size: 14, weight: .bold)).shadow(color: halo, radius: 3).frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .center, spacing: 18) {
                image(168); image(66)                    // 크게 한 번, 독에 가까운 크기로 한 번
            }
            .frame(height: 168)
            VStack(spacing: 9) {
                row("그림자 좌우", $style.shadowX, -0.12...0.12) { $0 == 0 ? "0" : String(format: "%@ %g", $0 > 0 ? "오른쪽" : "왼쪽", (abs($0) * 1000).rounded() / 10) }
                row("그림자 위아래", $style.shadowY, -0.12...0.12) { $0 == 0 ? "0" : String(format: "%@ %g", $0 > 0 ? "아래" : "위", (abs($0) * 1000).rounded() / 10) }
                row("그림자 농도", $style.shadowAlpha, 0...0.8, percent)
                row("그림자 번짐", $style.shadowBlur, 0...0.3, percent)
                row("조명", $style.light, 0...2.5, percent)
                row("외곽선", $style.edge, 0...1, percent)
            }
            .padding(.top, 6)
            HStack(spacing: 8) {
                pill("기본값", Color.primary, Color.primary.opacity(0.10)) { style = IconStyle() }
                pill("취소", Color.primary, Color.primary.opacity(0.10)) { done(false) }
                pill("적용", .white, Color.accentColor.opacity(0.9)) { iconStyle = style; done(true) }
            }
            .padding(.top, 18)
        }
        .padding(22).frame(width: 340)
        .overlay(RoundedRectangle(cornerRadius: corner, style: .circular).strokeBorder(.white.opacity(0.9), lineWidth: 1.5).allowsHitTesting(false))
        .padding(margin)
        .onAppear(perform: redraw)
        .onChange(of: style) { redraw() }
    }
    func percent(_ v: Double) -> String { String(format: "%.0f%%", v * 100) }
    @ViewBuilder func image(_ side: CGFloat) -> some View {
        if let preview { Image(nsImage: preview).resizable().interpolation(.high).frame(width: side, height: side) } else { Color.clear.frame(width: side, height: side) }
    }
    func row(_ name: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ text: @escaping (Double) -> String) -> some View {
        // 위치는 0.005, 나머지는 0.01 단위로 맞춘다. step을 주면 눈금이 그려져서 값만 다듬는다.
        let unit = range.lowerBound < 0 ? 200.0 : 100.0
        let snapped = Binding(get: { v.wrappedValue }, set: { v.wrappedValue = ($0 * unit).rounded() / unit })
        return HStack(spacing: 10) {
            Text(name).font(.system(size: 12)).frame(width: 76, alignment: .leading)
            Slider(value: snapped, in: range).controlSize(.small).accessibilityLabel(name)
            Text(text(v.wrappedValue)).font(.system(size: 11).monospacedDigit()).opacity(0.75).frame(width: 52, alignment: .trailing)
        }
        .shadow(color: halo, radius: 3)
    }
}

/// 개발용 글라스 조정 창(--glasstune): 옆에 띄운 폴더 미리보기의 배경을 실시간으로 바꾼다.
struct GlassTuneView: View {
    let changed: () -> Void
    let done: (Bool) -> Void
    @State private var style = glassStyle
    var body: some View {
        VStack(spacing: 0) {
            Text("리퀴드 글라스 조정").font(.system(size: 14, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 11) {
                row("굴절 세기", $style.bend, 0...300) { String(format: "%.0f", $0) }
                row("굴절 폭", $style.depth, 0...140) { String(format: "%.0f", $0) }
                row("블러", $style.blur, 0...30) { String(format: "%.1f", $0) }
                row("뿌연 정도", $style.milk, 0...0.8) { String(format: "%.0f%%", $0 * 100) }
                row("색 진하기", $style.color, 0...3) { String(format: "%.0f%%", $0 * 100) }
            }
            .padding(.vertical, 18)
            HStack(spacing: 8) {
                pill("처음 값", Color.primary, Color.primary.opacity(0.10)) { style = GlassStyle() }
                pill("취소", Color.primary, Color.primary.opacity(0.10)) { done(false) }
                pill("이 값으로", .white, Color.accentColor.opacity(0.9)) { done(true) }
            }
        }
        .padding(22).frame(width: 340)
        .background(RoundedRectangle(cornerRadius: corner, style: .circular).fill(Color(nsColor: .windowBackgroundColor).opacity(0.85)))
        .padding(margin)
        .onChange(of: style) { glassStyle = style; changed() }
    }
    func row(_ name: String, _ v: Binding<CGFloat>, _ range: ClosedRange<CGFloat>, _ text: @escaping (CGFloat) -> String) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.system(size: 12)).frame(width: 62, alignment: .leading)
            Slider(value: v, in: range).controlSize(.small).accessibilityLabel(name)
            Text(text(v.wrappedValue)).font(.system(size: 11).monospacedDigit()).opacity(0.75).frame(width: 40, alignment: .trailing)
        }
    }
}

/// 개발용 카드 조정 창(--cardtune): 둥글기와 간격을 고른다. 저장은 하지 않는다.
struct CardTuneView: View {
    let apps: [String]
    let done: (Bool) -> Void
    @State private var style = cardStyle
    var body: some View {
        let m = SpreadMetrics(count: apps.count), row = GlassTuneView(changed: {}, done: { _ in }).row
        VStack(spacing: 0) {
            Text("카드 모양 조정").font(.system(size: 14, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(Array(apps.enumerated()), id: \.element) { i, p in
                    Image(nsImage: slantImage(p)).position(m.center(i)).zIndex(Double(apps.count - i))
                }
            }
            .frame(width: m.size.width, height: m.size.height).frame(width: 440, height: 270)
            VStack(spacing: 11) {
                row("둥글기", $style.radius, 0.05...0.5) { String(format: "%.0f%%", $0 * 100) }
            }
            .padding(.vertical, 16)
            HStack(spacing: 8) {
                pill("처음 값", Color.primary, Color.primary.opacity(0.10)) { set(CardStyle()) }
                pill("취소", Color.primary, Color.primary.opacity(0.10)) { done(false) }
                pill("이 값으로", .white, Color.accentColor.opacity(0.9)) { done(true) }
            }
        }
        .padding(22).frame(width: 484).padding(margin)
        .onChange(of: style) { set(style) }
    }
    func set(_ v: CardStyle) { if v.radius != cardStyle.radius { slantCache = [:] }; cardStyle = v; style = v }
}

/// 누름을 받지 않아 어디를 잡아도 창이 끌리는 미리보기.
final class StillHost<V: View>: NSHostingView<V> { override func hitTest(_ p: NSPoint) -> NSView? { nil } }

enum PromptAnswer { case cancel, name(String), delete }

struct PromptView: View {
    let title: String, button: String
    let check: (String) -> String?                       // 쓸 수 없는 이름이면 안내 문구
    let done: (PromptAnswer) -> Void
    var deletable = false                                // 이름 바꾸기 창에만 삭제 버튼을 둔다
    @State var text: String
    @State var confirming = false
    @State private var problem: String?
    @FocusState private var focused: Bool
    private let halo = Color(nsColor: .windowBackgroundColor).opacity(0.7)

    func submit() {
        if let p = check(text) { problem = p } else { done(.name(text)) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 60, height: 60).padding(.leading, -5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) {
                    if deletable && !confirming { HeaderButton(icon: "delete-bin-line", help: "폴더 삭제", action: { confirming = true }).offset(x: 5, y: -5) }
                }
            // 쓸 수 없는 이름이면 제목 자리에 안내를 보여 준다(창 크기가 바뀌지 않게 한 줄로).
            Text(confirming ? "이 폴더를 삭제할까요?" : problem ?? title).font(.system(size: problem == nil || confirming ? 14 : 12, weight: .bold))
                .foregroundStyle(problem == nil || confirming ? Color.primary : Color.red)
                .lineLimit(1).minimumScaleFactor(0.7)
                .shadow(color: halo, radius: 3).frame(height: 18).padding(.top, 10)
            if confirming {
                Text("안에 든 앱은 지워지지 않아요.").font(.system(size: 12)).shadow(color: halo, radius: 3)
                    .frame(height: 34, alignment: .top).padding(.top, 10)
            } else {
                TextField("예: 제작", text: $text).textFieldStyle(.plain).font(.system(size: 14)).focused($focused)
                    .onSubmit(submit).onChange(of: text) { problem = nil }
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 17, style: .circular).fill(Color(nsColor: .textBackgroundColor).opacity(0.55)))
                    .overlay(RoundedRectangle(cornerRadius: 16.5, style: .circular).strokeBorder(.primary.opacity(0.15), lineWidth: 1))
                    .padding(.top, 10)
            }
            HStack(spacing: 8) {
                pill("취소", Color.primary, Color.primary.opacity(0.10)) { done(.cancel) }
                if confirming { pill("삭제", .white, Color.red.opacity(0.9)) { done(.delete) } }
                else { pill(button, .white, Color.accentColor.opacity(0.9), action: submit) }
            }
            .padding(.top, 12)
        }
        .padding(22).frame(width: 276)
        .overlay(RoundedRectangle(cornerRadius: corner, style: .circular).strokeBorder(.white.opacity(0.9), lineWidth: 1.5).allowsHitTesting(false))
        .padding(margin)
        .onAppear { focused = true }
    }
}

/// 입력 위치에서 깜빡이는 커서. 폴더 창에서 바로 넘어오면 macOS가 시스템 커서를 숨긴 채로 두어서 직접 그린다.
final class CaretView: NSView {
    private var last = NSRect.zero, since = Date()
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    func update() {
        guard let w = window, let tv = w.firstResponder as? NSTextView, let parent = superview else { isHidden = true; return }
        tv.insertionPointColor = .clear                  // 시스템 커서와 겹치지 않게
        let sel = tv.selectedRange()
        guard w.isKeyWindow, NSApp.isActive, sel.length == 0 else { isHidden = true; return }
        let r = parent.convert(w.convertFromScreen(tv.firstRect(forCharacterRange: sel, actualRange: nil)), from: nil)
        let f = NSRect(x: r.minX - 1, y: r.midY - 9, width: 2, height: 18)
        if f != last { last = f; since = Date(); frame = f }   // 글자를 넣거나 옮기는 동안에는 계속 보인다
        isHidden = Int(Date().timeIntervalSince(since) / 0.53) % 2 == 1
    }
}

final class PromptPanel: NSPanel {
    private var answer = PromptAnswer.cancel
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { finish(.cancel) }
    private func finish(_ t: PromptAnswer) { answer = t; NSApp.stopModal() }

    /// 폴더 창과 같은 반투명 창을 화면 가운데에 띄운다.
    private func present(_ host: NSView) -> ShadowView {
        let (box, fx) = blurBox(host, topSpace: 0)
        fx.strength = 0.35                               // 글을 읽는 창이라 폴더보다 막을 조금 더 둔다
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        level = .modalPanel; isMovableByWindowBackground = true
        contentView = box
        let size = host.fittingSize, f = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        setFrame(NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2 + f.height * 0.1, width: size.width, height: size.height), display: true)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        fx.thin()
        for t in Array(stride(from: 0.005, to: 0.2, by: 0.012)) + [0.4] { RunLoop.main.add(Timer(timeInterval: t, repeats: false) { _ in fx.thin() }, forMode: .common) }
        return box
    }

    static func tuneCards(_ apps: [String]) -> Bool {
        let p = PromptPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        _ = p.present(NSHostingView(rootView: CardTuneView(apps: apps) { [weak p] in p?.finish($0 ? .name("") : .cancel) }))
        p.isMovableByWindowBackground = false
        NSApp.runModal(for: p); p.orderOut(nil)
        if case .name = p.answer { return true }
        return false
    }

    static func tuneGlass() -> Bool {
        let store = Store(), (box, fx) = blurBox(StillHost(rootView: FolderView(store: store, actions: FolderActions())), topSpace: trashSpace)
        let size = GridMetrics(count: store.apps.count).size
        let sample = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        sample.isOpaque = false; sample.backgroundColor = .clear; sample.hasShadow = false
        sample.level = .modalPanel; sample.isMovableByWindowBackground = true; sample.worksWhenModal = true
        sample.contentView = box
        let p = PromptPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        _ = p.present(NSHostingView(rootView: GlassTuneView(changed: { fx.thin() }) { [weak p] in p?.finish($0 ? .name("") : .cancel) }))
        p.setFrameOrigin(NSPoint(x: p.frame.midX + 10, y: p.frame.minY))
        sample.setFrame(NSRect(x: p.frame.minX - size.width - margin * 2, y: p.frame.midY - size.height / 2 - margin, width: size.width + margin * 2, height: size.height + margin * 2 + trashSpace), display: true)
        sample.orderFrontRegardless()
        // 시스템이 값을 되돌려도 다시 맞춘다
        let keep = Timer(timeInterval: 0.1, repeats: true) { _ in fx.thin() }
        RunLoop.main.add(keep, forMode: .common)
        NSApp.runModal(for: p)
        keep.invalidate(); sample.orderOut(nil); p.orderOut(nil)
        if case .name = p.answer { return true }
        return false
    }

    /// 아이콘 조정 창. '적용'을 누르면 true.
    static func tune(_ apps: [String]) -> Bool {
        let p = PromptPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: TuneView(apps: apps) { [weak p] in p?.finish($0 ? .name("") : .cancel) })
        _ = p.present(host)
        p.isMovableByWindowBackground = false            // 슬라이더를 끌 때 창이 따라오지 않게
        NSApp.runModal(for: p)
        p.orderOut(nil)
        if case .name = p.answer { return true }
        return false
    }

    /// 폴더 창과 같은 반투명 창으로 이름을 묻는다.
    static func ask(_ title: String, button: String, initial: String, deletable: Bool = false, check: @escaping (String) -> String?) -> PromptAnswer {
        let p = PromptPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: PromptView(title: title, button: button, check: check,
                                                      done: { [weak p] in p?.finish($0) }, deletable: deletable, text: initial))
        let box = p.present(host)
        let caret = CaretView()
        caret.wantsLayer = true; caret.layer?.backgroundColor = NSColor.controlAccentColor.cgColor; caret.layer?.cornerRadius = 1
        caret.isHidden = true
        box.addSubview(caret)
        let blink = Timer(timeInterval: 0.03, repeats: true) { _ in caret.update() }
        RunLoop.main.add(blink, forMode: .common)
        NSApp.runModal(for: p)
        blink.invalidate()
        p.orderOut(nil)
        return p.answer
    }
}

// MARK: - 독 붙잡기

/// 폴더가 열려 있는 동안 독의 '자동으로 숨기기'를 잠깐 끈다. 닫을 때 되돌리면 독이 바로 내려간다.
/// 비공개 함수라서, macOS가 바뀌어 못 찾으면 붙잡지 않고 넘어간다.
enum DockHold {
    private static let lib = UnsafeMutableRawPointer(bitPattern: -2)
    private static let getter = dlsym(lib, "CoreDockGetAutoHideEnabled").map { unsafeBitCast($0, to: (@convention(c) () -> DarwinBoolean).self) }
    private static let setter = dlsym(lib, "CoreDockSetAutoHideEnabled").map { unsafeBitCast($0, to: (@convention(c) (DarwinBoolean) -> Void).self) }
    private static let key = "dockHeld"                  // 앱이 비정상 종료돼도 다음 실행 때 되돌리기 위한 표시

    private static var hides = true                      // 사용자가 독 자동 숨김을 쓰는지. 안 쓰면 늘 보이므로 기다리지 않는다
    static var heldByAnyone: Bool { hides && getter?().boolValue == false }
    static func hold() {
        hides = getter?().boolValue == true || (NSWorkspace.shared.runningApplications.contains { a in
            guard let id = a.bundleIdentifier, id.hasPrefix("local.dockfolder.") else { return false }
            return UserDefaults(suiteName: id)?.bool(forKey: key) == true || UserDefaults.standard.bool(forKey: key)
        })
        guard let getter, let setter, getter().boolValue else { return }   // 원래 꺼져 있으면 건드리지 않는다
        UserDefaults.standard.set(true, forKey: key)
        UserDefaults.standard.synchronize()
        setter(false)
    }
    static func release() {
        guard UserDefaults.standard.bool(forKey: key) else { return }
        setter?(true)
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// 독은 아이콘 파일이 바뀐 것을 알아채지 못하고, 새로 켜도 자기 저장소에 둔 옛 그림을 쓴다(실측). 그래서 두 단계로 바꾼다.
/// 1) 바로: 잠깐 일반 앱이 되어 실행 중인 앱의 아이콘으로 새 그림을 보여 준다. 숨은 앱으로 돌아가면 옛 그림이 다시 보인다.
/// 2) 독이 화면에서 내려간 틈에: 저장소를 비우고 독을 새로 켜서 새 그림을 굳힌 뒤 숨은 앱으로 돌아간다.
enum DockRefresh {
    private static let key = "dockIconStale"             // 굳히기 전에 앱이 꺼지면 다음에 켜질 때 이어서 한다
    private static var timer: Timer?
    static func show(_ icon: NSImage) {
        UserDefaults.standard.set(true, forKey: key)
        guard NSApp != nil else { return }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.applicationIconImage = icon
    }
    /// away: 마우스가 독에서 떨어져 있는지, busy: 이 폴더가 열려 있는지
    static func settle(busy: @escaping () -> Bool, away: @escaping () -> Bool) {
        guard UserDefaults.standard.bool(forKey: key) else { return }
        timer?.invalidate()
        var calm = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { t in
            // 다른 폴더가 열려 있으면(독을 붙잡고 있으면) 그것까지 닫힌 뒤에
            if busy() || !away() || DockHold.heldByAnyone || NSEvent.pressedMouseButtons != 0 { calm = Date(); return }
            guard Date().timeIntervalSince(calm) > 0.7 else { return }
            t.invalidate(); UserDefaults.standard.removeObject(forKey: key)
            var dir = [CChar](repeating: 0, count: 1024)
            if confstr(_CS_DARWIN_USER_CACHE_DIR, &dir, dir.count) > 0 { try? FileManager.default.removeItem(atPath: String(cString: dir) + "com.apple.dock.iconcache") }   // 독이 다시 만드는 임시 그림
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").forEach { kill($0.processIdentifier, SIGTERM) }
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

// MARK: - 새 폴더 만들기

struct FolderError: LocalizedError { let errorDescription: String? }

enum FolderMaker {
    static func validName(_ raw: String) throws -> String {
        let n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n.count <= 40, !n.hasPrefix("."), !n.contains("/"), !n.contains(":") else {
            throw FolderError(errorDescription: "/ 와 : 없이 1~40자로 적어 주세요.")
        }
        return n
    }

    /// 이 앱을 복사해 빈 폴더 앱을 만든다. 이미 있는 앱은 덮어쓰지 않는다.
    static func make(name: String, in dir: URL) throws -> URL {
        let fm = FileManager.default, dest = dir.appendingPathComponent("\(name).app")
        guard !fm.fileExists(atPath: dest.path) else { throw FolderError(errorDescription: "'\(name)'이라는 앱이 이미 있어요. 다른 이름을 써 주세요.") }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.copyItem(at: Bundle.main.bundleURL, to: dest)
        try? fm.removeItem(at: dest.appendingPathComponent("Contents/Library"))   // 'Fanfold'에만 든 도우미는 빼고 복사한다
        do { try prepare(dest, name: name, id: "local.dockfolder." + UUID().uuidString.lowercased(), apps: []) }
        catch { try? fm.removeItem(at: dest); throw error }                    // 방금 만든 것만 지운다
        LSRegisterURL(dest as CFURL, true)
        return dest
    }

    /// 복사해 둔 앱의 이름, 식별자, 기본 목록, 아이콘을 바꾸고 다시 서명한다.
    static func prepare(_ app: URL, name: String, id: String?, apps: [String]) throws {
        try? FileManager.default.removeItem(at: app.appendingPathComponent("Icon\r"))   // 남아 있으면 서명이 안 된다
        removexattr(app.path, "com.apple.FinderInfo", 0)
        let c = app.appendingPathComponent("Contents"), res = c.appendingPathComponent("Resources")
        let plist = c.appendingPathComponent("Info.plist")
        guard let info = NSMutableDictionary(contentsOf: plist) else { throw FolderError(errorDescription: "앱 정보를 읽지 못했어요.") }
        info["CFBundleName"] = name
        info.removeObject(forKey: "DockFolderMaker")     // 'Fanfold' 앱을 복사했어도 결과는 보통 폴더
        if let id { info["CFBundleIdentifier"] = id }
        try info.write(to: plist)
        try JSONEncoder().encode(apps).write(to: res.appendingPathComponent("default.json"))
        let icon = folderIcon(apps)
        try writeIcns(icon, to: res.appendingPathComponent("icon.icns"))
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run(); sign.waitUntilExit()
        guard sign.terminationStatus == 0 else { throw FolderError(errorDescription: "폴더 앱에 서명하지 못했어요.") }
        NSWorkspace.shared.setIcon(icon, forFile: app.path)
    }

    /// 이름을 바꾼 사본을 다 만든 뒤에 자리를 맞바꾼다. 중간에 실패하면 원래 앱이 그대로 남는다.
    /// 식별자는 그대로라서 앱 목록도 유지된다.
    static func rename(_ old: URL, to name: String, apps: [String]) throws -> URL {
        let fm = FileManager.default, dir = old.deletingLastPathComponent(), dest = dir.appendingPathComponent("\(name).app")
        let sameFile = dest.path.lowercased() == old.path.lowercased()         // 대소문자만 바꾸는 경우
        guard sameFile || !fm.fileExists(atPath: dest.path) else { throw FolderError(errorDescription: "'\(name)'이라는 앱이 이미 있어요. 다른 이름을 써 주세요.") }
        let tmp = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: old, create: true)
        defer { try? fm.removeItem(at: tmp) }
        let staged = tmp.appendingPathComponent("new.app"), aside = tmp.appendingPathComponent("old.app")
        try fm.copyItem(at: old, to: staged)
        try prepare(staged, name: name, id: nil, apps: apps)
        try fm.moveItem(at: old, to: aside)
        do { try fm.moveItem(at: staged, to: dest) } catch { try? fm.moveItem(at: aside, to: old); throw error }
        LSRegisterURL(dest as CFURL, true)
        return dest
    }

    static func writeIcns(_ img: NSImage, to url: URL) throws {
        let sizes = [16, 32, 128, 256, 512, 1024]
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, "com.apple.icns" as CFString, sizes.count, nil) else {
            throw FolderError(errorDescription: "아이콘을 만들지 못했어요.") }
        for s in sizes {
            if let p = png(img, s), let cg = NSBitmapImageRep(data: p)?.cgImage { CGImageDestinationAddImage(d, cg, nil) }
        }
        guard CGImageDestinationFinalize(d) else { throw FolderError(errorDescription: "아이콘을 만들지 못했어요.") }
    }

    static func tilePath(_ t: [String: Any]) -> String? {
        let f = (t["tile-data"] as? [String: Any])?["file-data"] as? [String: Any]
        return (f?["_CFURLString"] as? String).flatMap(URL.init(string:))?.path
    }

    static func tile(_ app: URL, name: String) -> [String: Any] {
        ["tile-type": "file-tile", "tile-data": [
            "file-label": name, "file-data": ["_CFURLString": URL(fileURLWithPath: app.path, isDirectory: true).absoluteString, "_CFURLStringType": 15] as [String: Any]] as [String: Any]]
    }
    /// 독 목록에서 이 폴더 바로 뒤에 새 폴더를 끼워 넣은 목록.
    static func inserting(_ app: URL, name: String, into tiles: [[String: Any]], after me: String) -> [[String: Any]] {
        var out = tiles
        out.insert(tile(app, name: name), at: tiles.firstIndex { tilePath($0) == me }.map { $0 + 1 } ?? tiles.count)
        return out
    }
    /// 같은 자리에서 이름과 경로만 바꾼 목록. 독에 없던 폴더면 그대로 둔다.
    static func replacing(_ old: String, with app: URL, name: String, in tiles: [[String: Any]]) -> [[String: Any]] {
        tiles.map { tilePath($0) == old ? tile(app, name: name) : $0 }
    }

    /// 독 목록에서 이 폴더만 뺀 목록.
    static func removing(_ path: String, from tiles: [[String: Any]]) -> [[String: Any]] { tiles.filter { tilePath($0) != path } }

    static let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")

    /// 이름을 묻는다. 이름 검사는 입력 창 안에서 바로 알려 준다.
    static func askName(_ title: String, button: String, initial: String = "", deletable: Bool = false) -> PromptAnswer {
        PromptPanel.ask(title, button: button, initial: initial, deletable: deletable) { raw in
            do {
                let n = try validName(raw)
                let taken = FileManager.default.fileExists(atPath: home.appendingPathComponent("\(n).app").path)
                return taken && n.lowercased() != initial.lowercased() ? "'\(n)'은(는) 이미 있는 이름이에요." : nil
            } catch { return error.localizedDescription }
        }
    }

    /// 새 폴더를 만들어 독에서 이 폴더 뒤(없으면 맨 끝)에 넣는다.
    static func askNew() {
        guard case .name(let raw) = askName("새 폴더 만들기", button: "만들기") else { return }
        do { try create(validName(raw)) } catch { NSAlert(error: error).runModal() }
    }
    static func create(_ name: String) throws {
        let app = try make(name: name, in: home)
        try updateDock { inserting(app, name: name, into: $0, after: Bundle.main.bundlePath) }
    }

    /// 폴더 앱을 휴지통으로 옮기고 독에서 뺀다. 휴지통으로 못 옮기면 독도 그대로 둔다.
    /// 앱 목록 파일은 남겨 두어, 휴지통에서 되돌리면 그대로 쓸 수 있다.
    @discardableResult static func delete(_ app: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: app, resultingItemURL: &trashed)
        try updateDock { removing(app.path, from: $0) }
        return trashed as URL?
    }

    static func updateDock(_ change: ([[String: Any]]) -> [[String: Any]]) throws {
        let dock = "com.apple.dock" as CFString, key = "persistent-apps" as CFString
        CFPreferencesAppSynchronize(dock)
        guard let tiles = CFPreferencesCopyAppValue(key, dock) as? [[String: Any]] else {
            throw FolderError(errorDescription: "독 목록을 읽지 못했어요. 홈 폴더의 Applications에서 폴더 앱을 독에 끌어다 놓아 주세요.") }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DockFolder")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: tiles, format: .xml, options: 0)
            .write(to: dir.appendingPathComponent("dock-backup.plist"))         // 바꾸기 직전 목록
        CFPreferencesSetAppValue(key, change(tiles) as CFArray, dock)
        CFPreferencesAppSynchronize(dock)
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").forEach { kill($0.processIdentifier, SIGTERM) }
    }
}

// MARK: - 펼쳐지는 카드

/// true면 네모난 창 대신, 독 아이콘에 쌓인 비스듬한 카드가 그 각도 그대로 펼쳐진다.
let useSpread = true
/// true면 카드가 독 뒤에서 나온다. false면 독 위에서 나온다.
let behindDock = true

/// 펼친 카드의 모양. radius는 한 변에 대한 비율, overlap은 옆 카드와 겹치는 폭.
struct CardStyle: Equatable {
    var radius: CGFloat = 0.275
    var overlap: CGFloat = 32
}
var cardStyle = CardStyle()

/// 펼쳐진 배치. 첫 번째 앱이 왼쪽 아래 맨 앞이고, 쌓인 방향 그대로 오른쪽 위로 이어진다.
struct SpreadMetrics {
    static let side: CGFloat = 96                        // 카드 한 변
    static let w = side * StackLayout.cosT, h = side * (1 + StackLayout.sinT)   // 기울어진 카드가 차지하는 크기
    static let barHeight: CGFloat = 108, barWidth: CGFloat = 42, barGap: CGFloat = 14   // 세로 버튼 막대. 31짜리 원 셋과 간격 2 둘(97)에 사방 여백 5.5
    let count: Int
    var maxWidth: CGFloat = 1100
    var dx: CGFloat { count < 2 ? 0 : min(Self.w - cardStyle.overlap, (maxWidth - Self.w) / CGFloat(count - 1)) }   // 앱이 많으면 겹쳐서 줄인다
    var dy: CGFloat { count < 2 ? 0 : min((Self.w - cardStyle.overlap) * 0.39, 230 / CGFloat(count - 1)) }
    var size: CGSize {
        count == 0 ? CGSize(width: Self.barWidth, height: Self.barHeight) : CGSize(width: Self.w + CGFloat(count - 1) * dx, height: Self.h + CGFloat(count - 1) * dy)
    }
    /// 카드 중심(왼쪽 위가 원점)
    func center(_ i: Int) -> CGPoint {
        CGPoint(x: Self.w / 2 + CGFloat(i) * dx, y: size.height - Self.h / 2 - CGFloat(i) * dy)
    }
    /// 버튼 막대의 중심. 마지막 카드의 오른쪽 옆에, 카드 옆변과 높이를 맞춘다.
    var bar: CGPoint {
        guard count > 0 else { return CGPoint(x: size.width / 2, y: size.height / 2) }
        let c = center(count - 1)
        return CGPoint(x: c.x + Self.w / 2 + Self.barGap + Self.barWidth / 2, y: c.y + Self.side * StackLayout.sinT / 2)
    }
    /// 휴지통의 중심. 버튼 막대 바로 위에 막대와 같은 폭의 원으로 늘 보인다.
    static let binGap: CGFloat = 8
    var trash: CGPoint { CGPoint(x: bar.x, y: bar.y - Self.barHeight / 2 - Self.binGap - Self.barWidth / 2) }
    func overTrash(_ p: CGPoint) -> Bool { hypot(p.x - trash.x, p.y - trash.y) < Self.barWidth / 2 + 14 }
    /// 끌고 있는 카드의 중심에 가장 가까운 자리
    func index(at p: CGPoint) -> Int { count < 2 ? 0 : min(max(Int(((p.x - Self.w / 2) / dx).rounded()), 0), count - 1) }
}

final class SpreadModel: ObservableObject {
    @Published var open = false
    @Published var arriving: [String] = []               // 방금 추가되어 아직 독 아이콘 안에 있는 앱
    @Published var origin = CGPoint.zero                 // 창 안에서 펼쳐진 배치의 왼쪽 위
    @Published var dock = CGPoint.zero                   // 창 안에서 독 아이콘의 중심
    @Published var dockSide: CGFloat = 60                // 독 아이콘에 그려진 폴더 한 변
    @Published var maxWidth: CGFloat = 1100
    let bar = SpreadModel.backdrop(), bin = SpreadModel.backdrop()   // 버튼 막대와 휴지통의 배경
    /// 휴지통 유리도 막대와 같은 값으로 맞춘다. 빼먹으면 휴지통만 시스템 기본색(뿌연 회색)으로 보인다.
    func thinBin() { for t in Array(stride(from: 0, to: 0.5, by: 0.012)) + [0.7] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [bin] in bin.thin() } } }
    private static func backdrop() -> Backdrop {
        let r = SpreadMetrics.barWidth / 2
        if #available(macOS 26, *), useGlass { return GlassView(corner: r, style: barGlass) }
        return blurBackdrop(corner: r)
    }
}

struct BarBlur: NSViewRepresentable {
    let view: Backdrop
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ v: NSView, context: Context) { view.thin() }
}

/// 기울어진 카드 모양(누르는 영역)
struct SlantShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = r.height / (1 + StackLayout.sinT), d = s * StackLayout.sinT
        return Path { p in p.move(to: r.origin); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + d)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY + s)); p.closeSubpath() }
    }
}

/// 독 아이콘과 같은 빛, 외곽선, 그림자로 그린 카드 한 장. 둘레에 그림자 자리(pad)가 있다.
private var slantCache: [String: NSImage] = [:]
let slantPad: CGFloat = 42
/// 앱이 없을 때 만든 빈 그림. 같은 자리에 다시 설치될 수 있어 폴더를 열 때마다 버리고 새로 그린다.
private var blanks: Set<String> = []
func forgetBlanks() { for p in blanks { slantCache[p] = nil; cardArt[p] = nil }; blanks = [] }
func slantImage(_ path: String) -> NSImage {
    if let i = slantCache[path] { return i }
    if !FileManager.default.fileExists(atPath: path) { blanks.insert(path) }
    typealias M = SpreadMetrics
    let full = NSSize(width: M.w + slantPad * 2, height: M.h + slantPad * 2), k: CGFloat = 2, px = Int(ceil(max(full.width, full.height) * k))
    let img = NSImage(size: NSSize(width: CGFloat(px) / k, height: CGFloat(px) / k), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return true }
        ctx.translateBy(x: slantPad, y: slantPad + M.h - M.side)
        ctx.concatenate(CGAffineTransform(a: StackLayout.cosT, b: -StackLayout.sinT, c: 0, d: 1, tx: 0, ty: 0))
        shadowScale = k; drawCard(path, in: CGRect(x: 0, y: 0, width: M.side, height: M.side), ctx, radius: cardStyle.radius); shadowScale = 1
        return true
    }
    guard let rep = bitmap(img, px), let cg = rep.cgImage?.cropping(to: CGRect(x: 0, y: CGFloat(px) - full.height * k, width: full.width * k, height: full.height * k)) else { return img }
    let out = NSImage(cgImage: cg, size: full)
    slantCache[path] = out
    return out
}

/// 구멍에 들어갈 때 쓰는, 기울이지 않은 정면 카드.
private var frontCache: [String: NSImage] = [:]
/// flat: 아래쪽 음영과 그림자를 뺀 그림. 구멍에 들어갈 때 쓴다.
func frontImage(_ path: String, flat: Bool = false) -> NSImage {
    let key = flat ? path + "#flat" : path
    if let i = frontCache[key] { return i }
    let side = SpreadMetrics.side, full = side + slantPad * 2, k: CGFloat = 2
    let img = NSImage(size: NSSize(width: full, height: full), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return true }
        shadowScale = k; drawCard(path, in: CGRect(x: slantPad, y: slantPad, width: side, height: side), ctx, shadow: !flat, shade: !flat, radius: cardStyle.radius); shadowScale = 1
        return true
    }
    guard let cg = bitmap(img, Int(full * k))?.cgImage else { return img }
    let out = NSImage(cgImage: cg, size: NSSize(width: full, height: full))
    if FileManager.default.fileExists(atPath: path) { frontCache[key] = out }
    return out
}

/// 정면 카드를 펼친 카드와 같은 각도로 기울인다. 1이면 펼친 카드 모양, 0이면 정면.
struct Slant: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat { get { amount } set { amount = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        let a = 1 + (StackLayout.cosT - 1) * amount, b = StackLayout.sinT * amount, c = CGPoint(x: size.width / 2, y: size.height / 2)
        return ProjectionTransform(CGAffineTransform(a: a, b: b, c: 0, d: 1, tx: c.x - a * c.x, ty: -b * c.x))
    }
}

struct SpreadCard: View {
    let path: String
    let quiet: Bool                                      // 끄는 중에는 어느 카드도 떠오르거나 이름을 보이지 않는다
    let open: () -> Void
    let remove: () -> Void
    let toFront: () -> Void
    @State private var over = false
    var body: some View {
        let hover = over && !quiet
        typealias M = SpreadMetrics
        return Image(nsImage: slantImage(path)).frame(width: M.w, height: M.h)
            .opacity(FileManager.default.fileExists(atPath: path) ? 1 : 0.35)
            .offset(y: hover ? -12 : 0)
            .overlay(alignment: .top) {
                Text(appLabel(path)).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 11).frame(height: 26)
                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)).shadow(color: .black.opacity(0.2), radius: 6, y: 2))
                    .offset(y: hover ? -34 : -20).opacity(hover ? 1 : 0).allowsHitTesting(false)
            }
            .contentShape(SlantShape())
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: hover)
            .onHover { over = $0 }
            .onTapGesture(perform: open)
            .contextMenu { Button("맨 앞으로", action: toFront); Button("폴더에서 제거", action: remove) }
            .accessibilityElement(children: .ignore).accessibilityLabel(appLabel(path)).accessibilityAddTraits(.isButton).accessibilityAction(.default, open)
    }
}

/// 버튼 막대와 휴지통의 그림자. 배경이 비치므로 막대 안쪽은 비워 두고 바깥에만 그린다.
private let barShadow = outerShadow(SpreadMetrics.barWidth, SpreadMetrics.barHeight), binShadow = outerShadow(SpreadMetrics.barWidth, SpreadMetrics.barWidth, drop: 1, blur: 7, alpha: 0.11)   // 막대에 그림자가 드리우면 휴지통만 떠 보여서, 틈(8) 안에서 끝나게 옅고 좁게
private func outerShadow(_ w: CGFloat, _ h: CGFloat, drop: CGFloat = 3, blur: CGFloat = 14, alpha: CGFloat = 0.22) -> NSImage {
    let pad: CGFloat = 30
    return NSImage(size: NSSize(width: w + pad * 2, height: h + pad * 2), flipped: false) { r in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return true }
        let bar = CGPath(roundedRect: CGRect(x: pad, y: pad, width: w, height: h), cornerWidth: w / 2, cornerHeight: w / 2, transform: nil)
        ctx.addRect(r); ctx.addPath(bar); ctx.clip(using: .evenOdd)
        let k = abs(ctx.userSpaceToDeviceSpaceTransform.a)   // 그림자는 화면 배율을 따라가지 않는다
        ctx.setShadow(offset: CGSize(width: 0, height: -drop * k), blur: blur * k, color: NSColor.black.withAlphaComponent(alpha).cgColor)
        ctx.addPath(bar); ctx.setFillColor(.black); ctx.fillPath()
        return true
    }
}

/// 지우기 구멍. 막대 위 휴지통 원이 검고 납작한 구멍으로 바뀌고, 카드는 정면으로 돌아서며 그 안에 비스듬히 반쯤 들어간다.
enum Hole {
    static let size = CGSize(width: 68, height: 23)
    static let cardScale: CGFloat = 0.46, tilt: Double = -11, lift: CGFloat = 8   // 구멍에 걸친 카드의 크기, 기울기, 구멍 중심보다 위로 나온 정도
}

/// 구멍에 걸친 카드가 위아래로 천천히 오르내리며 좌우로 살짝 갸웃거린다. amount가 0에서 1로 변하며 부드럽게 시작하고 멈춘다.
struct Bob: GeometryEffect {
    static let reach: CGFloat = 6, period = 1.5          // 가운데에서 위아래로 움직이는 거리, 한 번 오르내리는 시간(초)
    static let sway: CGFloat = 5                         // 기본 기울기에서 양쪽으로 도는 각도
    let phase: Double
    var amount: CGFloat
    var animatableData: CGFloat { get { amount } set { amount = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        // 맨 위와 맨 아래에서는 기본 기울기, 오르내리는 중간에 가장 많이 돈다
        let y = Self.reach * CGFloat(sin(phase)) * amount, turn = Self.sway * CGFloat(cos(phase)) * amount * .pi / 180
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        return ProjectionTransform(CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: turn)).concatenating(CGAffineTransform(translationX: c.x, y: c.y + y)))
    }
    static func phase(_ now: Date, since: Date) -> Double { now.timeIntervalSince(since) / period * 2 * .pi }
}

/// 구멍 앞쪽 가장자리 아래를 가리는 모양. drop이 클수록 가림선이 아래로 물러나 아무것도 가리지 않는다.
struct HoleMask: Shape {
    let at: CGPoint
    var drop: CGFloat
    var animatableData: CGFloat { get { drop } set { drop = newValue } }
    func path(in r: CGRect) -> Path {
        let y = at.y + max(0, drop), w = Hole.size.width / 2
        // 구멍 바로 위만 뚫린 곳이고, 가림선이 물러나 있을 때는 넓게 연다
        let open = max(0, drop) * 3 + 200
        return Path { p in
            p.addRect(CGRect(x: at.x - open, y: r.minY - 400, width: open * 2, height: y - r.minY + 400))
            p.addEllipse(in: CGRect(x: at.x - w, y: y - Hole.size.height / 2, width: w * 2, height: Hole.size.height))
        }
    }
}

struct SpreadView: View {
    @ObservedObject var store: Store
    @ObservedObject var model: SpreadModel
    let actions: FolderActions
    /// 끌고 있는 카드: 지금 중심, 마우스 위치(둘 다 배치 기준)
    @State private var drag: (path: String, center: CGPoint, mouse: CGPoint)?
    @State private var grab = CGSize.zero                // 잡은 곳에서 카드 중심까지
    /// 구멍에 놓아 떨어지는 카드. 목록에서는 이미 빠졌고, 구멍 자리는 놓은 순간에 고정한다(창 기준).
    @State private var fall: (path: String, at: CGPoint, id: UUID)?
    @State private var dropped = false
    @State private var bobStart = Date.distantPast       // 구멍에 들어간 때
    @State private var dragStart = Date()                // 끌기 시작한 때

    /// 접혔을 때: 독 아이콘 안에 쌓인 자리
    func stacked(_ i: Int) -> CGPoint {
        typealias L = StackLayout
        let f = model.dockSide, k = CGFloat(min(i, L.maxCards - 1)) + CGFloat(max(L.maxCards - store.apps.count, 0)) / 2
        return CGPoint(x: model.dock.x - f / 2 + (L.front.x + k * L.step.x + L.side * L.cosT / 2) * f,
                       y: model.dock.y - f / 2 + (L.front.y - k * L.step.y + L.side * (1 + L.sinT) / 2) * f)
    }
    var body: some View {
        let m = SpreadMetrics(count: store.apps.count, maxWidth: model.maxWidth), small = behindDock ? 0.6 : model.dockSide * StackLayout.side / SpreadMetrics.side   // 뒤에서는 독에 가려지므로 조금 크게 시작한다
        let hot = drag.map { m.overTrash($0.mouse) } ?? false
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(store.apps.enumerated()), id: \.element) { i, path in
                let mine = drag?.path == path, waiting = model.open && model.arriving.contains(path), c = mine ? (hot ? CGPoint(x: m.trash.x, y: m.trash.y - Hole.lift) : drag!.center) : m.center(i), p = waiting ? model.dock : model.open ? CGPoint(x: model.origin.x + c.x, y: model.origin.y + c.y) : stacked(i)
                SpreadCard(path: path, quiet: drag != nil, open: { actions.open(path) }, remove: { store.remove(path) }, toFront: { store.move(path, to: 0); store.commit() })
                    .scaleEffect(model.open && !waiting ? (mine ? (hot ? Hole.cardScale : 1.06) : 1) : small)
                    .position(p)
                    .zIndex(mine ? 1000 : Double(store.apps.count - i))
                    .gesture(reorder(path, i, m))
                    .animation(.spring(response: 0.325, dampingFraction: 0.75), value: hot)
                    // 뒤 카드가 조금씩 늦게 따라 나와서 부채처럼 펼쳐진다
                    .animation(model.open ? .spring(response: 0.42, dampingFraction: 0.71).delay(Double(i) * 0.025) : .easeIn(duration: 0.18), value: model.open)
                    .animation(.spring(response: 0.425, dampingFraction: 0.765), value: mine ? [] : store.apps)
                    .animation(.spring(response: 0.425, dampingFraction: 0.765), value: model.origin)
                    // 추가된 앱은 아래 독 아이콘에서 튀어나와 살짝 넘쳤다가 제자리에 멈춘다
                    .animation(.spring(response: 0.6, dampingFraction: 0.59), value: waiting)
                    .opacity(model.open && !waiting ? 1 : 0)
                    .animation(.easeOut(duration: 0.06), value: waiting)
                    // 구멍 가까이에서는 아래 '구멍에 들어가는 카드'가 대신 보인다. 벗어나면 제 크기로 돌아온 뒤 다시 바뀐다.
                    .animation(hot ? nil : .linear(duration: 0.01).delay(0.33)) { $0.opacity(mine && hot ? 0 : 1) }
                    // 움직임보다 먼저 또렷해지고, 접힐 때는 다 모일 무렵 사라진다
                    .animation(model.open ? .easeOut(duration: 0.065).delay(Double(i) * 0.025) : .easeIn(duration: 0.1).delay(0.1), value: model.open)
            }
            let inHole = hot || fall != nil, hole = fall?.at ?? CGPoint(x: model.origin.x + m.trash.x, y: model.origin.y + m.trash.y)
            holeView(armed: drag != nil, black: inHole, shown: fall == nil || !dropped).position(hole).zIndex(999)
            if let path = fall?.path ?? drag?.path {
                sinking(path, hole: hole, inHole: inHole).zIndex(1001)
            }
            VStack(spacing: 2) {
                HeaderButton(icon: "pencil-fill", help: "폴더 이름 바꾸기", size: 21, action: actions.rename)
                HeaderButton(icon: "folder-add-fill", help: "새 폴더 만들기", size: 21, action: actions.newFolder)
                HeaderButton(icon: "add-line", help: "앱 추가", size: 21, action: actions.addApp)
            }
            .frame(width: SpreadMetrics.barWidth, height: SpreadMetrics.barHeight)
            .background(BarBlur(view: model.bar).allowsHitTesting(false))
            .background(Image(nsImage: barShadow).allowsHitTesting(false))
            .overlay(RoundedRectangle(cornerRadius: SpreadMetrics.barWidth / 2, style: .circular).strokeBorder(.white.opacity(0.55), lineWidth: 1).allowsHitTesting(false))
            .position(x: model.origin.x + m.bar.x, y: model.origin.y + m.bar.y)
            .animation(model.open ? .spring(response: 0.425, dampingFraction: 0.765) : nil, value: store.apps)
            .animation(model.open ? .spring(response: 0.425, dampingFraction: 0.765) : nil, value: model.origin)
            .opacity(model.open ? 1 : 0)
            .animation(model.open ? .easeOut(duration: 0.2).delay(0.16) : .easeIn(duration: 0.08), value: model.open)
            binView(away: inHole || drag != nil)
                .position(x: model.origin.x + m.trash.x, y: model.origin.y + m.trash.y)
                .animation(model.open ? .spring(response: 0.425, dampingFraction: 0.765) : nil, value: store.apps)
                .animation(model.open ? .spring(response: 0.425, dampingFraction: 0.765) : nil, value: model.origin)
                .opacity(model.open && !store.apps.isEmpty ? 1 : 0)
                .animation(model.open ? .easeOut(duration: 0.2).delay(0.16) : .easeIn(duration: 0.08), value: model.open)
        }
        .coordinateSpace(name: "spread")
    }

    /// 늘 보이는 휴지통. 막대와 같은 재질, 폭, 아이콘 크기이고 평소에는 연하다. 카드를 끌기 시작하면 바로 검은 휴지통(holeView)에 자리를 내준다.
    static let binRest = 0.5
    func binView(away: Bool) -> some View {
        let side = SpreadMetrics.barWidth
        return remix("delete-bin-line").frame(width: 21, height: 21).opacity(0.8)
            .frame(width: side, height: side)
            .background(BarBlur(view: model.bin).allowsHitTesting(false))
            .background(Image(nsImage: binShadow).allowsHitTesting(false))
            .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 1).allowsHitTesting(false))
            .contentShape(Circle())
            .help("앱을 여기로 끌어다 놓으면 폴더에서 빠져요").accessibilityLabel("휴지통. 앱을 끌어다 놓으면 폴더에서 빠져요")
            .animation(away ? nil : .easeOut(duration: 0.15)) { $0.opacity(away ? 0 : Self.binRest) }
            .onChange(of: away) { _, gone in if !gone { model.thinBin() } }
    }

    /// 끄는 동안의 휴지통: 검은 원에 흰 아이콘. 카드가 가까이 오면 아이콘이 사라지고 원이 납작한 구멍이 된다.
    func holeView(armed: Bool, black: Bool, shown: Bool) -> some View {
        let side = SpreadMetrics.barWidth, icon = armed && !black
        // 색은 서서히 변하지 않고 바로 뒤집히고, 모양만 부드럽게 변한다
        return Ellipse().fill(Color.black).animation(nil) { $0.opacity(armed || black ? 1 : 0) }
            .frame(width: black ? Hole.size.width : side, height: black ? Hole.size.height : side)
            .overlay {
                remix("delete-bin-line").frame(width: 21, height: 21).foregroundStyle(.white)
                    // 구멍에서 돌아올 때는 원이 동그래질 무렵 나타난다
                    .animation(icon && bobStart > dragStart ? .easeOut(duration: 0.15).delay(0.12) : nil) { $0.opacity(icon ? 1 : 0) }
            }
            .frame(width: 120, height: 120)              // 크기가 변해도 중심이 튀지 않게 바깥 틀은 고정한다
            .animation(.spring(response: 0.4, dampingFraction: 0.74), value: black)
            .scaleEffect(shown ? 1 : 0.01).opacity(shown ? 1 : 0)
            // 카드가 다 떨어진 다음 구멍이 오므라든다
            .animation(shown ? nil : .easeInOut(duration: 0.22).delay(0.32), value: shown)
            .allowsHitTesting(false)
    }

    /// 구멍에 들어가는 카드 그림. 구멍 앞쪽 가장자리 아래로 내려간 부분은 보이지 않는다.
    func sinking(_ path: String, hole: CGPoint, inHole: Bool) -> some View {
        let free = drag.map { CGPoint(x: model.origin.x + $0.center.x, y: model.origin.y + $0.center.y) } ?? hole
        return ZStack(alignment: .topLeading) {
            Color.clear
            TimelineView(.animation) { t in
                // 음영 없는 그림 위에 음영 있는 그림을 겹쳐 두고, 구멍으로 갈 때 위의 것만 걷어 낸다
                ZStack { Image(nsImage: frontImage(path, flat: true)); Image(nsImage: frontImage(path)).opacity(inHole ? 0 : 1) }
                    .modifier(Slant(amount: inHole ? 0 : 1))
                    .rotationEffect(.degrees(inHole ? Hole.tilt : 0))
                    .scaleEffect(inHole ? Hole.cardScale : 1.06)
                    .modifier(Bob(phase: Bob.phase(t.date, since: bobStart), amount: inHole && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0))
            }
                .position(inHole ? CGPoint(x: hole.x, y: hole.y + (dropped ? 62 : -Hole.lift)) : free)
        }
        .mask(HoleMask(at: hole, drop: inHole ? 0 : 260))
        .animation(.spring(response: 0.4, dampingFraction: 0.74), value: inHole)
        // 투명도만 따로 다룬다. 다른 움직임에 섞이면 카드가 잠깐 비쳐 보인다.
        .animation(inHole ? nil : .linear(duration: 0.01).delay(0.33)) { $0.opacity(inHole ? 1 : 0) }
        .transition(.identity)
        .onChange(of: inHole) { _, now in if now { bobStart = Date() } }
        .allowsHitTesting(false)
    }

    func reorder(_ path: String, _ i: Int, _ m: SpreadMetrics) -> some Gesture {
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - model.origin.x, y: p.y - model.origin.y) }
        return DragGesture(minimumDistance: 5, coordinateSpace: .named("spread"))
            .onChanged { v in
                let at = local(v.location)
                if drag == nil {
                    actions.dragging(true)
                    fall = nil; dropped = false; dragStart = Date()
                    let s = local(v.startLocation), c = m.center(i)
                    grab = CGSize(width: c.x - s.x, height: c.y - s.y)
                }
                let c = CGPoint(x: at.x + grab.width, y: at.y + grab.height)
                drag = (path, c, at)
                if !m.overTrash(at) { store.move(path, to: m.index(at: c)) }
            }
            .onEnded { v in
                if m.overTrash(local(v.location)) {
                    let id = UUID()
                    fall = (path, CGPoint(x: model.origin.x + m.trash.x, y: model.origin.y + m.trash.y), id)
                    drag = nil
                    store.remove(path)
                    DispatchQueue.main.async { withAnimation(.easeIn(duration: 0.355)) { dropped = true } }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { if fall?.id == id { fall = nil; dropped = false } }
                } else {
                    withAnimation(.spring(response: 0.425, dampingFraction: 0.765)) { drag = nil }
                    store.commit()
                }
                actions.dragging(false)
            }
    }
}

// MARK: - 앱 추가 메뉴의 줄

/// 메뉴에서 체크한 앱. 체크한 순서대로 들어간다.
final class Picking {
    var paths: [String] = [] { didSet { onChange() } }
    var confirmed = false
    var onChange: () -> Void = {}
    func toggle(_ p: String) { if let i = paths.firstIndex(of: p) { paths.remove(at: i) } else { paths.append(p) } }
}

/// 눌러도 메뉴가 닫히지 않는 체크 줄. 모양은 시스템 메뉴 줄에 맞춘다.
final class PickRow: NSView {
    static let font = NSFont.menuFont(ofSize: 0), textX: CGFloat = 66
    static func width(_ n: String) -> CGFloat { textX + ceil((n as NSString).size(withAttributes: [.font: font]).width) + 24 }
    let path: String, name: String, picking: Picking, icon: NSImage
    init(path: String, name: String, picking: Picking, width: CGFloat) {
        self.path = path; self.name = name; self.picking = picking; icon = NSWorkspace.shared.icon(forFile: path)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 26)); autoresizingMask = .width
        setAccessibilityElement(true); setAccessibilityRole(.checkBox); setAccessibilityLabel(name)
    }
    required init?(coder: NSCoder) { nil }
    var on: Bool { picking.paths.contains(path) }
    override func accessibilityValue() -> Any? { on ? 1 : 0 }
    override func accessibilityPerformPress() -> Bool { flip(); return true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { flip() } }
    func flip() { picking.toggle(path); needsDisplay = true }
    override func draw(_ r: NSRect) {
        let lit = enclosingMenuItem?.isHighlighted == true, h = bounds.height
        if lit { NSColor.selectedContentBackgroundColor.setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 7, yRadius: 7).fill() }
        let c = NSRect(x: 15, y: h / 2 - 8, width: 16, height: 16)
        if on {
            (lit ? NSColor.white : .controlAccentColor).setFill(); NSBezierPath(ovalIn: c).fill()
            tinted("check-line", lit ? .controlAccentColor : .white, 12).draw(in: c.insetBy(dx: 2, dy: 2))
        } else {
            (lit ? NSColor.white : .labelColor.withAlphaComponent(0.17)).setStroke(); let ring = NSBezierPath(ovalIn: c.insetBy(dx: 0.6, dy: 0.6)); ring.lineWidth = 1.2; ring.stroke()
        }
        icon.draw(in: NSRect(x: 38, y: (h - 20) / 2, width: 20, height: 20))
        let a: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: lit ? NSColor.white : .labelColor], z = (name as NSString).size(withAttributes: a)
        (name as NSString).draw(at: NSPoint(x: Self.textX, y: (h - z.height) / 2), withAttributes: a)
    }
}

/// 맨 아래 가운데의 '다른 앱 선택…'
final class PickOther: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 190, height: 30)); autoresizingMask = .width
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel("다른 앱 선택…")
    }
    required init?(coder: NSCoder) { nil }
    override func accessibilityPerformPress() -> Bool { go(); return true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { go() } }
    func go() { guard let it = enclosingMenuItem, let act = it.action else { return }; it.menu?.cancelTracking(); NSApp.sendAction(act, to: it.target, from: it) }
    override func draw(_ r: NSRect) {
        let lit = enclosingMenuItem?.isHighlighted == true, b = NSRect(x: 12, y: 2, width: bounds.width - 24, height: 26), t = "다른 앱 선택…" as NSString
        if lit { NSColor.quaternaryLabelColor.setFill(); NSBezierPath(roundedRect: b, xRadius: 13, yRadius: 13).fill() }
        let a: [NSAttributedString.Key: Any] = [.font: PickRow.font, .foregroundColor: NSColor.labelColor], z = t.size(withAttributes: a)
        t.draw(at: NSPoint(x: b.midX - z.width / 2, y: b.midY - z.height / 2), withAttributes: a)
    }
}

/// '3개 추가' 버튼. 하나도 고르지 않았으면 흐리게 보이고 눌리지 않는다.
final class PickDone: NSView {
    let picking: Picking
    init(picking: Picking) {
        self.picking = picking
        super.init(frame: NSRect(x: 0, y: 0, width: 190, height: 38)); autoresizingMask = .width
        picking.onChange = { [weak self] in self?.needsDisplay = true }
        setAccessibilityElement(true); setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { nil }
    var title: String { picking.paths.isEmpty ? "추가" : "\(picking.paths.count)개 추가" }
    override func accessibilityLabel() -> String? { title }
    override func isAccessibilityEnabled() -> Bool { !picking.paths.isEmpty }
    override func accessibilityPerformPress() -> Bool { done(); return true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { done() } }
    func done() { guard !picking.paths.isEmpty else { return }; picking.confirmed = true; enclosingMenuItem?.menu?.cancelTracking() }
    override func draw(_ r: NSRect) {
        let ready = !picking.paths.isEmpty, lit = ready && enclosingMenuItem?.isHighlighted == true
        let b = NSRect(x: 12, y: 4, width: bounds.width - 24, height: 30)
        (ready ? NSColor.controlAccentColor : .quaternaryLabelColor).setFill(); let p = NSBezierPath(roundedRect: b, xRadius: b.height / 2, yRadius: b.height / 2); p.fill()
        if lit { NSColor(white: 0, alpha: 0.12).setFill(); p.fill() }
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: ready ? NSColor.white : .tertiaryLabelColor], z = (title as NSString).size(withAttributes: a)
        (title as NSString).draw(at: NSPoint(x: b.midX - z.width / 2, y: b.midY - z.height / 2), withAttributes: a)
    }
}

// MARK: - 앱

let hoverSignal = Notification.Name("local.dockfolder.hover")

final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let store = Store()
    var panel: FolderPanel!
    var host: NSHostingView<FolderView>!
    var closedAt = Date.distantPast
    var openedFiles = false
    var monitor: Any?
    var anchor = NSPoint.zero
    var safeZones: [NSRect] = []                         // 폴더 창과 독. 마우스가 이 안에 있으면 열어 둔다
    var leaveTimer: Timer?
    var fading = false
    var dragging = false
    var entered = false                                  // 마우스가 독이나 창에 들어온 적이 있는지
    var termSignal: DispatchSourceSignal?
    var away = NSPoint.zero                              // 사라질 때 움직일 거리
    var blur: Backdrop?
    let spread = SpreadModel()
    var hoverAt = Date.distantPast                       // 마우스를 올려서 열린 시각
    var byHover = false
    var barZone = NSRect.zero, cardZone = NSRect.zero, dockZone = NSRect.zero

    var picking = Picking()
    var landing = false
    override init() {
        super.init()
        store.onAdd = { [weak self] new in
            if useSpread, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { self?.spread.arriving = new; self?.landing = false }
        }
    }

    /// 추가된 앱을 독 아이콘에서 하나씩 튀어나오게 한다.
    func land(after delay: Double) {
        guard !landing, !spread.arriving.isEmpty else { return }
        landing = true                                   // 창을 새로 열 때 정한 시각을 뒤늦은 onChange가 앞당기지 않게
        for (k, p) in spread.arriving.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + Double(k) * 0.11) { [weak self] in self?.spread.arriving.removeAll { $0 == p } }
        }
    }

    func applicationWillTerminate(_ n: Notification) { DockHold.release() }

    func applicationDidFinishLaunching(_ n: Notification) {
        store.applyIconIfMissing()
        DockHold.release()                               // 지난번에 비정상 종료됐다면 독 설정부터 복구
        signal(SIGTERM, SIG_IGN)
        termSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSignal?.setEventHandler { NSApp.terminate(nil) }
        termSignal?.resume()
        let actions = FolderActions(
            open: { [weak self] in self?.launch($0) },
            addApp: { [weak self] in DispatchQueue.main.async { self?.showAddMenu() } },
            newFolder: { [weak self] in DispatchQueue.main.async { self?.askNewFolder() } },
            rename: { [weak self] in DispatchQueue.main.async { self?.askRename() } },
            dragging: { [weak self] in self?.dragging = $0; self?.entered = false })
        host = NSHostingView(rootView: FolderView(store: store, actions: actions))
        panel = FolderPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // 펼친 카드는 다른 앱 창보다는 위, 독보다는 바로 아래에 둔다. 그래서 독 뒤에서 솟아오른다.
        panel.level = useSpread && behindDock ? NSWindow.Level(Int(CGWindowLevelForKey(.dockWindow)) - 1) : .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        if useSpread { blur = spread.bar }
        panel.contentView = useSpread ? NSHostingView(rootView: SpreadView(store: store, model: spread, actions: actions)) : background(host)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self else { return }
            // 마우스를 올려 막 펼쳐진 순간에 습관처럼 누른 클릭은 닫기로 보지 않는다
            if e.type == .leftMouseDown, self.justHovered, NSMouseInRect(NSEvent.mouseLocation, self.dockZone, false) { return }
            self.hide()
        }
        // 도우미 앱(hover.swift)이 보내는 신호. object는 열 폴더의 식별자, "-"는 다른 아이콘으로 옮겨 갔다는 뜻이다.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(hovered(_:)), name: hoverSignal, object: nil, suspensionBehavior: .deliverImmediately)
        store.onChange = { [weak self] in if self?.panel.isVisible == true { self?.place(); self?.land(after: 0.05) } }
        if let a = CommandLine.arguments.first(where: { $0.hasPrefix("--hover=") }) { showByHover(a.dropFirst(8).split(separator: ",").compactMap { Double($0) }) }
        else if CommandLine.arguments.contains("--idle") { warm(); settleIcon() }   // 도우미가 미리 켜 둘 때
        else if !openedFiles { show() }
    }

    /// 창을 띄우지 않고 카드 그림과 배치를 미리 만들어 둔다. 처음 펼칠 때 기다리지 않게.
    func warm() {
        store.followMoved()
        store.apps.forEach { _ = slantImage($0) }
        anchor = NSEvent.mouseLocation; place(); panel.contentView?.layoutSubtreeIfNeeded()
    }

    var justHovered: Bool { panel.isVisible && !fading && Date().timeIntervalSince(hoverAt) < 0.8 }

    @objc func hovered(_ n: Notification) {
        guard let id = n.object as? String else { return }
        if id == Bundle.main.bundleIdentifier {
            showByHover((n.userInfo?["at"] as? String ?? "").split(separator: ",").compactMap { Double($0) })
        } else if panel.isVisible, !fading, !dragging, byHover || id != "-" { leaveTimer?.invalidate(); slideOut() }
    }

    func showByHover(_ at: [Double]) {
        if panel.isVisible && !fading { return }
        if NSApp.modalWindow != nil || NSApp.windows.contains(where: { $0 !== panel && $0.isVisible && $0.canBecomeKey }) { return }   // 이름을 묻는 중
        anchor = at.count == 2 ? NSPoint(x: at[0], y: at[1]) : NSEvent.mouseLocation
        hoverAt = Date()
        show(keepAnchor: true, hover: true)
        // 다른 폴더가 막 닫히며 독을 놓았을 수 있어 한 번 더 잡는다
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in if let self, self.panel.isVisible, !self.fading { DockHold.hold() } }
    }

    func background(_ content: NSView) -> NSView {
        let (box, fx) = blurBox(content, topSpace: trashSpace)
        box.onClick = { [weak self] in self?.hide() }
        box.wantsLayer = true                            // 열릴 때의 애니메이션에 필요
        blur = fx
        return box
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool {
        // 독 아이콘을 누르면 열린 창이 먼저 닫히므로, 방금 닫혔다면 '닫기'로 본다.
        if justHovered { return false }
        if panel.isVisible && !fading { hide() } else if fading { show() } else if Date().timeIntervalSince(closedAt) > 0.4 { show() }
        return false
    }

    func application(_ a: NSApplication, open urls: [URL]) {
        openedFiles = true
        store.add(urls)
        if panel != nil { show() } else { DispatchQueue.main.async { self.show() } }
    }

    func show(keepAnchor: Bool = false, hover: Bool = false) {
        byHover = hover
        if !panel.isVisible { forgetBlanks(); store.followMoved() }
        let mouseNow = keepAnchor ? anchor : NSEvent.mouseLocation
        let args = UserDefaults.standard.string(forKey: "showAt")?.split(separator: ",").compactMap { Double($0) }
        fading = false
        panel.alphaValue = 1
        anchor = args?.count == 2 ? NSPoint(x: args![0], y: args![1]) : mouseNow
        let wasOpen = panel.isVisible
        if useSpread, !wasOpen {                         // 움직임 없이 접어 둔 상태에서 시작
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { spread.open = false; place() }
            panel.contentView?.layoutSubtreeIfNeeded()
        } else { place() }
        // 마우스를 올린 것만으로는 쓰던 앱의 키보드 입력을 뺏지 않는다. 카드로 옮겨 가면 watchMouse가 받는다.
        if hover { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
        if useSpread { if !wasOpen { DispatchQueue.main.async { self.spread.open = true } } else { spread.open = true } } else if !wasOpen { popOut() }
        land(after: wasOpen ? 0.05 : 0.4)                 // 다른 카드가 다 펼쳐진 뒤에
        DockHold.hold()
        watchMouse()
        let fx = blur
        fx?.thin(); if useSpread { spread.thinBin() }
        // 첫 표시 때는 레이어가 조금 늦게 생기고, 시스템이 값을 되돌리기도 한다
        for t in Array(stride(from: 0, to: 0.2, by: 0.012)) + [0.4] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { fx?.thin() } }
        if UserDefaults.standard.bool(forKey: "debugLayout") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { NSLog("layers %@", fx?.layerState ?? "none") }
        }
    }

    /// 독 아이콘 쪽에서 작게 시작해 살짝 넘치게 커졌다가 제자리에 멈춘다. 창은 그대로 두고 그림만 움직여서 바로 누를 수 있다.
    func popOut() {
        guard let box = panel.contentView as? ShadowView, let layer = box.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.12
        layer.add(fade, forKey: "popFade")
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return }   // '동작 줄이기'면 나타나기만 한다
        let r = box.folderRect, m = box.convert(panel.convertPoint(fromScreen: anchor), from: nil)
        // 독을 향한 테두리 위, 아이콘과 나란한 점이 중심
        let px = away.x < 0 ? r.minX : away.x > 0 ? r.maxX : min(max(m.x, r.minX), r.maxX)
        let py = away.y < 0 ? r.minY : min(max(m.y, r.minY), r.maxY)
        let p = CGPoint(x: px - layer.anchorPoint.x * layer.bounds.width, y: py - layer.anchorPoint.y * layer.bounds.height)
        var t = CATransform3DMakeTranslation(p.x, p.y, 0)
        t = CATransform3DScale(t, 0.3, 0.3, 1)
        t = CATransform3DTranslate(t, -p.x, -p.y, 0)
        let pop = CASpringAnimation(keyPath: "transform")
        pop.mass = 1; pop.stiffness = 420; pop.damping = 26
        pop.fromValue = t; pop.toValue = CATransform3DIdentity
        pop.duration = pop.settlingDuration
        layer.add(pop, forKey: "pop")
    }

    /// 내용 크기에 맞춰 창을 놓는다. 앱을 제거해 크기가 바뀔 때도 쓴다.
    func place() {
        host.layoutSubtreeIfNeeded()
        let mouse = anchor
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
        let f = screen.frame, dock = UserDefaults(suiteName: "com.apple.dock")
        let side = dock?.string(forKey: "orientation") ?? "bottom"
        let cards = SpreadMetrics(count: store.apps.count, maxWidth: min(1100, f.width - 60))
        let size = useSpread ? cards.size : GridMetrics(count: store.apps.count).size
        let tiles = (dock?.array(forKey: "persistent-apps")?.count ?? 15) + 6
        let length = side == "bottom" ? f.width : f.height
        let tile = min(dock?.double(forKey: "tilesize") ?? 64, length / Double(tiles))
        let edge = tile + 34
        var o: NSPoint
        switch side {
        case "left": o = NSPoint(x: f.minX + edge, y: mouse.y - size.height / 2)
        case "right": o = NSPoint(x: f.maxX - edge - size.width, y: mouse.y - size.height / 2)
        default: o = NSPoint(x: mouse.x - size.width / 2, y: f.minY + edge + (useSpread ? 40 : -2))   // 펼친 카드는 독의 이름 말풍선 위에, 네모 창은 말풍선을 덮는 높이에
        }
        if useSpread, side == "bottom" {
            // 독의 이름 말풍선(아이콘 위 99~132)에 닿지 않는 만큼만 카드를 내린다. 좌우로 조금 비키면 더 내려갈 수 있다.
            let name = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent as NSString
            let half = ceil(name.size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width) / 2 + 14 + 5, top = f.minY + edge + 32 + 5
            func lowest(_ x0: CGFloat) -> CGFloat {
                var y: CGFloat = f.minY + edge + 6
                for i in 0..<store.apps.count {
                    let x: CGFloat = x0 + cards.center(i).x - SpreadMetrics.w / 2
                    let t: CGFloat = min(1, (mouse.x + half - x) / SpreadMetrics.w)
                    guard t > 0, x + SpreadMetrics.w > mouse.x - half else { continue }
                    let rise: CGFloat = CGFloat(i) * cards.dy + SpreadMetrics.side * StackLayout.sinT * (1 - t)   // 카드 아랫변은 오른쪽으로 갈수록 낮다
                    y = max(y, top - rise)
                }
                return y
            }
            var best = o.x, cost = CGFloat.infinity
            let reach: CGFloat = store.apps.count > 2 ? 24 : 0   // 카드가 한두 장이면 비켜도 이득이 없고 치우쳐 보인다
            for d in stride(from: -reach, through: reach, by: 1) {
                let c: CGFloat = lowest(o.x + d) + abs(d) * 0.3
                if c < cost { cost = c; best = o.x + d }
            }
            o = store.apps.isEmpty ? o : NSPoint(x: best, y: lowest(best))
        }
        let barSpace = useSpread && !store.apps.isEmpty ? SpreadMetrics.barGap + SpreadMetrics.barWidth : 0   // 카드 옆 버튼 막대 자리
        o.x = min(max(o.x, f.minX + 8), f.maxX - size.width - barSpace - 8)
        o.y = min(max(o.y, f.minY + 8), f.maxY - size.height - 32)
        if useSpread {
            // 카드가 독 아이콘에서 나오도록 창을 아이콘까지 넓힌다. 빈 곳은 투명해서 누르면 뒤로 전달된다.
            let c: NSPoint
            switch side {
            case "left": c = NSPoint(x: f.minX + 8 + tile / 2, y: mouse.y)
            case "right": c = NSPoint(x: f.maxX - 8 - tile / 2, y: mouse.y)
            default: c = NSPoint(x: mouse.x, y: f.minY + 8 + tile / 2)
            }
            var area = NSRect(origin: o, size: size).insetBy(dx: -300, dy: -300)   // 카드를 끌고 다닐 자리와, 앱이 늘 자리까지
                .union(NSRect(x: c.x - tile, y: c.y - tile, width: tile * 2, height: tile * 2)).intersection(f).integral
            // 열린 채 앱이 늘거나 줄면 창은 그대로 두고 카드만 움직인다. 창까지 바뀌면 카드가 한 번 튄다.
            if panel.isVisible, spread.open, panel.frame.contains(NSRect(origin: o, size: size).insetBy(dx: -120, dy: -120).intersection(f)) { area = panel.frame }
            panel.setFrame(area, display: true)
            spread.origin = CGPoint(x: o.x - area.minX, y: area.maxY - o.y - size.height)
            spread.dock = CGPoint(x: c.x - area.minX, y: area.maxY - c.y)
            spread.dockSide = tile * 0.8; spread.maxWidth = cards.maxWidth
        } else {
            panel.setFrame(NSRect(x: o.x - margin, y: o.y - margin, width: size.width + margin * 2, height: size.height + margin * 2 + trashSpace), display: true)
        }
        // 독의 실제 크기는 권한 없이 알 수 없어, 아이콘 크기와 개수로 어림한다.
        let half = min(length, tile * Double(tiles) + 80) / 2
        let depth = edge                                 // 마우스가 이 높이를 넘으면 독이 내려간다(실측)
        let near = NSRect(origin: o, size: size).insetBy(dx: useSpread ? -14 : -3, dy: useSpread ? -14 : -3)
        let strip: NSRect
        switch side {
        case "left":
            strip = NSRect(x: f.minX - 2, y: f.midY - half, width: depth, height: half * 2)
            away = NSPoint(x: -edge, y: 0)
        case "right":
            strip = NSRect(x: f.maxX - depth, y: f.midY - half, width: depth + 2, height: half * 2)
            away = NSPoint(x: edge, y: 0)
        default:
            strip = NSRect(x: f.midX - half, y: f.minY - 2, width: half * 2, height: depth)
            away = NSPoint(x: 0, y: -edge)
        }
        // 독과 카드 사이(말풍선 자리)를 지나갈 때 닫히지 않게 잇는다
        let gap = side == "bottom" ? NSRect(x: min(near.minX, mouse.x - tile), y: strip.maxY - 1, width: max(near.maxX, mouse.x + tile) - min(near.minX, mouse.x - tile), height: max(0, near.minY - strip.maxY) + 2) : .zero
        let bar = cards.bar
        barZone = useSpread ? NSRect(x: o.x + bar.x, y: o.y + size.height - bar.y, width: 0, height: 0).insetBy(dx: -SpreadMetrics.barWidth / 2 - 14, dy: -SpreadMetrics.barHeight / 2 - 14) : .zero
        if useSpread, !store.apps.isEmpty { barZone.size.height += SpreadMetrics.binGap + SpreadMetrics.barWidth }   // 막대 위 휴지통까지
        safeZones = [near, strip, gap, barZone]; cardZone = near; dockZone = strip
    }

    func hide() {
        leaveTimer?.invalidate()
        DockHold.release()
        guard panel.isVisible else { return }
        fading = false
        spread.arriving = []
        panel.contentView?.layer?.removeAllAnimations()
        panel.orderOut(nil); closedAt = Date()
        settleIcon()
    }
    func settleIcon() {
        DockRefresh.settle(busy: { [weak self] in self?.panel.isVisible == true }, away: { [weak self] in
            guard let z = self?.dockZone else { return true }
            return !z.insetBy(dx: -20, dy: -20).contains(NSEvent.mouseLocation)
        })
    }

    /// 마우스가 한 번이라도 독이나 창에 들어온 뒤 둘 다 벗어나면, 독이 내려가는 것과 함께 바로 닫는다.
    /// 우클릭 메뉴가 열린 동안에는 기본 모드 타이머가 멈추므로 닫히지 않는다.
    func watchMouse() {
        leaveTimer?.invalidate()
        entered = false
        leaveTimer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] t in
            guard let self, self.panel.isVisible else { t.invalidate(); return }
            if self.dragging { return }
            let m = NSEvent.mouseLocation
            if self.safeZones.contains(where: { NSMouseInRect(m, $0, false) }) {
                self.entered = true
                if self.byHover, !self.panel.isKeyWindow, NSMouseInRect(m, self.cardZone, false) || NSMouseInRect(m, self.barZone, false) { self.panel.makeKey() }
            }
            else if self.entered { t.invalidate(); self.slideOut() }
        }
    }

    /// 독이 숨는 방향으로 미끄러지며 사라진다.
    func slideOut() {
        DockHold.release()
        fading = true
        spread.open = false                              // 카드가 다시 독 아이콘으로 모인다
        let from = panel.frame.origin, start = Date(), length = 0.22   // 독을 실측한 값: 0.22초, 천천히 시작해 천천히 멈춤
        leaveTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] t in
            guard let self, self.fading else { t.invalidate(); return }
            let p = min(1, Date().timeIntervalSince(start) / length), e = p * p * (3 - 2 * p)
            if !useSpread { self.panel.setFrameOrigin(NSPoint(x: from.x + self.away.x * e, y: from.y + self.away.y * e)) }
            self.panel.alphaValue = 1 - e
            if p >= 1 { self.hide(); self.closedAt = .distantPast }
        }
    }
    func windowDidResignKey(_ n: Notification) { hide() }

    // MARK: 앱 추가

    /// 앱을 여러 개 체크해 두었다가 맨 아래 '추가'로 한 번에 넣는다. 체크해도 메뉴는 닫히지 않는다. 바깥을 누르면 취소.
    func showAddMenu() {
        let menu = buildAddMenu()
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        entered = false                                  // 메뉴에서 고르느라 벗어난 것은 치지 않는다
        if picking.confirmed, !picking.paths.isEmpty { store.add(picking.paths.map { URL(fileURLWithPath: $0) }) }
    }
    func buildAddMenu() -> NSMenu {
        picking = Picking()
        let menu = NSMenu(), apps = dockApps().filter { !store.apps.contains($0) }
        if !apps.isEmpty {
            menu.addItem(.sectionHeader(title: "독에 있는 앱"))
            let names = apps.map { FileManager.default.displayName(atPath: $0).replacingOccurrences(of: ".app", with: "") }
            let width = max(190, (names.map { PickRow.width($0) }.max() ?? 0))
            for (p, n) in zip(apps, names) {
                let it = NSMenuItem(title: n, action: nil, keyEquivalent: "")
                it.view = PickRow(path: p, name: n, picking: picking, width: width); menu.addItem(it)
            }
            menu.addItem(.separator())
        }
        if !apps.isEmpty {
            let it = NSMenuItem(title: "추가", action: nil, keyEquivalent: "")
            it.view = PickDone(picking: picking); menu.addItem(it)
        }
        let other = NSMenuItem(title: "다른 앱 선택…", action: #selector(chooseApp), keyEquivalent: "")
        other.target = self; other.view = PickOther(); menu.addItem(other)
        return menu
    }

    func dockApps() -> [String] {
        let tiles = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] ?? []
        return tiles.compactMap(FolderMaker.tilePath)
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            .filter { $0.hasSuffix(".app") && FileManager.default.fileExists(atPath: $0)
                && Bundle(path: $0)?.bundleIdentifier?.hasPrefix("local.dockfolder") != true }
    }

    /// 메뉴에서 체크해 둔 앱도 여기서 고른 앱과 함께 넣는다.
    @objc func chooseApp() {
        let picked = picking.paths.map { URL(fileURLWithPath: $0) }
        DispatchQueue.main.async { [self] in
            hide()
            NSApp.activate(ignoringOtherApps: true)
            let p = NSOpenPanel()
            p.directoryURL = URL(fileURLWithPath: "/Applications")
            p.allowedContentTypes = [.applicationBundle]; p.allowsMultipleSelection = true
            p.prompt = "추가"; p.message = picked.isEmpty ? "폴더에 넣을 앱을 고르세요. ⌘를 누른 채 누르면 여러 개를 고를 수 있어요" : "폴더에 넣을 앱을 고르세요. 앞에서 체크한 \(picked.count)개도 함께 추가돼요"
            if p.runModal() == .OK { store.add(picked + p.urls) }
            show(keepAnchor: true)
        }
    }

    // MARK: 새 폴더

    func askNewFolder() { hide(); FolderMaker.askNew() }

    func askRename() {
        let old = Bundle.main.bundleURL, now = old.deletingPathExtension().lastPathComponent
        hide()
        let raw: String
        switch FolderMaker.askName("폴더 이름 바꾸기", button: "바꾸기", initial: now, deletable: true) {
        case .cancel: return
        case .name(let n): raw = n
        case .delete:
            do { try FolderMaker.delete(old); NSApp.terminate(nil) } catch { NSAlert(error: error).runModal() }
            return
        }
        do {
            let name = try FolderMaker.validName(raw)
            if name == now { return }
            let app = try FolderMaker.rename(old, to: name, apps: store.apps)
            defer { NSApp.terminate(nil) }               // 다음에 누를 때 새 이름의 앱이 켜진다
            do { try FolderMaker.updateDock { FolderMaker.replacing(old.path, with: app, name: name, in: $0) } }
            catch { NSAlert(error: error).runModal() }
        } catch { NSAlert(error: error).runModal() }
    }

    func launch(_ path: String) {
        hide()
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init()) { _, err in
            if let err { DispatchQueue.main.async { NSAlert(error: err).runModal() } }
        }
    }
}

/// 'Fanfold' 앱: 이름을 묻고 폴더를 만든 뒤 바로 끝난다.
final class MakerDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        // 마우스를 올리면 펼쳐지게 하는 도우미는 이 앱 안에 들어 있다. 꺼져 있으면 켠다(로그인할 때는 스스로 켜진다).
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/Fanfold 도우미.app")
        if FileManager.default.fileExists(atPath: helper.path), NSRunningApplication.runningApplications(withBundleIdentifier: "local.dockfolderhover").isEmpty {
            let c = NSWorkspace.OpenConfiguration(); c.activates = false; c.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: helper, configuration: c)
        }
        DispatchQueue.main.async { FolderMaker.askNew(); NSApp.terminate(nil) }
    }
    func application(_ a: NSApplication, open urls: [URL]) {}
}

// MARK: - 시작

let argv = CommandLine.arguments
if argv.count == 4, argv[1] == "--iconset" {           // 빌드용: 아이콘 생성
    let img = folderIcon(Store.read(URL(fileURLWithPath: argv[2])) ?? [])
    for s in [16, 32, 128, 256, 512] {
        try! png(img, s)!.write(to: URL(fileURLWithPath: "\(argv[3])/icon_\(s)x\(s).png"))
        try! png(img, s * 2)!.write(to: URL(fileURLWithPath: "\(argv[3])/icon_\(s)x\(s)@2x.png"))
    }
    exit(0)
}
if argv.contains("--seticon") { Store().applyIcon(); exit(0) }   // 설치용: 창을 띄우지 않고 독 아이콘만 갱신
if argv.count == 3, argv[1] == "--makericon" {           // 설치용: 'Fanfold' 앱의 기본 아이콘
    try! FolderMaker.writeIcns(makerIcon(), to: URL(fileURLWithPath: argv[2])); exit(0)
}
if argv.count > 2, argv[1] == "--uninstall" {            // 삭제용: 적은 앱들을 휴지통으로 옮기고 독에서 한 번에 뺀다
    var gone: [String] = []
    for p in argv.dropFirst(2) {
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil); gone.append(p) }
        catch { print("휴지통으로 옮기지 못함: \(p)") }
    }
    let tiles = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] ?? []
    if tiles.contains(where: { FolderMaker.tilePath($0).map(gone.contains) ?? false }) {
        do { try FolderMaker.updateDock { t in gone.reduce(t) { FolderMaker.removing($1, from: $0) } } } catch { print("독에서 빼지 못함: \(error.localizedDescription)") }
    }
    exit(gone.count == argv.count - 2 ? 0 : 1)
}
if argv.contains("--selftest") {                        // DOCKFOLDER_CONFIG를 임시 파일로 지정해서 실행
    precondition(ProcessInfo.processInfo.environment["DOCKFOLDER_CONFIG"] != nil)
    let s = Store(); let before = s.apps
    let calc = URL(fileURLWithPath: "/System/Applications/Calculator.app")
    s.add([calc, calc, URL(fileURLWithPath: "/etc/hosts")])
    precondition(s.apps == before + [calc.path], "추가/중복/앱 아님 처리")
    precondition(Store().apps == s.apps, "저장 후 다시 읽기")
    s.remove(calc.path)
    precondition(Store().apps == before, "제거")
    if before.count > 2 {
        s.move(before[0], to: 2); precondition(s.apps[2] == before[0], "순서 바꾸기")
        precondition(Store().apps == before, "손 떼기 전에는 저장 안 함")
        s.commit(); precondition(Store().apps == s.apps, "순서 저장")
        s.move(before[0], to: 0); s.commit(); precondition(Store().apps == before, "순서 되돌리기")
    }
    for n in 1...14 { let g = GridMetrics(count: n); for i in 0..<n { precondition(g.index(at: g.center(i)) == i, "칸 위치 계산") } }
    for bad in ["", "  ", "a/b", "a:b", ".x"] { precondition((try? FolderMaker.validName(bad)) == nil, "이름 검사") }
    print("selftest ok"); exit(0)
}
if argv.count == 4, argv[1] == "--spreadshot" {         // 확인용: 카드 개수를 바꿔 가며 펼친 모습 저장
    _ = NSApplication.shared
    let store = Store(), m = SpreadModel(), n = SpreadMetrics(count: store.apps.count)
    m.origin = CGPoint(x: 50, y: 60); m.open = argv[3] == "open"; m.dock = CGPoint(x: 50 + n.size.width / 2, y: n.size.height + 110); m.dockSide = 53
    let h = NSHostingView(rootView: SpreadView(store: store, model: m, actions: FolderActions()).frame(width: n.size.width + 160, height: n.size.height + 150).background(Color(red: 0.72, green: 0.8, blue: 0.88)))
    h.frame = NSRect(origin: .zero, size: h.fittingSize)
    let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false); w.contentView = h
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!; h.cacheDisplay(in: h.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: argv[2])); exit(0)
}
if argv.count == 3, argv[1] == "--snapshot" {            // 확인용: 격자 창을 PNG로 저장
    _ = NSApplication.shared
    let h = NSHostingView(rootView: FolderView(store: Store(), actions: FolderActions()).background(Color(red: 0.55, green: 0.7, blue: 0.85)))
    h.frame = NSRect(origin: .zero, size: h.fittingSize)
    let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = h
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!
    h.cacheDisplay(in: h.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: argv[2]))
    exit(0)
}
if argv.contains("--cardtune") {
    NSApplication.shared.setActivationPolicy(.accessory)
    print(PromptPanel.tuneCards(Store().apps) ? "선택: \(cardStyle)" : "취소"); exit(0)
}
if argv.count == 4, argv[1] == "--cardtuneshot" {         // 확인용: argv[3]은 둥글기
    _ = NSApplication.shared; cardStyle.radius = CGFloat(Double(argv[3])!)
    let t = Date(); slantCache = [:]; Store().apps.forEach { _ = slantImage($0) }; let t1 = Date(); slantCache = [:]; Store().apps.forEach { _ = slantImage($0) }
    print(String(format: "카드 다시 그리기 %.0fms", Date().timeIntervalSince(t1) * 1000), String(format: "(처음 %.0fms)", t1.timeIntervalSince(t) * 1000))
    let h = NSHostingView(rootView: CardTuneView(apps: Store().apps, done: { _ in }).background(Color(red: 0.72, green: 0.8, blue: 0.88))); h.frame = NSRect(origin: .zero, size: h.fittingSize)
    let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false); w.contentView = h
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!; h.cacheDisplay(in: h.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: argv[2])); exit(0)
}
if argv.contains("--glasstune") {                       // 개발용: 글라스 값을 고르고 출력
    NSApplication.shared.setActivationPolicy(.accessory)
    if argv.contains("--log") { RunLoop.main.add(Timer(timeInterval: 0.5, repeats: true) { _ in
        print("WIN", NSApp.windows.filter(\.isVisible).map { "\(Int($0.frame.minX)),\(Int(NSScreen.screens[0].frame.height - $0.frame.maxY)),\(Int($0.frame.width))x\(Int($0.frame.height))" }, glassStyle); fflush(stdout) }, forMode: .common) }
    print(PromptPanel.tuneGlass() ? "선택: \(glassStyle)" : "취소"); exit(0)
}
if argv.contains("--tune") {                            // 개발용: 슬라이더 창을 열고 고른 값을 출력
    NSApplication.shared.setActivationPolicy(.accessory)
    if PromptPanel.tune(Store().apps) { print(iconStyle) }
    exit(0)
}
if argv.count == 3, argv[1] == "--tuneshot" {
    _ = NSApplication.shared
    let t = Date(); shadowScale = 0.375; for _ in 0..<10 { _ = bitmap(drawFolder(Store().apps), 384) }; shadowScale = 1
    print(String(format: "미리보기 한 번 %.0fms", Date().timeIntervalSince(t) * 100))
    let h = NSHostingView(rootView: TuneView(apps: Store().apps, done: { _ in }).background(Color(white: 0.9)))
    h.frame = NSRect(origin: .zero, size: h.fittingSize)
    let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false); w.contentView = h
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!; h.cacheDisplay(in: h.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: argv[2])); exit(0)
}
if argv.count == 4, argv[1] == "--promptshot" {           // 확인용: rename / delete / new
    _ = NSApplication.shared
    let h = NSHostingView(rootView: PromptView(title: argv[3] == "new" ? "새 폴더 만들기" : "폴더 이름 바꾸기", button: argv[3] == "new" ? "만들기" : "바꾸기", check: { _ in nil }, done: { _ in }, deletable: argv[3] != "new", text: argv[3] == "new" ? "" : "Adobe", confirming: argv[3] == "delete").background(Color(white: 0.98)))
    h.frame = NSRect(origin: .zero, size: h.fittingSize)
    let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false); w.contentView = h
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!; h.cacheDisplay(in: h.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: argv[2])); exit(0)
}
let app = NSApplication.shared
let delegate: NSApplicationDelegate = isMaker ? MakerDelegate() : Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
