#if os(iOS)
import SwiftUI

/// Settings-only translation of the Android Mika card and icon tokens. The
/// source vectors use a 24 point viewport, 1.7 point round strokes; rows use
/// 30 point tiles with 9 point corners, inside 16 point group cards.
struct MikaSettingsPalette {
    let scheme: ColorScheme

    #if WOOWTECHBOT
    private var direct: MikaVisualPalette { .init(scheme) }
    var page: Color { direct.background }
    var surface: Color { direct.surface }
    var ink: Color { direct.ink }
    var secondary: Color { direct.secondaryInk }
    var hint: Color { ink.opacity(scheme == .dark ? 145.0 / 255 : 166.0 / 255) }
    var border: Color { ink.opacity(scheme == .dark ? 15.0 / 255 : 31.0 / 255) }
    var tile: Color { direct.glass }
    /// Foreground on the selected accent, including the dark-mode blue.
    var onAccent: Color { direct.onAccent }
    var ok: Color { scheme == .dark ? Color(red: 56/255, green: 213/255, blue: 145/255) : Color(red: 0, green: 122/255, blue: 68/255) }
    var warn: Color { scheme == .dark ? .orange : Color(red: 184/255, green: 110/255, blue: 0) }
    var bad: Color { scheme == .dark ? Color(red: 1, green: 86/255, blue: 103/255) : Color(red: 205/255, green: 40/255, blue: 52/255) }
    var fill: Color { direct.glass }
    var hair: Color { direct.hair }
    var greySoft: Color { direct.glass }
    #else
    var page: Color { scheme == .dark ? Color(red: 14/255, green: 14/255, blue: 16/255) : Color(red: 247/255, green: 247/255, blue: 248/255) }
    var surface: Color { scheme == .dark ? Color(red: 26/255, green: 26/255, blue: 29/255) : .white }
    var ink: Color { scheme == .dark ? Color(red: 242/255, green: 242/255, blue: 244/255) : Color(red: 28/255, green: 28/255, blue: 30/255) }
    var secondary: Color { scheme == .dark ? Color(red: 164/255, green: 165/255, blue: 173/255) : Color(red: 95/255, green: 96/255, blue: 104/255) }
    var hint: Color { scheme == .dark ? Color(red: 108/255, green: 109/255, blue: 117/255) : Color(red: 154/255, green: 155/255, blue: 163/255) }
    var border: Color { scheme == .dark ? .white.opacity(0.06) : .black.opacity(0.05) }
    var tile: Color { scheme == .dark ? .white.opacity(0.08) : .black.opacity(0.045) }
    var onAccent: Color { .white }
    // Status text: Android ok, warn and bad.
    var ok: Color { scheme == .dark ? Color(red: 60/255, green: 207/255, blue: 122/255) : Color(red: 31/255, green: 157/255, blue: 85/255) }
    var warn: Color { scheme == .dark ? Color(red: 255/255, green: 179/255, blue: 64/255) : Color(red: 184/255, green: 110/255, blue: 0) }
    var bad: Color { scheme == .dark ? Color(red: 255/255, green: 105/255, blue: 97/255) : Color(red: 229/255, green: 72/255, blue: 61/255) }

    /// Android fill: the tonal button background.
    var fill: Color { scheme == .dark ? .white.opacity(15/255) : .black.opacity(10/255) }
    /// Android hair (unchosen radio marks) and greySoft (neutral pills).
    var hair: Color { scheme == .dark ? .white.opacity(20/255) : .black.opacity(18/255) }
    var greySoft: Color { Color(red: 118/255, green: 118/255, blue: 128/255).opacity(scheme == .dark ? 56/255 : 31/255) }

    #endif

    func color(for tone: MikaSettingsTone) -> Color {
        switch tone {
        case .plain: return hint
        case .ok: return ok
        case .warn: return warn
        case .bad: return bad
        }
    }

    /// Android okSoft, warnSoft and badSoft: status icon tiles.
    func softColor(for tone: MikaSettingsTone) -> Color {
        let dark = scheme == .dark
        switch tone {
        case .plain: return tile
        case .ok: return ok.opacity(dark ? 36/255 : 31/255)
        case .warn: return Color(red: 1, green: 159/255, blue: 10/255).opacity(dark ? 41/255 : 31/255)
        case .bad: return bad.opacity(dark ? 36/255 : 26/255)
        }
    }
}

