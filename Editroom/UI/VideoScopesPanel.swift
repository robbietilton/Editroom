import SwiftUI

struct VideoScopesPanel: View {
    @ObservedObject var scopes: VideoScopeState
    @ObservedObject var source: SourcePreviewState
    @Binding var position: VideoScopesPosition
    @ObservedObject private var layout = PanelLayout.shared

    var body: some View {
        Group {
            if position == .right && !layout.scopesVisible {
                VStack {
                    IconButton(symbol: "waveform.path", size: 28, help: "Show video scopes") { layout.scopesVisible = true }
                        .accessibilityLabel("Show video scopes")
                    Spacer(minLength: 0)
                }
                .padding(.top, 3)
            } else {
                panel
            }
        }
        .background(Theme.panel)
        .onAppear { scopes.setActive(layout.scopesVisible) }
        .onChange(of: layout.scopesVisible) { _, visible in scopes.setActive(visible) }
        .onDisappear { scopes.setActive(false) }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    layout.scopesVisible.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: layout.scopesVisible ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                        Text("Video scopes").font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.textDim)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show or hide video scopes")
                .accessibilityValue(layout.scopesVisible ? "Expanded" : "Collapsed")
                Spacer(minLength: 4)
                if layout.scopesVisible {
                    HStack(spacing: 2) {
                        ForEach([2, 4], id: \.self) { count in
                            Button {
                                layout.scopesCount = count
                                layout.scopesHeight = count == 4 ? 340 : 220
                            } label: {
                                Text("\(count)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(layout.scopesCount == count ? Theme.text : Theme.textDim)
                                    .frame(width: 28, height: 22)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(layout.scopesCount == count ? Theme.hover : .clear))
                            }
                            .buttonStyle(.plain)
                            .help("Show \(count) video scopes")
                            .accessibilityLabel("Show \(count) video scopes")
                            .accessibilityAddTraits(layout.scopesCount == count ? .isSelected : [])
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Scope layout")
                }
                HStack(spacing: 2) {
                    ForEach(VideoScopesPosition.allCases, id: \.self) { dock in
                        IconButton(symbol: dock.symbol, active: position == dock, size: 24, help: dock.title) {
                            position = dock
                        }
                        .accessibilityLabel(dock.title)
                        .accessibilityAddTraits(position == dock ? .isSelected : [])
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Video scopes position")
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            if layout.scopesVisible {
                GeometryReader { geo in
                    let gap: CGFloat = 12
                    let columns = position == .right ? 1 : 2
                    let rows = layout.scopesCount / columns
                    let width = max(1, (geo.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns))
                    let height = max(1, (geo.size.height - gap * CGFloat(rows - 1)) / CGFloat(rows))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns), spacing: gap) {
                        ForEach(Array(VideoScopeKind.allCases.prefix(layout.scopesCount)), id: \.self) { kind in
                            chart(kind).frame(width: width, height: height)
                        }
                    }
                    .overlay {
                        if scopes.frame == nil {
                            Text(source.current == nil ? "No video frame" : "Return to the timeline to see its scopes")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textDim)
                                .padding(8)
                                .background(Theme.panel.opacity(0.95))
                        }
                    }
                }
                .padding(.horizontal, 12)
                HStack {
                    Text(scopes.frame?.colorSpaceLabel ?? "Timeline output")
                    Spacer(minLength: 4)
                    Text("Post effects · sampled")
                }
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.textFaint)
                .padding(.horizontal, 12)
                .frame(height: 24)
            }
        }
    }

    private func chart(_ kind: VideoScopeKind) -> some View {
        VideoScopeChart(kind: kind, frame: scopes.frame)
    }
}

private enum VideoScopeKind: String, CaseIterable {
    case waveform = "Waveform", parade = "RGB Parade", vectorscope = "Vectorscope", histogram = "Histogram"
    var help: String {
        switch self {
        case .waveform: return "Luma by horizontal position in the frame. SDR uses IRE; HLG uses signal %, not nits."
        case .parade: return "Red, green and blue by horizontal position. Compare the channels to judge colour balance."
        case .vectorscope: return "Cb/Cr colour and saturation. Boxes mark 75% colour targets. In SDR the dashed line is the skin-tone hue reference."
        case .histogram: return "Distribution of brightness after all effects. Left is black; right is white."
        }
    }
}

