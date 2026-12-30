import SwiftUI

// The look of the dome's assembly booklet, so building and scanning feel like one thing: white pages, thin titles,
// a small blue line above them, large thin step numbers, pale panels, and the dome from above with its LEDs.
// Where you look at cloth or take a photo the screen is pure grey, so it adds no colour of its own.
// Blue is for what is on, chosen or next; red only for warnings and for what is left out.

enum Look {
    static let page = pair(0xFFFFFF, 0x1C1C1C)
    /// the grey of `page` in the tools, for the bar above them: the bar follows the app, which is light
    static let room = Color(uiColor: color(0x1C1C1C))
    static let panel = pair(0xFFFFFF, 0x272727)
    static let pale = pair(0xF6F8FB, 0x303030)
    static let ink = Color(uiColor: inkUI)
    static let dim = pair(0x5F687B, 0xADADAD)
    static let line = pair(0xE2E6EE, 0x434343)
    static let edge = pair(0xC5CBD7, 0x5A5A5A)
    static let strong = pair(0x9AA2B4, 0x7D7D7D)
    static let blue = Color(uiColor: blueUI)
    static let good = pair(0x245CB4, 0x9DBDF2)
    static let red = pair(0xD63A2E, 0xFF8A7D)
    static let armA = pair(0xCFD4DF, 0x4C4C4C)
    static let armB = pair(0xB9CBE9, 0x5C6675)
    /// the light's ray, and found highlights, on dark
    static let ray = Color(uiColor: color(0x9DBDF2))
    static let shutter = Color(uiColor: color(0xD63A2E))

    private static let blueUI = dynamic(0x245CB4, 0x3570CC)
    private static let inkUI = dynamic(0x1D2430, 0xEDEDED)

    /// one colour for the white pages, one for the grey tools
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) }
    }
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color { Color(uiColor: dynamic(light, dark)) }

    private static func color(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// The parts that UIKit draws: titles in the bar and segmented controls.
    static func dressUIKit() {
        func font(_ size: CGFloat) -> UIFont { UIFont(name: Font.Inter.medium.rawValue, size: size) ?? .systemFont(ofSize: size, weight: .medium) }
        UINavigationBar.appearance().titleTextAttributes = [.font: font(16)]
        let segments = UISegmentedControl.appearance()
        segments.selectedSegmentTintColor = blueUI
        segments.setTitleTextAttributes([.font: font(13), .foregroundColor: inkUI], for: .normal)
        segments.setTitleTextAttributes([.font: font(13), .foregroundColor: UIColor.white], for: .selected)
    }
}

extension Font {
    enum Inter: String { case thin = "Inter-ExtraLight", regular = "Inter-Regular", medium = "Inter-Medium", semibold = "Inter-SemiBold" }

    /// The booklet's typeface. It grows with the text size set on the iPhone, like the text style it stands for.
    static func inter(_ style: TextStyle, _ weight: Inter = .regular) -> Font {
        let size: CGFloat
        switch style {
        case .largeTitle: size = 34
        case .title: size = 27
        case .title2: size = 22
        case .headline: size = 17
        case .subheadline: size = 15
        case .footnote: size = 14
        case .caption: size = 13
        case .caption2: size = 12
        default: size = 16
        }
        return .custom(weight.rawValue, size: size, relativeTo: style)
    }

    static func inter(size: CGFloat, _ weight: Inter, relativeTo style: TextStyle = .largeTitle) -> Font {
        .custom(weight.rawValue, size: size, relativeTo: style)
    }
}

// MARK: pages

/// The small blue line above a title.
struct Overline: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.inter(.caption2, .semibold)).tracking(1.7).textCase(.uppercase).foregroundStyle(Look.blue)
    }
}

/// The opening of a page: where you are, a thin title, one line of explanation.
struct PageHead: View {
    let over: String
    let title: String
    var sub: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Overline(over)
            Text(title).font(.inter(.largeTitle, .thin)).tracking(-0.4).foregroundStyle(Look.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let sub { Text(sub).font(.inter(.subheadline)).foregroundStyle(Look.dim).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A white page that scrolls, with its title on the page instead of in the bar.
struct Page<Content: View>: View {
    let over: String
    let title: String
    var sub: String?
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHead(over: over, title: title, sub: sub)
                content
            }
            .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 40)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Look.page)
        .titleOnPage(title)
    }
}

/// The clock stays black, because the app is light: unreadable on the grey screens. A pushed screen can't hide the
/// status bar itself, so it is counted here and the root of the app hides it.
@Observable final class GreyScreens {
    static let shared = GreyScreens()
    var open = 0

    /// iOS 18 draws the title and the back button in the app's light colours, although `greyRoom` asks for a dark bar.
    /// There the app paints them itself.
    static let paintsBar: Bool = {
        if #available(iOS 26, *) { return false }
        if #available(iOS 18, *) { return true }
        return false
    }()
    /// the back button takes the colour of the whole app
    var tint: Color { Self.paintsBar && open > 0 ? .white : Look.blue }
}

private struct NoClock: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onAppear { GreyScreens.shared.open += 1 }
            .onDisappear { GreyScreens.shared.open -= 1 }
    }
}

