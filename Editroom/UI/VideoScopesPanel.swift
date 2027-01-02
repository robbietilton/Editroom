import SwiftUI

/// The video scopes, in a column beside the picture. Black in every theme, like the viewer.
struct VideoScopesPanel: View {
    @ObservedObject var scopes: VideoScopes
    let hdr: Bool

    var body: some View {
        VStack(spacing: 10) {
            scope("Waveform", scopes.traces?.waveform, help: "Brightness across the picture, from black (0) to white (100)")
            scope("RGB Parade", scopes.traces?.parade, tints: [0xFF6B6B, 0x5FD38A, 0x6FA8FF],
                  help: "Red, green and blue across the picture. Uneven channels show a colour cast")
            scope("Vectorscope", scopes.traces?.vectorscope, round: true,
                  help: "Hue by direction, saturation by distance from the middle. Skin tones fall along the diagonal line")
        }
        .frame(width: 240)
    }

    private func scope(_ name: String, _ trace: CGImage?, tints: [UInt32] = [0xFFFFFF], round: Bool = false, help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name.loc).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.textDim).frame(height: 14)
            GeometryReader { geo in
                let height = geo.size.height, width = round ? min(geo.size.width, height) : geo.size.width
                ZStack {
                    if let trace {
                        Image(decorative: trace, scale: 1).resizable()
                            .overlay { HStack(spacing: 0) { ForEach(tints, id: \.self) { Color(hex: $0) } }.blendMode(.multiply) }
                            .compositingGroup()
                    }
                    ScopeLines(round: round, hdr: hdr)
                }
                .frame(width: width, height: round ? width : height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
            }
        }
        .help(help.loc)
    }
}

/// A scope's lines. Apart from the trace, so they aren't drawn again with every frame.
private struct ScopeLines: View {
    let round: Bool
    let hdr: Bool

    var body: some View {
        Canvas { ctx, size in
            func label(_ text: String, _ p: CGPoint, _ anchor: UnitPoint = .center) {
                ctx.draw(Text(text).font(.system(size: 8.5)).foregroundColor(.white.opacity(0.55)), at: p, anchor: anchor)
            }
            var lines = Path()
            if round {
                let middle = CGPoint(x: size.width / 2, y: size.height / 2)
                lines.addEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5))
                lines.move(to: CGPoint(x: middle.x, y: 0)); lines.addLine(to: CGPoint(x: middle.x, y: size.height))
                lines.move(to: CGPoint(x: 0, y: middle.y)); lines.addLine(to: CGPoint(x: size.width, y: middle.y))
                // Skin tones: 123° round from the right.
                lines.move(to: middle); lines.addLine(to: CGPoint(x: middle.x * (1 - 0.545), y: middle.y * (1 - 0.839)))
                // Where each colour falls at 75%.
                for (name, r, g, b) in [("R", 191, 0, 0), ("M", 191, 0, 191), ("B", 0, 0, 191), ("C", 0, 191, 191), ("G", 0, 191, 0), ("Y", 191, 191, 0)] {
                    let t = VideoScopes.target(r, g, b, hdr: hdr)
                    label(name, CGPoint(x: t.x * size.width, y: t.y * size.height))
                }
            } else {
                for i in 0...4 {
                    let y = 0.5 + CGFloat(i) * (size.height - 1) / 4
                    lines.move(to: CGPoint(x: 0, y: y)); lines.addLine(to: CGPoint(x: size.width, y: y))
                }
                label("100", CGPoint(x: 3, y: 2), .topLeading)
                label("0", CGPoint(x: 3, y: size.height - 2), .bottomLeading)
            }
            ctx.stroke(lines, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
        }
    }
}
