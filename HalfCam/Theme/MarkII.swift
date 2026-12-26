import CoreText
import SwiftUI
import UIKit

extension View {
    /// Suspend touch, keyboard and VoiceOver together while a sheet or print
    /// covers this layer. Keep the view alive to preserve its scroll position.
    func coveredByModal(_ covered: Bool) -> some View {
        disabled(covered)
            .allowsHitTesting(!covered)
            .accessibilityElement(children: covered ? .ignore : .contain)
            .accessibilityHidden(covered)
    }
}

/// Use the window's usable rectangle so rotation, split view and folding don't
/// depend on model names. Controls stay clear of the middle of a compact spread.
struct MarkLayout: Equatable {
    let size: CGSize
    private let isPad: Bool
    let midX: CGFloat
    let midY: CGFloat
    // The metal cap starts at the screen edge, independently of safe-area controls.
    static let capHeight: CGFloat = 64
    static let headerControls: CGFloat = 56
    static let headerInset: CGFloat = 6
    static let header = headerControls + headerInset

    init(_ geo: GeometryProxy) {
        var division: CGRect?
        if #available(iOS 27.1, *) {
            division = geo.reservedRegions(kind: .division, options: .includeInactive).first?.frame
        }
        self.init(size: geo.size, insets: geo.safeAreaInsets, division: division,
                  isPad: UIDevice.current.userInterfaceIdiom == .pad)
    }

    init(size: CGSize, insets: EdgeInsets, division: CGRect? = nil, isPad: Bool = false) {
        self.isPad = isPad
        self.size = size
        // The sensor and the home bar occupy different amounts of space.
        // Measure the physical crease in the local safe-area coordinate space.
        let x = (size.width + insets.trailing - insets.leading) / 2
        let y = (size.height + insets.bottom - insets.top) / 2
        if let division, division.height > division.width,
           abs(division.midX - x) < size.width * 0.15 {
            midX = division.midX
        } else { midX = x }
        if let division, division.width > division.height,
           abs(division.midY - y) < size.height * 0.15 {
            midY = division.midY
        } else { midY = y }
    }

    var wide: Bool { size.width >= 660 && size.width > size.height }
    var tall: Bool { size.width >= 580 && !wide && size.height >= 700 }
    var split: Bool { wide || tall }
    var short: Bool { size.height < 710 }
    var outer: Bool { !isPad && (440...550).contains(size.width) && size.height < size.width * 1.58 && size.height >= 490 }
    var compactSpread: Bool { wide && size.width < 1000 }
    var desk: Bool { tall && size.width < 720 }
    var upperPane: CGFloat { max(0, midY - Self.header - 14) }
    var lowerPane: CGFloat { max(0, size.height - midY - 14) }
    var rightPane: CGFloat { max(0, size.width - midX) }
    var margin: CGFloat { split ? 28 : (short ? 20 : 22) }

    static func coverInset(size: CGSize, insets: EdgeInsets) -> CGFloat {
        let full = CGSize(width: size.width + insets.trailing, height: size.height)
        guard insets.trailing >= 52, MarkLayout(size: full, insets: insets).outer else { return 0 }
        return insets.trailing
    }
}

extension EnvironmentValues {
    @Entry var coverCameraInset: CGFloat = 0
}

/// The cover camera reserves a strip down the entire right edge. Leave it
/// clear in the header but use the space below the lens for the camera grip.
struct MarkWindow: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { geo in
            let inset: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 0 : MarkLayout.coverInset(size: geo.size, insets: geo.safeAreaInsets)
            content
                .environment(\.coverCameraInset, inset)
                .ignoresSafeArea(.container, edges: inset > 0 ? .trailing : [])
        }
    }
}

