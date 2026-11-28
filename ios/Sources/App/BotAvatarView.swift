#if WOOWTECHBOT
import AssistantPersistence
import SwiftUI

/// A conversation's identity: the bubble-helmet robot (owner 11/28, the spec the Android line keeps in the Omnigent bridge
/// folder, bubble-helmet-avatar-spec.md), drawn in a 64-unit space in five layers — the bubble's fill at 25 %, its outline,
/// a highlight, the small face and the expression — or an uploaded picture cropped to a 27 % rounded square.
struct BotAvatar: View {
    let avatar: BotConversationAvatar

    /// woowtechbot's eleven bot colours in the website's order, then its pearl white; `BotConversationAvatar.colorIndex`
    /// indexes this list.
    static let colors: [(zh: String, en: String, hex: UInt32)] = [
        ("綠色", "Green", 0x009957), ("藍色", "Blue", 0x377FE6), ("紅色", "Red", 0xD94B52), ("橘色", "Orange", 0xE78531),
        ("紫色", "Purple", 0x8057C8), ("青色", "Cyan", 0x0EA5C6), ("粉色", "Pink", 0xD84F8B), ("黃色", "Yellow", 0xD8A729),
        ("青綠", "Teal", 0x01A492), ("珊瑚", "Coral", 0xE5634E), ("銀色", "Silver", 0xA8ADB4), ("珍珠白", "Pearl white", 0xE6E8EC),
    ]
    /// The website editor's ten outlines, in its order (top row, then bottom row).
    static let shapeNames: [(zh: String, en: String)] = [
        ("圓角方", "Rounded square"), ("雲朵", "Cloud"), ("圓形", "Circle"), ("寬圓角", "Wide rounded"), ("蛋形", "Egg"),
        ("水滴", "Drop"), ("盾牌", "Shield"), ("六角形", "Hexagon"), ("菱形", "Diamond"), ("星形", "Star"),
    ]
    static let expressionNames: [(zh: String, en: String)] = [
        ("閒置", "Idle"), ("開心", "Happy"), ("好奇", "Curious"), ("睏倦", "Drowsy"), ("工作中", "Working"),
        ("思考中", "Thinking"), ("聆聽中", "Listening"), ("睡覺中", "Sleeping"), ("懷疑", "Doubtful"), ("自豪", "Proud"),
    ]
    private static let domes = [
        "M22 7h20a16 16 0 0 1 16 16v22a16 16 0 0 1 -16 16h-20a16 16 0 0 1 -16 -16v-22a16 16 0 0 1 16 -16z",
        "M32.00 9.50A9.05 9.05 0 0 1 47.75 15.23A9.05 9.05 0 0 1 56.13 29.75A9.05 9.05 0 0 1 53.22 46.25A9.05 9.05 0 0 1 40.38 57.02A9.05 9.05 0 0 1 23.62 57.02A9.05 9.05 0 0 1 10.78 46.25A9.05 9.05 0 0 1 7.87 29.75A9.05 9.05 0 0 1 16.25 15.23A9.05 9.05 0 0 1 32.00 9.50Z",
        "M5 34a27 27 0 1 0 54 0a27 27 0 1 0 -54 0Z",
        "M21 11h22a18 18 0 0 1 18 18v11a18 18 0 0 1 -18 18h-22a18 18 0 0 1 -18 -18v-11a18 18 0 0 1 18 -18z",
        "M8 34a24 28 0 1 0 48 0a24 28 0 1 0 -48 0Z",
        "M32 4C40 15 56 26 56 40A24 22 0 0 1 8 40C8 26 24 15 32 4Z",
        "M32 5L55 12.5V33C55 47 45.5 56.5 32 62C18.5 56.5 9 47 9 33V12.5Z",
        "M61.50 34.00L46.75 59.55L17.25 59.55L2.50 34.00L17.25 8.45L46.75 8.45Z",
        "M32 4L61 34L32 64L3 34Z",
        "M32.00 3.50L42.75 15.38L58.41 18.75L53.50 34.00L58.41 49.25L42.75 52.62L32.00 64.50L21.25 52.62L5.59 49.25L10.50 34.00L5.59 18.75L21.25 15.38Z",
    ].map(BotSVGPath.path)
    private static let highlight = BotSVGPath.path("M19 23a18 18 0 0 1 10-7.5")
    private static let face = Path(roundedRect: CGRect(x: 17, y: 22, width: 30, height: 26), cornerRadius: 11)

