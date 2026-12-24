import SwiftUI
import WholeKit

/// The same miniature desktops as Quick Capture. These pictures never initiate a test or a hold.
struct ToolGuide: View {
    @Environment(\.wholeTypeScale) private var scale
    let network: Bool
    var extensionChoice: AwakePresets.Choice = .preset(.minutes(15))
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var aiming = false
    @State private var pressed = false
    @State private var started = false
    @State private var uploading = false

    private var plays: Bool {
        let tools = MenuBarSettingsModel.shared.popover
        return (network ? tools.network : tools.awake) && !reduced && !WholeMotion.isReduced
    }

    private func demonstrate() async {
        aiming = false
        pressed = false
        started = false
        uploading = false
        guard plays else { return }
        do {
            try await Task.sleep(for: .milliseconds(200))
            aiming = true
            try await Task.sleep(for: .milliseconds(network ? 350 : 650))
            pressed = true
            try await Task.sleep(for: .milliseconds(160))
            pressed = false
            started = true
            guard network else { return }
            try await Task.sleep(for: NetworkChartExample.runTime + .milliseconds(350))
            uploading = true
        } catch { return }
    }

    var body: some View {
        let tools = MenuBarSettingsModel.shared.popover
        GuideStrip(enabled: network ? tools.network : tools.awake) {
            if network {
                GuideStep(1, title: "Click Start") { speedCard(nil) }
                GuideStep(2, title: "Blue tracks downloads") { speedCard(.download) }
                GuideStep(3, title: "Purple tracks uploads") { speedCard(.upload) }
            } else {
                GuideStep(1, title: "Choose a time and start") { AwakeScene(step: 1) }
                GuideStep(2, title: "Extend the timer") {
                    AwakeScene(step: 2, extensionChoice: extensionChoice, pressed: pressed, extended: started || !plays)
                }
                GuideStep(3, title: "Stay awake with lid closed") { AwakeScene(step: 3) }
            }
        }
        .task(id: [network, plays]) { await demonstrate() }
    }

    private func speedCard(_ direction: NetworkDirection?) -> some View {
        GeometryReader { proxy in
            let ratio = 0.67 * scale.factor
            Group {
                if let direction {
                    NetworkChartExample(
                        direction: direction, animated: plays, running: direction == .download ? started : uploading
                    )
                    .frame(
                        width: max(PanelGrid.cardWidth, (proxy.size.width - 2 * WholeMetrics.sectionGap) / ratio))
                } else {
                    SpeedGauge.illustration().frame(width: PanelGrid.cardWidth)
                        .overlay {
                            Image(nsImage: NSCursor.arrow.image)
                                .offset(
                                    x: plays && !aiming ? GaugeView.size : GaugeView.innerWidth / 2,
                                    y: plays && !aiming ? GaugeView.size / 2 : WholeMetrics.boxGap
                                )
                                .wholeAnimation(WholeMotion.melt, value: aiming)
                        }
                }
            }
            .modifier(CaptureStepSurface(shape: RoundedRectangle(cornerRadius: AppearanceGrid.windowRadius)))
            .scaleEffect(direction == nil && pressed ? WholeMotion.pressScale : 1)
            .wholeAnimation(WholeMotion.step, value: pressed)
            .scaleEffect(ratio)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
    }
}

/// A tool in one picture, for choosing it (the onboarding's Tools page): a scene from its guide.
struct ToolPicture: View {
    enum Tool: CaseIterable { case speedTest, keepAwake, quickCapture }
    let tool: Tool
    let enabled: Bool

    /// Mid-test, with the download's ticks lit.
    private static let rate = 350_000_000.0