enum MarkII {
    static let paper = Color(hex: 0xf3ead7)
    static let ink = Color(hex: 0x24221e)
    static let gold = Color(hex: 0xdfae6b)
    static let lightGold = Color(hex: 0xf2c68a)
    static let silver = Color(hex: 0xccc9bd)
    static let muted = Color(hex: 0xb5b0a5)
    static let black = Color(hex: 0x11100f)
    static let panel = Color(hex: 0x232220)
    static let line = Color.white.opacity(0.13)
    static let chrome = AngularGradient(
        colors: [0xe1e0db, 0x878681, 0x565550, 0xe6e3da, 0x9c9a94, 0x555450,
                 0xbdbcb6, 0xf3f1ea, 0x83827e, 0xd1d0cc, 0x686663, 0xfefdf8, 0xe1e0db].map { Color(hex: $0) },
        center: .center, angle: .degrees(26))
    static let brass = LinearGradient(colors: [0xa4773d, 0xf5d69c, 0xc89957, 0x96703d].map { Color(hex: $0) },
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
    static let steel = LinearGradient(colors: [0x9d9d99, 0xe8e7df, 0xc2c1bc, 0xaaa9a5].map { Color(hex: $0) },
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
    static let brush = texture("brush")
    static let leather = texture("grain")

    private static func texture(_ name: String) -> UIImage {
        guard let image = UIImage(named: "MarkII/\(name).png"), let cg = image.cgImage else { return UIImage() }
        return UIImage(cgImage: cg, scale: 2, orientation: .up)
    }

    /// Commit a modal dismissal before the next gesture on the surface below.
    static func dismiss(_ action: () -> Void) {
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx, action)
    }

    static func number(_ value: Int) -> String { String(format: "%02d", value) }
}

extension Color {
    init(hex: Int) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

struct MarkSurface: View {
    enum Material { case leather, metal, matte, darkroom, album }
    var material: Material = .matte

