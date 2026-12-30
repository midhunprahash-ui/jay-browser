import SwiftUI

/// Three short screens, once.
struct Welcome: View {
    let model: WindowModel
    @State private var step: Int
    @State private var asked = false
    init(model: WindowModel, step: Int = 0) { self.model = model; _step = State(initialValue: model.browser.welcomeStep ?? step) }

    var body: some View {
        ZStack {
            Color.paper.contentShape(.rect)
            VStack(alignment: .leading, spacing: 0) {
                BirdMark().frame(width: 56, height: 56).padding(.bottom, 26).accessibilityHidden(true)
                Group {
                    switch step {
                    case 0:
                        title("Close anything. You can find it again.")
                        text("Jay remembers the words of the pages you read. Weeks later, type any of them and it takes you back to the exact passage.")
                        VStack(alignment: .leading, spacing: 6) {
                            Text("octopus arms last week").font(.system(size: 13)).foregroundStyle(Color.faint)
                            Text(marked("The suckers of an \u{2}octopus\u{3} carry receptors that let the animal taste whatever its \u{2}arms\u{3} touch.", base: .quiet)).font(.system(size: 17, design: .serif)).lineSpacing(4)
                        }.padding(.leading, 18).overlay(alignment: .leading) { Rectangle().fill(Color.jay).frame(width: 2) }.padding(.top, 24)
                    case 1:
                        title("What Jay never keeps")
                        VStack(alignment: .leading, spacing: 13) {
                            line("Anything in a private window")
                            line("Anything you type into a form")
                            line("Pages with a password or card field")
                            line("Bank, health, mail and password sites")
                        }.padding(.top, 4)
                        text("Everything else stays on this Mac. There is no account and nothing is sent to us. You can forget a page, a site or everything at any time.").padding(.top, 20)
                    default:
                        title("Use Jay for every link?")
                        text(asked ? "macOS will ask you to confirm. You can change this later in System Settings." : "Links from other apps can open in Jay. You can decide later in Settings.")
                    }
                }
                Spacer(minLength: 20)
                HStack(spacing: 12) {
                    if step < 2 {
                        Button("Continue") { withAnimation(Theme.quick) { step += 1 } }.buttonStyle(Prominent()).keyboardShortcut(.defaultAction)
                        Button("Skip") { done() }.buttonStyle(.plain).foregroundStyle(Color.quiet)
                    } else {
                        Button("Start browsing") { done() }.buttonStyle(Prominent()).keyboardShortcut(.defaultAction)
                        Button("Make Jay the default") { asked = true; makeDefaultBrowser() }.buttonStyle(.plain).foregroundStyle(Color.jay).disabled(asked)
                    }
                    Spacer()
                    HStack(spacing: 6) { ForEach(0..<3) { i in Circle().fill(i == step ? Color.jay : Color.line).frame(width: 6, height: 6) } }.accessibilityLabel("Step \(step + 1) of 3")
                }.font(.system(size: 13))
            }.frame(width: 460, height: 420, alignment: .topLeading)
        }
    }
    private func title(_ s: String) -> some View { Text(s).font(.system(size: 30, weight: .semibold, design: .serif)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true).padding(.bottom, 14) }
    private func text(_ s: String) -> some View { Text(s).font(.system(size: 15)).lineSpacing(4).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true) }
    private func line(_ s: String) -> some View { HStack(spacing: 11) { Image(systemName: "circle.slash").font(.system(size: 13)).foregroundStyle(Color.jay).accessibilityHidden(true); Text(s).font(.system(size: 15)).foregroundStyle(Color.ink) } }
    private func done() { model.browser.settings.welcomed = true; withAnimation(Theme.quick) { model.welcome = false }; if model.tabs.isEmpty { model.openRecall() } }
}

struct Prominent: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(nsColor: Theme.dynamic(0xFFFFFF, 0x0E1626))).padding(.horizontal, 16).frame(height: 32)
            .background(Color.jay.opacity(c.isPressed ? 0.8 : 1), in: .rect(cornerRadius: 8))
    }
}