private struct VideoScopeChart: View {
    let kind: VideoScopeKind
    let frame: VideoScopeFrame?
    private var channels: [Color] {
        Theme.current.isLight ? [Color(hex: 0xB52D3C), Color(hex: 0x248544), Color(hex: 0x2F65C2)]
            : [Color(hex: 0xEE6666), Color(hex: 0x56BF7A), Color(hex: 0x659DEE)]
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(kind.rawValue).foregroundStyle(Theme.textDim)
                Spacer(minLength: 0)
                Text(kind == .vectorscope ? "Cb / Cr" : kind == .histogram ? "Y · %" : (frame?.levelLabel ?? "IRE"))
                    .foregroundStyle(Theme.textFaint)
            }
            .font(.system(size: 10, weight: .medium))
            Canvas { ctx, size in
                let plot = CGRect(x: 25, y: 5, width: max(1, size.width - 30), height: max(1, size.height - 22))
                if kind == .vectorscope {
                    vector(ctx, size: size)
                } else {
                    grid(ctx, in: plot)
                    switch kind {
                    case .waveform:
                        if let frame { trace(frame.waveform, color: Theme.text, ctx: ctx, in: plot) }
                    case .parade:
                        for i in 0..<3 {
                            let column = CGRect(x: plot.minX + CGFloat(i) * plot.width / 3, y: plot.minY,
                                                width: max(1, plot.width / 3 - 3), height: plot.height)
                            if let frame { trace(frame.parade[i], color: channels[i], ctx: ctx, in: column) }
                            label(["R", "G", "B"][i], ctx: ctx, at: CGPoint(x: column.midX, y: plot.maxY + 10), color: channels[i])
                        }
                    case .histogram:
                        histogram(ctx, in: plot)
                    case .vectorscope: break
                    }
                    if kind != .parade {
                        label("0", ctx: ctx, at: CGPoint(x: plot.minX, y: plot.maxY + 10))
                        label("100", ctx: ctx, at: CGPoint(x: plot.maxX, y: plot.maxY + 10))
                        if kind == .histogram { label("50", ctx: ctx, at: CGPoint(x: plot.midX, y: plot.maxY + 10)) }
                        else { label("Frame X %", ctx: ctx, at: CGPoint(x: plot.midX, y: plot.maxY + 10)) }
                    }
                }
            }
            .background(Theme.bg)
            .accessibilityLabel(kind.rawValue + ". " + kind.help + (frame.map { " \($0.colorSpaceLabel), \($0.sampleCount) sampled pixels." } ?? " No frame."))
        }
        .help(kind.help)
    }

    private func label(_ text: String, ctx: GraphicsContext, at point: CGPoint, color: Color = Theme.textDim,
                       anchor: UnitPoint = .center) {
        ctx.draw(Text(text).font(.system(size: 9)).foregroundColor(color), at: point, anchor: anchor)
    }

    private func grid(_ ctx: GraphicsContext, in rect: CGRect) {
        var path = Path()
        for i in 0...4 {
            let y = rect.minY + CGFloat(i) * rect.height / 4
            path.move(to: CGPoint(x: rect.minX, y: y)); path.addLine(to: CGPoint(x: rect.maxX, y: y))
            if kind != .histogram {
                label("\(100 - i * 25)", ctx: ctx, at: CGPoint(x: rect.minX - 4, y: y), anchor: .trailing)
            }
        }
        ctx.stroke(path, with: .color(Theme.ink.opacity(0.1)), lineWidth: 0.5)
    }

    private func trace(_ image: CGImage, color: Color, ctx: GraphicsContext, in rect: CGRect) {
        var resolved = ctx.resolve(Image(decorative: image, scale: 1).interpolation(.high).renderingMode(.template))
        resolved.shading = .color(color)
        ctx.draw(resolved, in: rect)
    }

    private func histogram(_ ctx: GraphicsContext, in rect: CGRect) {
        guard let bins = frame?.histogram, let peak = bins.max(), peak > 0 else { return }
        let width = max(1, rect.width / CGFloat(bins.count))
        var bars = Path()
        for (i, count) in bins.enumerated() where count > 0 {
            let height = sqrt(CGFloat(count) / CGFloat(peak)) * rect.height
            let x = min(rect.maxX - width, rect.minX + CGFloat(i) * rect.width / CGFloat(bins.count))
            bars.addRect(CGRect(x: x, y: rect.maxY - height, width: width, height: height))
        }
        ctx.fill(bars, with: .color(Theme.text.opacity(0.65)))
    }

    private func vector(_ ctx: GraphicsContext, size: CGSize) {
        let radius = max(1, min(size.width - 38, size.height - 28) / 2)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        func point(_ chroma: CGPoint) -> CGPoint {
            CGPoint(x: center.x + chroma.x * radius * 2, y: center.y - chroma.y * radius * 2)
        }
        var grid = Path()
        grid.addEllipse(in: rect); grid.addEllipse(in: rect.insetBy(dx: radius / 2, dy: radius / 2))
        grid.move(to: CGPoint(x: rect.minX, y: center.y)); grid.addLine(to: CGPoint(x: rect.maxX, y: center.y))
        grid.move(to: CGPoint(x: center.x, y: rect.minY)); grid.addLine(to: CGPoint(x: center.x, y: rect.maxY))
        ctx.stroke(grid, with: .color(Theme.ink.opacity(0.16)), lineWidth: 0.5)
        let hlg = frame?.hlg ?? false
        if !hlg {
            // Conventional +I reference: 123 degrees counter-clockwise from +Cb.
            let angle = 123.0 * Double.pi / 180
            var reference = Path()
            reference.move(to: center)
            reference.addLine(to: point(CGPoint(x: cos(angle) * 0.5, y: sin(angle) * 0.5)))
            ctx.stroke(reference, with: .color(Theme.textFaint), style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
        }
        if let frame { trace(frame.vectorscope, color: Theme.text, ctx: ctx, in: rect) }
        let targets: [(String, Double, Double, Double)] = [("R", 0.75, 0, 0), ("Mg", 0.75, 0, 0.75), ("B", 0, 0, 0.75),
                                                         ("Cy", 0, 0.75, 0.75), ("G", 0, 0.75, 0), ("Y", 0.75, 0.75, 0)]
        for (name, r, g, b) in targets {
            let chroma = VideoScopeAnalyzer.chroma(r: r, g: g, b: b, hlg: hlg)
            let p = point(chroma)
            ctx.stroke(Path(CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(Theme.textFaint), lineWidth: 0.7)
            let length = hypot(chroma.x, chroma.y)
            label(name, ctx: ctx, at: CGPoint(x: p.x + chroma.x / length * 11, y: p.y - chroma.y / length * 11))
        }
    }
}