    var body: some View {
        ZStack {
            switch material {
            case .leather:
                Color(hex: 0x171615)
                Image(uiImage: MarkII.leather).resizable(resizingMode: .tile)
                LinearGradient(colors: [Color(hex: 0x514e47).opacity(0.23), .black.opacity(0.27), .black.opacity(0.27)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            case .metal:
                Image(uiImage: MarkII.brush).resizable(resizingMode: .tile)
                LinearGradient(stops: [.init(color: Color(hex: 0x464644), location: 0),
                                       .init(color: Color(hex: 0x353533), location: 0.12),
                                       .init(color: Color(hex: 0x252524), location: 0.84),
                                       .init(color: Color(hex: 0x111111), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .blendMode(.hardLight)
                LinearGradient(colors: [.white.opacity(0.067), .clear, .black.opacity(0.067), .white.opacity(0.067)],
                               startPoint: UnitPoint(x: 0, y: 0.2), endPoint: UnitPoint(x: 1, y: 0.8))
                VStack(spacing: 0) {
                    Color.white.opacity(0.24).frame(height: 1)
                    Spacer(minLength: 0)
                    Color.white.opacity(0.18).frame(height: 1)
                    Color.black.opacity(0.85).frame(height: 2)
                }
            case .matte:
                LinearGradient(colors: [Color(hex: 0x1b1b19), Color(hex: 0x0e0e0d)],
                               startPoint: .top, endPoint: .bottom)
                EllipticalGradient(colors: [Color(hex: 0x665439).opacity(0.22), .clear],
                                   center: UnitPoint(x: 0.2, y: -0.2), startRadiusFraction: 0, endRadiusFraction: 0.78)
            case .darkroom, .album:
                let start: Color = material == .darkroom ? Color(hex: 0x482018) : Color(hex: 0x231f19)
                RadialGradient(colors: [start, material == .album ? Color(hex: 0x100e0a) : MarkII.black],
                               center: material == .album ? .center : .topLeading,
                               startRadius: 6, endRadius: 660)
            }
        }
        .compositingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Test the whole inscription. For a mixed-language name use the system cascade
// consistently rather than switching typefaces partway through the same name.
extension HalfType {
    static func covers(_ text: String, face: String) -> Bool {
        guard let font = UIFont(name: face, size: 20) else { return false }
        let characters = CTFontCopyCharacterSet(font as CTFont) as CharacterSet
        return text.unicodeScalars.allSatisfy { characters.contains($0) }
    }

    static func tape(_ text: String, size: CGFloat) -> Font {
        if covers(text, face: "Noteworthy-Bold") {
            return .custom("Noteworthy-Bold", fixedSize: size)
        }
        return .system(size: size, weight: .medium, design: .rounded)
    }
}

struct MarkPlate: View {
    let title: String
    let tier: MembershipTier
    var film = false
    var width: CGFloat = 142
    var serial: String?
    var wear: FinishWear? = nil

    // Keep the entire inscription in one face, including custom roll names.
    private func supportsTitle(_ face: String) -> Bool {
        HalfType.covers(title, face: face)
    }

    private var lettering: (font: Font, spacing: CGFloat) {
        if film {
            let font: Font = supportsTitle("Georgia-Bold") ? .custom("Georgia-Bold", fixedSize: 13).bold() : .system(size: 13, weight: .bold)
            return (font, 0.2)
        }
        let language = L10n.shared.language.appleCode ?? Bundle.main.preferredLocalizations.first
        switch language {
        case "zh-Hans" where supportsTitle("HalfCamZhiMangXing-Regular"):
            return (.custom("HalfCamZhiMangXing-Regular", fixedSize: 20), title.count == 2 ? 1.7 : 0.7)
        case "zh-Hant" where supportsTitle("HalfCamScriptTC-Regular"):
            return (.custom("HalfCamScriptTC-Regular", fixedSize: 21), title.count == 2 ? 1.7 : 0.7)
        case "zh-Hans", "zh-Hant", "ja", "ko":
            return (.system(size: 16, weight: .medium), title.count <= 4 ? 2 : 0.6)
        default:
            let long = title.count >= 13
            let size: CGFloat = title.count >= 18 ? 14 : (long ? 16 : 17)
            let font: Font = supportsTitle("Georgia-BoldItalic")
                ? .custom("Georgia-BoldItalic", fixedSize: size) : .system(size: size, weight: .bold)
            return (font, long ? 0.15 : 0.7)
        }
    }

    var body: some View {
        let style = lettering
        HStack(spacing: 6) {
            screw
            VStack(spacing: 1) {
                Text(title).font(style.font).tracking(style.spacing)
                if let serial {
                    Text(verbatim: serial).font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .tracking(0.55).opacity(0.84)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.67)
            .foregroundStyle(tier == .lifetime ? MarkII.lightGold : MarkII.ink)
            .frame(maxWidth: .infinity)
            .shadow(color: .white.opacity(tier == .lifetime ? 0 : 0.38), radius: 0, y: 0.4)
            screw.rotationEffect(.degrees(84))
        }
        .padding(.horizontal, 10)
        .frame(width: max(80, width), height: 33)
        .background {
            ZStack {
                switch tier {
                case .free: MarkII.steel
                case .yearly: MarkII.brass
                case .lifetime: HalfChrome.steelFill
                }
                Image(uiImage: MarkII.brush).resizable(resizingMode: .tile).blendMode(.overlay).opacity(0.72)
                if let wear { SurfaceReflection(material: .brushed, finish: wear) }
            }
            .compositingGroup()
        }
        .clipShape(RoundedRectangle(cornerRadius: 2.5))
        .overlay {
            RoundedRectangle(cornerRadius: 2.5)
                .strokeBorder(tier == .lifetime ? MarkII.gold : Color.white.opacity(0.44), lineWidth: 0.75)
        }
        .metalHighlight(RoundedRectangle(cornerRadius: 2.5), opacity: 0.28)
        .compositingGroup()
        .shadow(color: .black, radius: 1, y: 1)
        .shadow(color: .black.opacity(0.55), radius: 3, y: 3)
    }

    private var screw: some View {
        Circle().fill(MarkII.chrome).frame(width: 5, height: 5)
            .overlay {
                Capsule().fill(.black.opacity(0.76)).frame(width: 4, height: 0.82)
                    .overlay(alignment: .bottom) {
                        Color.white.opacity(0.27).frame(height: 0.25)
                    }
                    .overlay(alignment: .leading) {
                        Color(hex: 0xc4b292).opacity((wear?.dust ?? 0) * 0.56).frame(width: 0.92)
                    }
                    .rotationEffect(.degrees(-43 + Double((wear?.seed ?? 20) % 41) - 20))
            }
            .overlay {
                if let wear { ContactWear(part: .screw, finish: wear).equatable() }
            }
            .shadow(color: .black.opacity(0.65), radius: 0.5, y: -0.5)
            .accessibilityHidden(true)
    }
}

struct Cassette: View {
    let film: FilmRecipe
    var height: CGFloat = 72

    var body: some View {
        Group {
            if let image = UIImage(named: "MarkII/cassettes/\(film.id).webp") {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                FilmPackView(film: film, selected: true)
                    .frame(width: 120, height: 144).scaleEffect(height / 144)
            }
        }
        .frame(width: height * 410 / 485, height: height)
        .shadow(color: .black.opacity(0.68), radius: height * 0.065, y: height * 0.06)
        .accessibilityHidden(true)
    }
}

struct MarkKnob: View {
    let symbol: String

    var body: some View {
        ZStack {
            Circle().fill(MarkII.chrome).frame(width: 31, height: 31)
            Circle().fill(RadialGradient(colors: [Color(white: 0.33), Color(white: 0.10)],
                                         center: .topLeading, startRadius: 0, endRadius: 34))
                .frame(width: 28, height: 28)
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(MarkII.paper).shadow(color: .black, radius: 1, y: 1)
        }
        .shadow(color: .black.opacity(0.82), radius: 2, y: 2)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
}

struct MarkHeader<Trailing: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.coverCameraInset) private var coverInset
    let title: String
    var closeTitle = L("合上")
    var closeID = "header.close"
    var film = false
    var handle = false
    var plateAction: (() -> Void)? = nil
    var close: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        GeometryReader { geo in
            let available = max(0, geo.size.width - coverInset)
            let width = min(available, 1000)
            // Reserve a wider plate for long localized headings. Leave room for
            // the close latch on both sides, and keep the camera/film widths fixed.
            let standard = min(film ? 155 : 142, max(92, width * 0.36))
            let longTitle = !film && title.count >= (title.utf8.count == title.count ? 11 : 8)
            let plate = longTitle ? max(standard, min(180, width - 158)) : standard
            let nameplate = MarkPlate(title: title, tier: model.tier, film: film, width: plate)
            let side = max(50, (width - plate) / 2 - 16)
            HStack(spacing: 0) {
                CloseLatch(title: closeTitle, action: close)
                    .accessibilityIdentifier(closeID)
                    .frame(width: side, alignment: .leading)
                if let plateAction {
                    Button(action: plateAction) {
                        nameplate
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(title + " · " + L("胶卷信息"))
                    .accessibilityIdentifier("viewer.details")
                } else {
                    nameplate
                }
                ZStack(alignment: .trailing) {
                    Color.clear.allowsHitTesting(false)
                    trailing.padding(.leading, 5)
                }.frame(width: side)
            }
            .frame(width: available, height: geo.size.height)
        }
        .frame(height: MarkLayout.headerControls)
        .padding(.top, MarkLayout.headerInset)
        .padding(.bottom, coverInset > 0 ? 12 : 0)
        .overlay(alignment: .top) {
            if handle {
                Capsule().fill(HalfChrome.latchFill).frame(width: 52, height: 4)
                    .shadow(color: .black, radius: 1, y: 1).padding(.top, 2)
            }
        }
        .background {
            MarkSurface(material: .metal)
                .frame(height: MarkLayout.capHeight)
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: [.top, .horizontal])
        }
        .shadow(color: .black.opacity(0.50), radius: 4, y: 2)
        .zIndex(1)
    }
}

extension MarkHeader where Trailing == EmptyView {
    init(_ title: String, close: @escaping () -> Void) {
        self.init(title: title, close: close) { EmptyView() }
    }
}

/// Sheets share their body material all the way to the rounded top edge.
struct SheetHeader<Trailing: View>: View {
    let title: String
    var titleLines = 1
    var closeTitle = L("合上")
    var draggable = true
    let close: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.shared.chrome()
                close()
            } label: {
                Text(closeTitle)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(MarkII.silver)
            .accessibilityIdentifier("header.close")
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(title)
                .font(.headline)
                .lineLimit(titleLines).multilineTextAlignment(.center)
                .foregroundStyle(MarkII.paper)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity)

            trailing.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, 18)
        .padding(.top, draggable ? 14 : 6)
        .padding(.bottom, 4)
        .overlay(alignment: .top) {
            if draggable {
                Capsule()
                    .fill(.black.opacity(0.68))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                    .shadow(color: .white.opacity(0.24), radius: 0.5, y: 1)
                    .frame(width: 38, height: 5)
                    .padding(.top, 7)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(MarkII.line).frame(height: 0.5).padding(.horizontal, 20)
        }
        .presentationDragIndicator(.hidden)
    }
}

enum MarkSpacing {
    static let section: CGFloat = 24
    static let row: CGFloat = 54
    static let action: CGFloat = 50
}

enum MarkTool: String {
    case stereo, contact
    var seenKey: String { "halfcam.markII.seen." + rawValue }
    func markOpened() {
        if !UserDefaults.standard.bool(forKey: seenKey) {
            UserDefaults.standard.set(true, forKey: seenKey)
        }
    }
}

struct MarkToolTitle: View {
    let title: String
    @AppStorage private var opened: Bool

    init(_ title: String, tool: MarkTool) {
        self.title = title
        _opened = AppStorage(wrappedValue: false, tool.seenKey)
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(title)
            if !opened {
                Text(verbatim: "NEW")
                    .font(.system(size: 9, weight: .bold)).italic().tracking(0.7)
                    .foregroundStyle(MarkII.lightGold)
                    .padding(.horizontal, 5).frame(height: 15)
                    .background(MarkII.lightGold.opacity(0.06), in: RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(MarkII.lightGold.opacity(0.63), lineWidth: 0.65))
                    .fixedSize()
                    .accessibilityLabel(L("新功能"))
            }
        }
    }
}

extension View {
    func drawerSurface() -> some View {
        padding(.horizontal, 20).padding(.vertical, 19)
            .background {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x302e2a), Color(hex: 0x1b1a18)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(MarkII.line))
                    .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
            }
    }

    func drawerHeading() -> some View {
        font(.system(size: 19, weight: .semibold, design: .serif))
            .accessibilityAddTraits(.isHeader)
    }
}

struct MarkAction: View {
    var title: String
    var primary = true
    var height: CGFloat = MarkSpacing.action