/// Android ValueTone: a row value is plain, or coloured by its state.
enum MikaSettingsTone {
    case plain, ok, warn, bad
}

struct MikaSettingsGroupLabel: View {
    let title: String
    var home = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(verbatim: title)
            .scaledFont(size: 13, weight: .medium)
            .foregroundStyle(home ? MikaSettingsPalette(scheme: scheme).ink : MikaSettingsPalette(scheme: scheme).hint)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: home ? 28 : nil, alignment: .leading)
            .padding(.horizontal, home ? 16 : 0)
            .padding(.top, home ? 16 : 8)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct MikaSettingsCard<Content: View>: View {
    let content: Content
    var home = false
    @Environment(\.colorScheme) private var scheme

    init(home: Bool = false, @ViewBuilder content: () -> Content) { self.home = home; self.content = content() }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MikaSettingsPalette(scheme: scheme).surface, in: RoundedRectangle(cornerRadius: home ? 12 : 16))
            .overlay(RoundedRectangle(cornerRadius: home ? 12 : 16).strokeBorder(MikaSettingsPalette(scheme: scheme).border, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: home ? 12 : 16))
            .shadow(color: home || scheme == .dark ? .clear : .black.opacity(0.035), radius: 6, y: 2)
    }
}

enum MikaSettingsIcon {
    case spark, globe, bell, key, heart, link, info, wrench, bug, shield, copy, mic, plus, trash, message
    /// Android MikaIcons.Eye (看圖模型) and Leaf (輕量模型).
    case eye, leaf
    /// Android MikaIcons.Chart (Token 用量).
    case chart
    /// Android MikaIcons.Moon (任務執行).
    case moon
    /// Android MikaIcons.Sun (螢幕保持常亮) and Clock (每個任務的步數上限).
    case sun, clock
}