@MainActor func makeDefaultBrowser() {
    let me = Bundle.main.bundleURL
    NSWorkspace.shared.setDefaultApplication(at: me, toOpenURLsWithScheme: "http") { _ in }
}

/// The jay's head: crest, eye stripe and bill from a few straight cuts. The app icon draws the same shape.
struct BirdMark: View {
    var body: some View {
        Canvas { c, s in
            c.withCGContext { g in g.translateBy(x: 0, y: s.height); g.scaleBy(x: s.width / 100, y: -s.height / 100); Bird.draw(in: g) }
        }
    }
}

enum Bird {
    static func poly(_ p: [(CGFloat, CGFloat)]) -> CGPath { let q = CGMutablePath(); q.addLines(between: p.map { CGPoint(x: $0.0, y: $0.1) }); q.closeSubpath(); return q }
    /// In a 100 by 100 box, y up, facing right.
    static func draw(in g: CGContext) {
        func fill(_ p: CGPath, _ v: UInt32) { g.addPath(p); g.setFillColor(Theme.rgb(v).cgColor); g.fillPath() }
        // Crest, crown, brow, throat and chest in one outline.
        let head = CGMutablePath()
        head.move(to: CGPoint(x: 18, y: 6))
        head.addCurve(to: CGPoint(x: 5, y: 95), control1: CGPoint(x: 27, y: 38), control2: CGPoint(x: 22, y: 68))
        head.addLine(to: CGPoint(x: 48, y: 81))
        head.addCurve(to: CGPoint(x: 79, y: 52), control1: CGPoint(x: 66, y: 80), control2: CGPoint(x: 77, y: 68))
        head.addCurve(to: CGPoint(x: 72, y: 6), control1: CGPoint(x: 81, y: 36), control2: CGPoint(x: 78, y: 20))
        head.closeSubpath()
        fill(head, 0x2F6FDE)
        g.saveGState(); g.addPath(head); g.clip()
        // The far side of the crest.
        fill(poly([(0, 100), (48, 81), (33, 63), (19, 60)]), 0x1D4FAE)
        // Pale cheek and throat, then the dark collar under them.
        let cheek = CGMutablePath()
        cheek.move(to: CGPoint(x: 90, y: 50)); cheek.addLine(to: CGPoint(x: 50, y: 50))
        cheek.addCurve(to: CGPoint(x: 90, y: 18), control1: CGPoint(x: 42, y: 30), control2: CGPoint(x: 62, y: 16))
        cheek.closeSubpath()
        g.addPath(cheek); g.setStrokeColor(Theme.rgb(0x15233F).cgColor); g.setLineWidth(11); g.strokePath()
        fill(cheek, 0xD9E4F7)
        g.restoreGState()
        // Beak and eye line are one stroke of dark ink.
        fill(poly([(49, 54), (77, 60), (99, 48), (77, 41), (60, 46)]), 0x15233F)
        g.setFillColor(Theme.rgb(0xF7F4EC).cgColor); g.fillEllipse(in: CGRect(x: 56, y: 58, width: 9, height: 9))
        g.setFillColor(Theme.rgb(0x15233F).cgColor); g.fillEllipse(in: CGRect(x: 59, y: 60, width: 5, height: 5))
    }

    /// The app icon: the bird on a paper tile, in the size and margins macOS expects.
    static func icon(_ px: Int) -> Data? {
        guard let g = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let k = CGFloat(px) / 1024
        g.scaleBy(x: k, y: k)
        let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
        g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 20 * k, color: CGColor(gray: 0, alpha: 0.3)); g.addPath(tile); g.setFillColor(Theme.rgb(0xF7F4EC).cgColor); g.fillPath(); g.restoreGState()
        g.addPath(tile); g.clip()
        g.translateBy(x: 196, y: 62); g.scaleBy(x: 6.6, y: 6.6)
        draw(in: g)
        return g.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    /// `Jay --write-icon folder` fills an .iconset for the build script.
    static func writeIconset(_ dir: URL) throws {
        for (n, s) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
            try icon(n * s)?.write(to: dir.appending(path: "icon_\(n)x\(n)\(s == 2 ? "@2x" : "").png"))
        }
    }
}