    var destructive: Bool
    var tool: MarkTool?

    init(_ title: String, primary: Bool = true, height: CGFloat = MarkSpacing.action, tool: MarkTool? = nil, destructive: Bool = false) {
        self.tool = tool
        self.destructive = destructive
        self.title = title
        self.primary = primary
        self.height = height
    }

    var body: some View {
        Group {
            if let tool { MarkToolTitle(title, tool: tool) } else { Text(title) }
        }
            .font(primary ? Font.subheadline.weight(.semibold) : Font.callout.weight(.medium))
            .foregroundStyle(destructive ? (primary ? MarkII.paper : Color(hex: 0xffaaa1)) :
                                (primary ? MarkII.ink : MarkII.paper))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: max(44, height))
            .background(primary ? (destructive ? Color(hex: 0x862f2b) : MarkII.paper) : Color.white.opacity(0.065),
                        in: RoundedRectangle(cornerRadius: primary ? 9 : 7))
            .overlay(RoundedRectangle(cornerRadius: primary ? 9 : 7).strokeBorder(MarkII.line, lineWidth: 0.7))
            .contentShape(Rectangle())
    }
}

struct MarkSwitch: ToggleStyle {
    var stacked = false

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
            Haptics.shared.detent()
        } label: {
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                 : AnyLayout(HStackLayout(spacing: 12))
            layout {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                let on = configuration.isOn
                Capsule().fill(on ? Color(hex: 0x3f2e18) : .black.opacity(0.5))
                    .frame(width: 54, height: 28)
                    .overlay(Capsule().strokeBorder(on ? MarkII.gold.opacity(0.8) : .white.opacity(0.25)))
                    .overlay(alignment: .leading) {
                        if on {
                            Circle().fill(MarkII.lightGold).frame(width: 6).shadow(color: MarkII.gold, radius: 4)
                                .padding(.leading, 11)
                        }
                    }
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(MarkII.chrome).frame(width: 22)
                            .shadow(color: .black, radius: 2, y: 1).padding(3)
                    }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

struct MarkSegment: View {
    let labels: [String]
    let selected: Int
    var height: CGFloat = 37
    var pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(labels.indices, id: \.self) { index in
                let on = index == selected
                Button {
                    guard !on else { return }
                    pick(index)
                    Haptics.shared.chrome()
                } label: {
                    Text(labels[index])
                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.68)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity, minHeight: height - 6)
                        .foregroundStyle(on ? MarkII.ink : MarkII.paper)
                        .background(on ? MarkII.paper : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.horizontal, 3)
        .background {
            RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.50)).frame(height: height)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(MarkII.line))
        }
    }
}