    /// One mark of an expression: in the face colour (`ink`) or, outside the face, in the line colour.
    private enum Mark {
        case dot(CGFloat, CGFloat, CGFloat, ink: Bool = true)
        case ring(CGFloat, CGFloat, CGFloat, width: CGFloat)
        case oval(CGFloat, CGFloat, CGFloat, CGFloat)
        case bar(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
        case line(String, width: CGFloat, ink: Bool = true)
        case shape(String, ink: Bool = true)
    }
    private static let expressions: [[Mark]] = [
        // 0 idle
        [.dot(26, 34, 3.2), .dot(38, 34, 3.2), .line("M29 40q3 2.4 6 0", width: 2)],
        // 1 happy
        [.line("M22.8 35.5q3.2-4 6.4 0M34.8 35.5q3.2-4 6.4 0", width: 2.4), .line("M27.5 39.5q4.5 4 9 0", width: 2.2)],
        // 2 curious
        [.dot(26, 33.5, 4), .dot(38, 34, 2.8), .ring(32, 41.2, 1.8, width: 1.8)],
        // 3 drowsy
        [.line("M23 34.5q3 1.6 6 0M35 34.5q3 1.6 6 0", width: 2.4), .line("M30 41h4", width: 2)],
        // 4 working
        [.bar(24.5, 30.5, 3, 6.5, 1.5), .bar(36.5, 30.5, 3, 6.5, 1.5), .line("M28.5 41.5h7", width: 2)],
        // 5 thinking
        [.dot(26.5, 33, 2.8), .dot(37.5, 33, 2.8), .line("M29.5 41.5l5-1.2", width: 2),
         .dot(50.5, 13.5, 1.4, ink: false), .dot(54.5, 9.5, 1.9, ink: false), .dot(59, 5, 2.4, ink: false)],
        // 6 listening
        [.dot(25.5, 33.5, 3), .dot(36.5, 33.5, 3), .oval(31, 41, 2.2, 2.6),
         .line("M5.5 28q-2.5 6 0 12M1.5 25q-3.5 9 0 18", width: 1.8, ink: false)],
        // 7 sleeping
        [.line("M23 33.5q3 2.6 6 0M35 33.5q3 2.6 6 0", width: 2.2), .line("M30.5 41h3", width: 2),
         .line("M48 9h5l-5 5h5M55.5 3h3.5l-3.5 3.5h3.5", width: 1.7, ink: false)],
        // 8 doubtful
        [.dot(26, 34, 2.9), .line("M35 34h6", width: 2.4), .line("M34.5 29.5l6-1.5", width: 1.8),
         .line("M28.5 41q1.75-1.6 3.5 0t3.5 0", width: 1.8)],
        // 9 proud
        [.line("M22.8 35q3.2-3.6 6.4 0M34.8 35q3.2-3.6 6.4 0", width: 2.4), .line("M27 39.5q5 3.6 10 0", width: 2.2),
         .shape("M48.5 7l1.1 3.4 3.4 1.1-3.4 1.1-1.1 3.4-1.1-3.4-3.4-1.1 3.4-1.1z", ink: false)],
    ]
    private static let marks: [[(Mark, Path?)]] = expressions.map { list in
        list.map { mark in
            switch mark {
            case .line(let data, _, _), .shape(let data, _): return (mark, BotSVGPath.path(data))
            default: return (mark, nil)
            }
        }
    }

    static func color(_ index: Int) -> Color { Color(botHex: colors[min(max(index, 0), colors.count - 1)].hex) }
    /// The bubble's outline and the marks outside the face: the avatar's colour, but silver for pearl white (owner 11/29),
    /// which would not show on a light page.
    static func lineColor(_ index: Int) -> Color { index == colors.count - 1 ? Color(botHex: 0xA8ADB4) : color(index) }

    /// White or #111111 by choice; automatic is dark on a light colour (relative luminance above 0.4).
    static func ink(for avatar: BotConversationAvatar) -> Color {
        switch avatar.faceMode {
        case 1: return .white
        case 2: return Color(botHex: 0x111111)
        default: return luminance(colors[min(max(avatar.colorIndex, 0), colors.count - 1)].hex) > 0.4 ? Color(botHex: 0x111111) : .white
        }
    }

    static func luminance(_ hex: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let value = Double(channel & 0xff) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(hex >> 16) + 0.7152 * linear(hex >> 8) + 0.0722 * linear(hex)
    }

    var body: some View {
        Group {
            if let data = avatar.jpeg, let image = UIImage(data: data) {
                GeometryReader { proxy in
                    let side = min(proxy.size.width, proxy.size.height)
                    Image(uiImage: image).resizable().scaledToFill().frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.27))
                }
            } else {
                Canvas { context, size in Self.draw(avatar, in: context, size: size) }
            }
        }
        .aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }

    private static func draw(_ avatar: BotConversationAvatar, in context: GraphicsContext, size: CGSize) {
        let tile = color(avatar.colorIndex)
        let line = lineColor(avatar.colorIndex)
        let ink = ink(for: avatar)
        var context = context
        let unit = min(size.width, size.height) / 64
        context.translateBy(x: (size.width - 64 * unit) / 2, y: (size.height - 64 * unit) / 2)
        context.scaleBy(x: unit, y: unit)
        // As the website's inline SVG, nothing is drawn outside its 64-unit box.
        context.clip(to: Path(CGRect(x: 0, y: 0, width: 64, height: 64)))
        // An outline or expression this build does not know is the circle at rest (owner 11/29).
        let dome = domes.indices.contains(avatar.shape) ? domes[avatar.shape] : domes[2]
        context.fill(dome, with: .color(tile.opacity(0.25)))
        context.stroke(dome, with: .color(line), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        context.stroke(highlight, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        context.fill(face, with: .color(tile))
        for (mark, path) in marks[marks.indices.contains(avatar.expression) ? avatar.expression : 0] {
            switch mark {
            case .dot(let x, let y, let r, let onFace):
                context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(onFace ? ink : line))
            case .ring(let x, let y, let r, let width):
                context.stroke(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(ink), lineWidth: width)
            case .oval(let x, let y, let rx, let ry):
                context.fill(Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)), with: .color(ink))
            case .bar(let x, let y, let w, let h, let r):
                context.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), with: .color(ink))
            case .line(_, let width, let onFace):
                if let path {
                    context.stroke(path, with: .color(onFace ? ink : line), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                }
            case .shape(_, let onFace):
                if let path { context.fill(path, with: .color(onFace ? ink : line)) }
            }
        }
    }
}

extension Color {
    init(botHex hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}
#endif