extension View {
    /// Keeps the title for VoiceOver and the back button, but leaves the bar empty: the page itself shows it.
    func titleOnPage(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .principal) { Text(verbatim: " ").accessibilityHidden(true) } }
            .toolbarBackground(Look.page, for: .navigationBar)
    }

    /// The grey room around a photo or a cloth. `title` is what the bar shows.
    func greyRoom(_ title: String = "") -> some View {
        background(Look.page)
            .tint(Look.blue)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if GreyScreens.paintsBar && !title.isEmpty {
                    ToolbarItem(placement: .principal) {
                        Text(title).font(.inter(size: 16, .medium, relativeTo: .headline)).foregroundStyle(.white).lineLimit(1)
                    }
                }
            }
            .toolbarBackground(Look.room, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .environment(\.colorScheme, .dark)
            .modifier(NoClock())
    }

    /// The controls under a photo or over a cloth.
    func toolPanel(cornerRadius: CGFloat = 12) -> some View {
        background(Look.panel.opacity(0.95), in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay { RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Look.line) }
            .environment(\.colorScheme, .dark)
    }

    /// White lines drawn on a photo stay visible on light cloth.
    func overPhoto() -> some View { shadow(color: .black.opacity(0.8), radius: 1) }

    func hint() -> some View {
        font(.inter(.footnote)).foregroundStyle(Look.dim).fixedSize(horizontal: false, vertical: true)
    }
}

extension Text {
    /// heading of a group in a form
    func formHeading() -> some View { font(.inter(.subheadline, .semibold)).foregroundStyle(Look.ink).textCase(nil) }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Look.line).frame(height: 1) }
}

enum StepStage { case done, now, later }

/// A numbered step of the booklet: a large thin number, a heading and what to do.
struct Step<Content: View>: View {
    var number: Int?
    let title: String
    let stage: StepStage
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let number {
                Text("\(number)").font(.inter(size: 40, .thin)).foregroundStyle(stage == .now ? Look.blue : Look.strong)
                    .frame(minWidth: 48, alignment: .leading).padding(.top, -9)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(title).font(.inter(.headline, .semibold)).foregroundStyle(stage == .later ? Look.dim : Look.ink)
                        .accessibilityAddTraits(.isHeader)
                    if stage == .done {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                            .frame(width: 18, height: 18).background(Look.blue, in: Circle())
                            .accessibilityLabel("done")
                    }
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 22)
        .overlay(alignment: .top) { Hairline() }
    }
}

/// Facts in a pale panel, like the parts list of a step in the booklet.
struct Facts: View {
    let rows: [(String, String)]
    var body: some View {
        VStack(spacing: 8) {
            ForEach(rows.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline) {
                    Text(rows[i].0).foregroundStyle(Look.dim)
                    Spacer(minLength: 12)
                    Text(rows[i].1).font(.inter(.subheadline, .medium)).monospacedDigit().foregroundStyle(Look.ink).multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.inter(.subheadline))
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Look.pale, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.line) }
    }
}

/// A line that needs attention.
struct Warning: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label { Text(text).foregroundStyle(Look.ink) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(Look.red) }
            .font(.inter(.footnote)).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: buttons

struct BoxLook: ViewModifier {
    var main = false
    var small = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .font(.inter(small ? .caption : .subheadline, .medium))
            .foregroundStyle(main ? Color.white : Look.ink)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, small ? 10 : 14).padding(.vertical, small ? 6 : 8)
            .frame(minHeight: small ? 34 : 44)
            .background(main ? Look.blue : Look.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { if !main { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.edge) } }
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(isEnabled ? 1 : 0.42)
    }
}

/// A button with a border, or filled blue for the next thing to do.
struct BoxButton: ButtonStyle {
    var main = false
    var small = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(BoxLook(main: main, small: small)).opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A row in a list of actions, with a hairline under it.
struct RowButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(BlueIcon()).font(.inter(.body)).foregroundStyle(Look.ink)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Hairline() }
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.42)
    }
}

struct BlueIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.icon.foregroundStyle(Look.blue).frame(width: 24)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension ButtonStyle where Self == BoxButton {
    static var box: BoxButton { BoxButton() }
    static var boxMain: BoxButton { BoxButton(main: true) }
    static var boxSmall: BoxButton { BoxButton(small: true) }
}

extension ButtonStyle where Self == RowButton {
    static var row: RowButton { RowButton() }
}

/// A named choice from a menu, with the current value in the button.
struct MenuField<Value: Hashable, Options: View>: View {
    let title: String
    let value: String
    @Binding var selection: Value
    @ViewBuilder let options: Options

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.inter(.subheadline)).foregroundStyle(Look.dim)
            Spacer(minLength: 8)
            Menu {
                Picker(title, selection: $selection) { options }
            } label: {
                HStack(spacing: 8) {
                    Text(value)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .medium)).foregroundStyle(Look.dim)
                }
                .modifier(BoxLook())
            }
            .accessibilityLabel("\(title): \(value)")
        }
    }
}

/// Work in progress, over the page.
struct BusyBox: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        VStack(spacing: 12) { ProgressView(); Text(text).font(.inter(.footnote)).foregroundStyle(Look.ink) }
            .padding(24)
            .background(Look.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Look.line) }
            .shadow(color: .black.opacity(0.12), radius: 20, y: 6)
    }
}