/// Short drawers fit their content. Keep both actions reachable when a
/// translation wraps, the window shrinks or accessibility text grows.
struct MarkDrawer<Content: View, Actions: View>: View {
    var busy = false
    var scrollActionsWhenShort = false
    var cancel: () -> Void
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions
    @State private var contentHeight: CGFloat?

    private func closeDrawer() {
        guard !busy else { return }
        Haptics.shared.chrome()
        cancel()
    }

    var body: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            let scrollActions = scrollActionsWhenShort && (layout.desk ? layout.lowerPane : geo.size.height) < 300
            Color.black.opacity(0.58).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { closeDrawer() }
            VStack(spacing: 14) {
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { contentHeight = $0 }
                    if scrollActions { actions.padding(.top, 14) }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .frame(maxHeight: scrollActions ? nil : contentHeight)
                if !scrollActions { actions.fixedSize(horizontal: false, vertical: true) }
            }
            .disabled(busy)
            .drawerSurface()
            .frame(maxWidth: 482)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
            .frame(maxWidth: layout.compactSpread ? layout.rightPane : .infinity,
                   maxHeight: layout.desk ? layout.lowerPane : .infinity, alignment: .bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .buttonStyle(.plain)
        .foregroundStyle(MarkII.paper)
        .accessibilityAddTraits(.isModal)
        .blocksFeedback()
        .accessibilityAction(.escape) { closeDrawer() }
        .onKeyPress(.escape) { closeDrawer(); return .handled }
        .transition(.identity)
    }
}