    var body: some View {
        GuidePicture(enabled: enabled, height: AppearanceGrid.toolPicture) {
            switch tool {
            case .speedTest:
                SpeedGauge.illustration(rate: Self.rate, direction: .download)
                    .frame(width: PanelGrid.cardWidth)
                    .modifier(CaptureStepSurface(shape: RoundedRectangle(cornerRadius: AppearanceGrid.windowRadius)))
            case .keepAwake: AwakeScene(step: 1)
            case .quickCapture: QuickCaptureSteps.selection
            }
        }
    }
}

/// One evening across three tiles. The cards use the Awake dial's gold against a dusk sky.
private struct AwakeScene: View {
    let step: Int
    var extensionChoice: AwakePresets.Choice = .preset(.minutes(15))
    var pressed = false
    var extended = false
    private let amber = WholeColors.lamplight
    private let ink = Color(red: 0.065, green: 0.078, blue: 0.15)

    var body: some View {
        ZStack {
            sky
            if step == 3 {
                MacBookAtNight().frame(width: 174, height: 84)
            } else {
                timer
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// Three points in the same evening. The light falls on the sky only, behind opaque ridgelines.
    private var sky: some View {
        let sunset = step == 1
        let night = step == 3
        let horizon =
            sunset
            ? Color(red: 1, green: 0.68, blue: 0.49)
            : night ? Color(red: 0.40, green: 0.50, blue: 0.80) : Color(red: 0.96, green: 0.54, blue: 0.62)
        let middle =
            sunset
            ? Color(red: 0.62, green: 0.43, blue: 0.64)
            : night ? Color(red: 0.15, green: 0.21, blue: 0.48) : Color(red: 0.35, green: 0.32, blue: 0.63)
        let zenith = sunset ? Color(red: 0.20, green: 0.21, blue: 0.47) : ink
        let sun = UnitPoint(x: 0.18, y: 0.58)
        return ZStack {
            LinearGradient(colors: [zenith, middle, horizon], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.81))
            if sunset {
                RadialGradient(
                    colors: [amber, horizon.opacity(0.65), horizon.opacity(0)],
                    center: sun, startRadius: 2, endRadius: 78)
            }
            Canvas { context, size in
                for i in 1...(night ? 38 : sunset ? 6 : 20) {
                    let x = size.width * CGFloat((i * 43 + step * 29) % 103) / 103
                    let y = size.height * CGFloat((i * i * 7 + step * 19) % 83) / 155
                    if night && y > size.height * 0.34 && x > size.width * 0.24 && x < size.width * 0.86 { continue }
                    let diameter: CGFloat = i.isMultiple(of: 7) ? 1.65 : 1
                    let star = CGRect(x: x, y: y, width: diameter, height: diameter)
                    context.fill(Path(ellipseIn: star), with: .color(.white.opacity(i.isMultiple(of: 3) ? 0.8 : 0.48)))
                }
                if sunset {
                    let disc = CGRect(x: size.width * sun.x - 7, y: size.height * sun.y - 7, width: 14, height: 14)
                    context.fill(Path(ellipseIn: disc), with: .color(Color(red: 1, green: 0.97, blue: 0.81)))
                }
                let ridges: [[CGFloat]] = [
                    [0.61, 0.68, 0.73, 0.71, 0.67, 0.69, 0.63, 0.71, 0.75, 0.70, 0.66, 0.59, 0.65],
                    [0.76, 0.73, 0.79, 0.82, 0.78, 0.74, 0.78, 0.81, 0.77, 0.72, 0.76, 0.73, 0.70],
                    [0.84, 0.88, 0.86, 0.90, 0.89, 0.84, 0.82, 0.85, 0.88, 0.91, 0.87, 0.82, 0.80],
                ]
                let distant = ink.mix(with: middle, by: 0.56)
                let near = ink.mix(with: middle, by: 0.23)
                for (index, heights) in ridges.enumerated() {
                    let stride = size.width / CGFloat(heights.count - 1)
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height))
                    for (i, height) in heights.enumerated() {
                        path.addLine(to: CGPoint(x: CGFloat(i) * stride, y: height * size.height))
                    }
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                    context.fill(path, with: .color([distant, near, ink][index]))
                }
            }
        }
    }