struct MikaSettingsIconTile: View {
    let icon: MikaSettingsIcon
    /// Android TileTone: accent for 新增, bad for 刪除; nil is the plain ink tile.
    var tint: Color? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = MikaSettingsPalette(scheme: scheme)
        MikaSettingsIconShape(icon: icon)
            .stroke(tint ?? colors.ink, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
            .frame(width: 18, height: 18)
            .frame(width: 30, height: 30)
            .background(tint.map { $0.opacity(0.12) } ?? colors.tile, in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

struct MikaSettingsRow: View {
    enum Accessory {
        case chevron, none

        var symbol: String? {
            switch self {
            case .chevron: return "chevron.right"
            case .none: return nil
            }
        }
    }

    let icon: MikaSettingsIcon
    let title: String
    let subtitle: String?
    let value: String?
    let valueTone: MikaSettingsTone
    let accessory: Accessory
    let home: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    init(icon: MikaSettingsIcon, title: String, subtitle: String? = nil,
         value: String? = nil, valueTone: MikaSettingsTone = .plain, accessory: Accessory = .chevron, home: Bool = false) {
        self.icon = icon; self.title = title; self.subtitle = subtitle
        self.value = value; self.valueTone = valueTone; self.accessory = accessory
        self.home = home
    }

    var body: some View {
        if home { homeRow } else { standardRow }
    }

    /// Candidate Play settings: secondary circle icon, 14/13 point type and
    /// full row target. Long values move below the copy before they truncate.
    private var homeRow: some View {
        let colors = MikaSettingsPalette(scheme: scheme)
        return HStack(spacing: 12) {
            MikaSettingsIconShape(icon: icon)
                .stroke(colors.secondary, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                .frame(width: 18, height: 18).frame(width: 32, height: 32)
                .background(colors.ink.opacity(0.05), in: Circle()).accessibilityHidden(true)
            if typeSize.isAccessibilitySize {
                homeStack(colors)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        homeWords(colors).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        homeValue(colors).fixedSize(horizontal: true, vertical: false)
                    }
                    homeStack(colors)
                }
            }
            if let symbol = accessory.symbol {
                Image(systemName: symbol).font(.system(size: 13, weight: .regular))
                    .foregroundStyle(colors.secondary).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func homeWords(_ colors: MikaSettingsPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).scaledFont(size: 14).foregroundStyle(colors.ink)
            if let subtitle {
                Text(verbatim: subtitle).scaledFont(size: 13).foregroundStyle(colors.secondary).lineSpacing(2)
            }
        }
        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func homeValue(_ colors: MikaSettingsPalette) -> some View {
        if let value {
            Text(verbatim: value).scaledFont(size: 13)
                .foregroundStyle(valueTone == .plain ? colors.secondary : colors.color(for: valueTone))
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func homeStack(_ colors: MikaSettingsPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            homeWords(colors)
            homeValue(colors)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var standardRow: some View {
        let colors = MikaSettingsPalette(scheme: scheme)
        return HStack(spacing: 14) {
            MikaSettingsIconTile(icon: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.body).foregroundStyle(colors.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(colors.hint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // At the accessibility sizes the value goes under the title, so neither is cut.
                // A value can be one long word, a provider's name: past AX3 it broke mid-word.
                if typeSize.isAccessibilitySize, let value {
                    Text(verbatim: value).font(.subheadline).foregroundStyle(colors.color(for: valueTone))
                        .fixedSize(horizontal: false, vertical: true)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                }
            }
            Spacer(minLength: 4)
            if !typeSize.isAccessibilitySize, let value {
                Text(verbatim: value).font(.subheadline).foregroundStyle(colors.color(for: valueTone))
                    .lineLimit(1)
            }
            if let symbol = accessory.symbol {
                Image(systemName: symbol).scaledFont(size: 13, weight: .semibold)
                    .foregroundStyle(colors.hint).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

/// Android RadioRow: a 22 point mark, filled with the brand tint when chosen,
/// then the title, an optional caption and optional content below them.
/// Dividers between rows start at 50 points.
struct MikaSettingsRadioRow<Below: View>: View {
    let title: String
    let subtitle: String?
    let selected: Bool
    let action: () -> Void
    let below: Below
    @Environment(\.colorScheme) private var scheme

    init(title: String, subtitle: String? = nil, selected: Bool, action: @escaping () -> Void,
         @ViewBuilder below: () -> Below) {
        self.title = title; self.subtitle = subtitle; self.selected = selected
        self.action = action; self.below = below()
    }

    var body: some View {
        let colors = MikaSettingsPalette(scheme: scheme)
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    if selected {
                        Circle().fill(.tint)
                        Circle().fill(colors.onAccent).frame(width: 10, height: 10)
                    } else {
                        Circle().strokeBorder(colors.hair, lineWidth: 1.6)
                    }
                }
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.body).foregroundStyle(colors.ink)
                    if let subtitle {
                        Text(verbatim: subtitle).font(.caption).foregroundStyle(colors.hint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    below
                }
                .padding(.vertical, 9)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension MikaSettingsRadioRow where Below == EmptyView {
    init(title: String, subtitle: String? = nil, selected: Bool, action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, selected: selected, action: action) { EmptyView() }
    }
}

/// Android StatusPill: a short state on a soft capsule; plain is neutral grey.
struct MikaSettingsPill: View {
    let text: String
    let tone: MikaSettingsTone
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = MikaSettingsPalette(scheme: scheme)
        Text(verbatim: text)
            .scaledFont(size: 12, weight: .semibold)
            .foregroundStyle(tone == .plain ? colors.secondary : colors.color(for: tone))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(tone == .plain ? colors.greySoft : colors.softColor(for: tone), in: Capsule())
    }
}

struct MikaSettingsIconShape: Shape {
    let icon: MikaSettingsIcon

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch icon {
        case .spark:
            path.move(to: CGPoint(x: 12, y: 3))
            for point in [(13.9, 8.6), (19.5, 10.5), (13.9, 12.4), (12, 18),
                          (10.1, 12.4), (4.5, 10.5), (10.1, 8.6), (12, 3)] {
                path.addLine(to: CGPoint(x: point.0, y: point.1))
            }
            path.move(to: CGPoint(x: 19, y: 17))
            for point in [(19.7, 19), (21.7, 19.7), (19.7, 20.4), (19, 22.4),
                          (18.3, 20.4), (16.3, 19.7), (18.3, 19), (19, 17)] {
                path.addLine(to: CGPoint(x: point.0, y: point.1))
            }
        case .globe:
            path.addEllipse(in: CGRect(x: 3, y: 3, width: 18, height: 18))
            path.move(to: CGPoint(x: 3, y: 12)); path.addLine(to: CGPoint(x: 21, y: 12))
            path.move(to: CGPoint(x: 12, y: 3))
            path.addCurve(to: CGPoint(x: 12, y: 21),
                          control1: CGPoint(x: 17.1, y: 8.2), control2: CGPoint(x: 17.1, y: 15.8))
            path.addCurve(to: CGPoint(x: 12, y: 3),
                          control1: CGPoint(x: 6.9, y: 15.8), control2: CGPoint(x: 6.9, y: 8.2))
        case .bell:
            path.move(to: CGPoint(x: 18, y: 16))
            path.addLine(to: CGPoint(x: 18, y: 11))
            path.addArc(center: CGPoint(x: 12, y: 11), radius: 6,
                        startAngle: .degrees(0), endAngle: .degrees(180), clockwise: true)
            path.addLine(to: CGPoint(x: 6, y: 16))
            path.addLine(to: CGPoint(x: 4, y: 18))
            path.addLine(to: CGPoint(x: 20, y: 18))
            path.closeSubpath()
            path.move(to: CGPoint(x: 10, y: 20.5))
            path.addQuadCurve(to: CGPoint(x: 14, y: 20.5), control: CGPoint(x: 12, y: 23))
        case .key:
            path.addEllipse(in: CGRect(x: 4, y: 11, width: 8, height: 8))
            path.move(to: CGPoint(x: 10.8, y: 12.2)); path.addLine(to: CGPoint(x: 20, y: 3))
            path.move(to: CGPoint(x: 17, y: 6)); path.addLine(to: CGPoint(x: 20, y: 9))
            path.move(to: CGPoint(x: 14.5, y: 8.5)); path.addLine(to: CGPoint(x: 16.5, y: 10.5))
        case .heart:
            path.move(to: CGPoint(x: 12, y: 21))
            path.addCurve(to: CGPoint(x: 3, y: 11),
                          control1: CGPoint(x: 8, y: 18), control2: CGPoint(x: 3, y: 15))
            path.addCurve(to: CGPoint(x: 12, y: 5.5),
                          control1: CGPoint(x: 3, y: 5), control2: CGPoint(x: 9, y: 3))
            path.addCurve(to: CGPoint(x: 21, y: 11),
                          control1: CGPoint(x: 15, y: 3), control2: CGPoint(x: 21, y: 5))
            path.addCurve(to: CGPoint(x: 12, y: 21),
                          control1: CGPoint(x: 21, y: 15), control2: CGPoint(x: 16, y: 18))
            path.closeSubpath()
        case .link:
            path.move(to: CGPoint(x: 9, y: 9))
            path.addLine(to: CGPoint(x: 12, y: 6))
            path.addCurve(to: CGPoint(x: 18, y: 12),
                          control1: CGPoint(x: 17, y: 1), control2: CGPoint(x: 23, y: 7))
            path.addLine(to: CGPoint(x: 15, y: 15))
            path.move(to: CGPoint(x: 9, y: 15))
            path.addLine(to: CGPoint(x: 12, y: 12))
            path.move(to: CGPoint(x: 15, y: 9))
            path.addLine(to: CGPoint(x: 12, y: 12))
            path.move(to: CGPoint(x: 9, y: 9))
            path.addLine(to: CGPoint(x: 6, y: 12))
            path.addCurve(to: CGPoint(x: 12, y: 18),
                          control1: CGPoint(x: 1, y: 17), control2: CGPoint(x: 7, y: 23))
            path.addLine(to: CGPoint(x: 15, y: 15))
        case .wrench:
            path.move(to: CGPoint(x: 14.7, y: 6.3))
            path.addCurve(to: CGPoint(x: 9.3, y: 11.7),
                          control1: CGPoint(x: 10.8, y: 4.1), control2: CGPoint(x: 7.1, y: 7.8))
            path.addLine(to: CGPoint(x: 3.5, y: 17.5))
            path.addLine(to: CGPoint(x: 6.5, y: 20.5))
            path.addLine(to: CGPoint(x: 12.3, y: 14.7))
            path.addCurve(to: CGPoint(x: 17.7, y: 9.3),
                          control1: CGPoint(x: 16.2, y: 16.9), control2: CGPoint(x: 19.9, y: 13.2))
            path.addLine(to: CGPoint(x: 15.1, y: 11.9))
            path.addLine(to: CGPoint(x: 12.7, y: 11.3))
            path.addLine(to: CGPoint(x: 12.1, y: 8.9))
            path.closeSubpath()
        case .info:
            path.addEllipse(in: CGRect(x: 3, y: 3, width: 18, height: 18))
            path.addEllipse(in: CGRect(x: 11.2, y: 7, width: 1.6, height: 1.6))
            path.move(to: CGPoint(x: 12, y: 11))
            path.addLine(to: CGPoint(x: 12, y: 17))
        case .bug:
            path.move(to: CGPoint(x: 8, y: 9))
            path.addLine(to: CGPoint(x: 16, y: 9))
            path.addLine(to: CGPoint(x: 16, y: 15))
            path.addArc(center: CGPoint(x: 12, y: 15), radius: 4,
                        startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            path.closeSubpath()
            path.move(to: CGPoint(x: 9, y: 9))
            path.addArc(center: CGPoint(x: 12, y: 9), radius: 3,
                        startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            let legs: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (4, 13, 8, 13), (16, 13, 20, 13), (5, 8, 8, 10), (19, 8, 16, 10), (5, 19, 8, 17), (19, 19, 16, 17)]
            for leg in legs {
                path.move(to: CGPoint(x: leg.0, y: leg.1))
                path.addLine(to: CGPoint(x: leg.2, y: leg.3))
            }
        case .shield:
            path.move(to: CGPoint(x: 12, y: 3))
            path.addLine(to: CGPoint(x: 19.5, y: 6))
            path.addLine(to: CGPoint(x: 19.5, y: 11.5))
            path.addCurve(to: CGPoint(x: 12, y: 21),
                          control1: CGPoint(x: 19.5, y: 16.1), control2: CGPoint(x: 16.3, y: 19.9))
            path.addCurve(to: CGPoint(x: 4.5, y: 11.5),
                          control1: CGPoint(x: 7.7, y: 19.9), control2: CGPoint(x: 4.5, y: 16.1))
            path.addLine(to: CGPoint(x: 4.5, y: 6))
            path.closeSubpath()
        case .copy:
            path.addRoundedRect(in: CGRect(x: 8, y: 8, width: 11, height: 11), cornerSize: CGSize(width: 2, height: 2))
            path.move(to: CGPoint(x: 5, y: 15))
            path.addLine(to: CGPoint(x: 5, y: 6))
            path.addQuadCurve(to: CGPoint(x: 6, y: 5), control: CGPoint(x: 5, y: 5))
            path.addLine(to: CGPoint(x: 15, y: 5))
        case .mic:
            path.addRoundedRect(in: CGRect(x: 9, y: 3, width: 6, height: 11), cornerSize: CGSize(width: 3, height: 3))
            path.move(to: CGPoint(x: 5.5, y: 11))
            path.addArc(center: CGPoint(x: 12, y: 11), radius: 6.5,
                        startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            path.move(to: CGPoint(x: 12, y: 17.5)); path.addLine(to: CGPoint(x: 12, y: 21))
            path.move(to: CGPoint(x: 8.5, y: 21)); path.addLine(to: CGPoint(x: 15.5, y: 21))
        case .eye:
            path.move(to: CGPoint(x: 2.5, y: 12))
            path.addCurve(to: CGPoint(x: 21.5, y: 12), control1: CGPoint(x: 6, y: 5.5), control2: CGPoint(x: 18, y: 5.5))
            path.addCurve(to: CGPoint(x: 2.5, y: 12), control1: CGPoint(x: 18, y: 18.5), control2: CGPoint(x: 6, y: 18.5))
            path.addEllipse(in: CGRect(x: 9, y: 9, width: 6, height: 6))
        case .leaf:
            path.move(to: CGPoint(x: 5, y: 19))
            path.addCurve(to: CGPoint(x: 19.5, y: 4.5), control1: CGPoint(x: 3.5, y: 10.5), control2: CGPoint(x: 10.5, y: 4.5))
            path.addCurve(to: CGPoint(x: 5, y: 19), control1: CGPoint(x: 19.5, y: 13.5), control2: CGPoint(x: 13.5, y: 20.5))
            path.move(to: CGPoint(x: 5, y: 19)); path.addLine(to: CGPoint(x: 13.5, y: 10.5))
        case .plus:
            path.move(to: CGPoint(x: 12, y: 5)); path.addLine(to: CGPoint(x: 12, y: 19))
            path.move(to: CGPoint(x: 5, y: 12)); path.addLine(to: CGPoint(x: 19, y: 12))
        case .trash:
            path.move(to: CGPoint(x: 4.5, y: 6.5)); path.addLine(to: CGPoint(x: 19.5, y: 6.5))
            path.move(to: CGPoint(x: 9.5, y: 6.5))
            for point in [(9.5, 4.5), (14.5, 4.5), (14.5, 6.5)] { path.addLine(to: CGPoint(x: point.0, y: point.1)) }
            path.move(to: CGPoint(x: 6.5, y: 6.5))
            for point in [(7.5, 20), (16.5, 20), (17.5, 6.5)] { path.addLine(to: CGPoint(x: point.0, y: point.1)) }
            path.move(to: CGPoint(x: 10, y: 10)); path.addLine(to: CGPoint(x: 10, y: 16.5))
            path.move(to: CGPoint(x: 14, y: 10)); path.addLine(to: CGPoint(x: 14, y: 16.5))
        case .message:
            // Android Message: a round bubble with its tail at the lower left. The
            // second arc is the SVG's, whose radius grows to span its endpoints.
            path.move(to: CGPoint(x: 21, y: 12))
            path.addArc(center: CGPoint(x: 13, y: 12), radius: 8,
                        startAngle: .degrees(0), endAngle: .degrees(116.9), clockwise: false)
            path.addLine(to: CGPoint(x: 4, y: 20))
            path.addLine(to: CGPoint(x: 5, y: 15.4))
            path.addArc(center: CGPoint(x: 13, y: 13.7), radius: 8.18,
                        startAngle: .degrees(168), endAngle: .degrees(348), clockwise: false)
            path.closeSubpath()
        case .chart:
            path.move(to: CGPoint(x: 4, y: 20)); path.addLine(to: CGPoint(x: 20, y: 20))
            for (x, top) in [(7.0, 12.0), (12, 6), (17, 9)] {
                path.move(to: CGPoint(x: x, y: 16)); path.addLine(to: CGPoint(x: x, y: top))
            }
        case .moon:
            // Android Moon, "M20 14.5 A8 8 0 0 1 9.5 4 a8 8 0 1 0 10.5 10.5 z": the
            // inner arc, then the large outer one, with the SVG arcs' centres.
            path.move(to: CGPoint(x: 20, y: 14.5))
            path.addArc(center: CGPoint(x: 16.857, y: 7.143), radius: 8,
                        startAngle: .degrees(66.87), endAngle: .degrees(203.13), clockwise: false)
            path.addArc(center: CGPoint(x: 12.643, y: 11.357), radius: 8,
                        startAngle: .degrees(246.87), endAngle: .degrees(23.13), clockwise: true)
            path.closeSubpath()
        case .sun:
            // Android Sun: a 3.6 circle and eight 1.8 rays.
            path.addEllipse(in: CGRect(x: 8.4, y: 8.4, width: 7.2, height: 7.2))
            let rays: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (12, 3, 12, 4.8), (12, 19.2, 12, 21), (3, 12, 4.8, 12), (19.2, 12, 21, 12),
                (5.64, 5.64, 6.84, 6.84), (17.16, 17.16, 18.36, 18.36), (5.64, 18.36, 6.84, 17.16), (17.16, 6.84, 18.36, 5.64)]
            for ray in rays {
                path.move(to: CGPoint(x: ray.0, y: ray.1)); path.addLine(to: CGPoint(x: ray.2, y: ray.3))
            }
        case .clock:
            // Android Clock: a 9 circle, the hands "M12 7 v5 l3 2".
            path.addEllipse(in: CGRect(x: 3, y: 3, width: 18, height: 18))
            path.move(to: CGPoint(x: 12, y: 7))
            path.addLine(to: CGPoint(x: 12, y: 12))
            path.addLine(to: CGPoint(x: 15, y: 14))
        }
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24)
            .translatedBy(x: rect.minX, y: rect.minY))
    }
}
#endif