    private var timer: some View {
        let adding = step == 2
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var minutes = 60
        if adding, extended, case .preset(.minutes(let extra)) = extensionChoice { minutes += extra }
        let session = KeepAwakeCoordinator.Session(
            startedAt: start, endsAt: start + TimeInterval(minutes * 60), duration: .minutes(minutes), lidClosed: false)
        let reading = AwakeReading(session: session, now: start + (adding ? 900 : 0))
        return AwakeGauge(session: session).dial(reading)
            .padding(WholeMetrics.edgeInset)
            .modifier(CaptureStepSurface(shape: Circle()))
            .overlay(alignment: .bottomLeading) {
                if adding {
                    Text("+\(extensionChoice.title)").font(WholeType.emphasis).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: 62)
                        .padding(.horizontal, WholeMetrics.sectionGap).padding(.vertical, WholeMetrics.edgeInset)
                        .foregroundStyle(ink).background(amber.gradient, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                        .shadow(color: ink.opacity(0.5), radius: 4, y: 2)
                        .scaleEffect(pressed ? WholeMotion.pressScale : 1)
                        .offset(x: 60, y: pressed ? 0 : -2)
                        .wholeAnimation(WholeMotion.step, value: pressed)
                }
            }
            .offset(x: adding ? -26 : 0)
    }
}

/// The screen light is bounded by the hinge and the lid, with a softer reflection along the base.
private struct MacBookAtNight: View {
    private let light = WholeColors.lamplight
    private let edge = Color(red: 0.11, green: 0.13, blue: 0.25)

    var body: some View {
        ZStack {
            Image(systemName: "moon.fill")
                .font(WholeType.title).foregroundStyle(.white)
                .offset(x: -51, y: -23)
            // Soft spill beyond the open end. Only the light reflected inside the hinge has a hard boundary.
            RadialGradient(
                colors: [light.opacity(0.48), light.opacity(0)], center: .center, startRadius: 0, endRadius: 40
            )
            .frame(width: 80, height: 80)
            .scaleEffect(x: 1, y: 0.53)
            .offset(x: 49, y: -2)
            LinearGradient(
                stops: [
                    .init(color: .white, location: 0),
                    .init(color: light, location: 0.52),
                    .init(color: light.opacity(0.45), location: 0.72),
                    .init(color: light.opacity(0), location: 1),
                ], startPoint: .leading, endPoint: .trailing
            )
            .frame(width: 146, height: 26)
            .mask {
                Path { beam in
                    beam.move(to: CGPoint(x: 0, y: 26))
                    beam.addLine(to: CGPoint(x: 146, y: 0))
                    beam.addLine(to: CGPoint(x: 146, y: 26))
                    beam.closeSubpath()
                }
            }
            .compositingGroup()
            .blur(radius: 2.8)
            .shadow(color: light.opacity(0.48), radius: 6)
            .offset(x: 7, y: -3)
            Capsule()
                .fill(LinearGradient(colors: [.white, Color(white: 0.76)], startPoint: .top, endPoint: .bottom))
                .frame(width: 132, height: 4)
                .overlay(alignment: .bottom) {
                    Capsule().fill(light).frame(height: 1).padding(.horizontal, 2)
                        .shadow(color: light, radius: 2, y: 1)
                }
                .rotationEffect(.degrees(-10), anchor: .leading)
                .offset(y: 8)
            RoundedRectangle(cornerRadius: 4)
                .fill(
                    LinearGradient(
                        colors: [.white, Color(white: 0.80), Color(white: 0.59)],
                        startPoint: .top, endPoint: .bottom)
                )
                .frame(width: 136, height: 8)
                .overlay(alignment: .leading) {
                    HStack(spacing: 4) {
                        Capsule().fill(edge).frame(width: 8, height: 2)
                        Capsule().fill(edge).frame(width: 8, height: 2)
                    }.padding(.leading, 12)
                }
                .shadow(color: edge.opacity(0.6), radius: 2, y: 2)
                .offset(y: 14)
        }
    }
}
