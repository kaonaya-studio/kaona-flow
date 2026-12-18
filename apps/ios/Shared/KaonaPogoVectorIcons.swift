import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

public enum KaonaPogoIconKind: String, Codable, Equatable, Sendable {
    case interaction
    case interactionGift
    case gift
    case shiny
    case lucky
    case xxl
    case xxs
    case shadow
    case purified
    case hundo
    case mega
    case dynamax
    case favorite
    case traded
    case pvp
    case candy
    case remoteTrade
    case friendLevel
}

#if canImport(SwiftUI)
/// Crisp, authentic Pokémon GO / PogoSphere vector icons rendered at native Retina resolution (`@3x`),
/// replacing generic Unicode emojis (`🟣`, `✨`, `🍀`, etc.) in `KaonaSpeechKeyboard` and `KaonaSpeechApp`.
public struct KaonaPogoVectorIconView: View {
    public let kind: KaonaPogoIconKind
    public var size: CGFloat = 15

    public init(kind: KaonaPogoIconKind, size: CGFloat = 15) {
        self.kind = kind
        self.size = size
    }

    public var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let minDim = min(w, h)

            switch kind {
            case .shadow:
                // Authentic Pokémon GO multi-tongue purple/violet Shadow Flame (#6D28D9 -> #B388FF -> #F5E8FF)
                let outer = Self.shadowFlameOuterPath(w: w, h: h)
                let glow = Self.shadowFlameOuterPath(w: w, h: h)
                ctx.fill(
                    glow,
                    with: .color(Color(red: 0.70, green: 0.53, blue: 1.0).opacity(0.24))
                )
                ctx.fill(
                    outer,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.78, green: 0.56, blue: 1.0), // #C78FFF top tip
                            Color(red: 0.58, green: 0.22, blue: 0.94), // #9438F0 mid violet
                            Color(red: 0.36, green: 0.11, blue: 0.72)  // #5C1CB8 deep base
                        ]),
                        startPoint: CGPoint(x: w * 0.52, y: h * 0.04),
                        endPoint: CGPoint(x: w * 0.50, y: h * 0.96)
                    )
                )
                let mid = Self.shadowFlameInnerPath(w: w, h: h, scale: 0.66, yOffset: h * 0.11)
                ctx.fill(
                    mid,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.90, green: 0.78, blue: 1.0),
                            Color(red: 0.70, green: 0.53, blue: 1.0) // #B388FF exact PogoSphere shadow hex
                        ]),
                        startPoint: CGPoint(x: w * 0.50, y: h * 0.24),
                        endPoint: CGPoint(x: w * 0.50, y: h * 0.92)
                    )
                )
                let core = Self.shadowFlameInnerPath(w: w, h: h, scale: 0.36, yOffset: h * 0.26)
                ctx.fill(core, with: .color(Color(red: 0.97, green: 0.93, blue: 1.0)))

            case .shiny:
                // Authentic Pokémon GO 3 four-pointed concave golden sparkles (#FFD700)
                let s1 = Self.fourPointStar(cx: w * 0.37, cy: h * 0.56, outerR: minDim * 0.37, innerR: minDim * 0.095)
                let s2 = Self.fourPointStar(cx: w * 0.76, cy: h * 0.26, outerR: minDim * 0.22, innerR: minDim * 0.060)
                let s3 = Self.fourPointStar(cx: w * 0.75, cy: h * 0.76, outerR: minDim * 0.15, innerR: minDim * 0.045)
                let grad = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [
                        Color(red: 1.0, green: 0.97, blue: 0.68),
                        Color(red: 1.0, green: 0.84, blue: 0.0),  // #FFD700
                        Color(red: 0.96, green: 0.62, blue: 0.04)
                    ]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: w, y: h)
                )
                ctx.fill(s1, with: grad)
                ctx.fill(s2, with: grad)
                ctx.fill(s3, with: grad)

            case .lucky:
                // Authentic Pokémon GO Lucky golden clover-aura emblem (#FFAA00 -> #FFE066)
                let auraRect = CGRect(x: w * 0.08, y: h * 0.08, width: w * 0.84, height: h * 0.84)
                ctx.fill(Path(ellipseIn: auraRect), with: .color(Color(red: 1.0, green: 0.67, blue: 0.0).opacity(0.22)))
                let clover = Self.luckyCloverPath(cx: w * 0.50, cy: h * 0.52, r: minDim * 0.38)
                ctx.fill(
                    clover,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 1.0, green: 0.93, blue: 0.45),
                            Color(red: 1.0, green: 0.67, blue: 0.0), // #FFAA00 exact PogoSphere lucky hex
                            Color(red: 0.92, green: 0.46, blue: 0.02)
                        ]),
                        startPoint: CGPoint(x: w * 0.2, y: h * 0.1),
                        endPoint: CGPoint(x: w * 0.8, y: h * 0.9)
                    )
                )
                let spark = Self.fourPointStar(cx: w * 0.50, cy: h * 0.52, outerR: minDim * 0.16, innerR: minDim * 0.045)
                ctx.fill(spark, with: .color(Color(red: 1.0, green: 0.99, blue: 0.88)))

            case .xxl:
                // Authentic Pokémon GO XXL electric-blue upward-expansion crest (#0099FF)
                let badge = RoundedRectangle(cornerRadius: minDim * 0.24, style: .continuous)
                    .path(in: CGRect(x: w * 0.08, y: h * 0.08, width: w * 0.84, height: h * 0.84))
                ctx.fill(badge, with: .color(Color(red: 0.0, green: 0.60, blue: 1.0).opacity(0.22)))
                ctx.stroke(badge, with: .color(Color(red: 0.0, green: 0.68, blue: 1.0)), lineWidth: max(1.1, minDim * 0.08))

                var chev = Path()
                chev.move(to: CGPoint(x: w * 0.27, y: h * 0.56))
                chev.addLine(to: CGPoint(x: w * 0.50, y: h * 0.30))
                chev.addLine(to: CGPoint(x: w * 0.73, y: h * 0.56))
                chev.move(to: CGPoint(x: w * 0.32, y: h * 0.76))
                chev.addLine(to: CGPoint(x: w * 0.50, y: h * 0.54))
                chev.addLine(to: CGPoint(x: w * 0.68, y: h * 0.76))
                ctx.stroke(
                    chev,
                    with: .color(Color(red: 0.32, green: 0.82, blue: 1.0)),
                    style: StrokeStyle(lineWidth: max(1.4, minDim * 0.105), lineCap: .round, lineJoin: .round)
                )
                let topSpark = Self.fourPointStar(cx: w * 0.77, cy: h * 0.23, outerR: minDim * 0.15, innerR: minDim * 0.045)
                ctx.fill(topSpark, with: .color(Color(red: 0.68, green: 0.93, blue: 1.0)))

            case .xxs:
                // Authentic Pokémon GO XXS ice-periwinkle inward-pinch compact crest (#A6C1EE)
                let badge = RoundedRectangle(cornerRadius: minDim * 0.24, style: .continuous)
                    .path(in: CGRect(x: w * 0.10, y: h * 0.10, width: w * 0.80, height: h * 0.80))
                ctx.fill(badge, with: .color(Color(red: 0.65, green: 0.76, blue: 0.93).opacity(0.20)))
                ctx.stroke(badge, with: .color(Color(red: 0.65, green: 0.76, blue: 0.93)), lineWidth: max(1.05, minDim * 0.075))

                var pinch = Path()
                // Top chevron pointing down
                pinch.move(to: CGPoint(x: w * 0.31, y: h * 0.25))
                pinch.addLine(to: CGPoint(x: w * 0.50, y: h * 0.42))
                pinch.addLine(to: CGPoint(x: w * 0.69, y: h * 0.25))
                // Bottom chevron pointing up
                pinch.move(to: CGPoint(x: w * 0.31, y: h * 0.75))
                pinch.addLine(to: CGPoint(x: w * 0.50, y: h * 0.58))
                pinch.addLine(to: CGPoint(x: w * 0.69, y: h * 0.75))
                ctx.stroke(
                    pinch,
                    with: .color(Color(red: 0.78, green: 0.85, blue: 0.99)),
                    style: StrokeStyle(lineWidth: max(1.3, minDim * 0.095), lineCap: .round, lineJoin: .round)
                )
                let dot = Path(ellipseIn: CGRect(x: w * 0.43, y: h * 0.43, width: w * 0.14, height: h * 0.14))
                ctx.fill(dot, with: .color(.white))

            case .purified:
                // Authentic Pokémon GO Purified 8-ray luminous cyan/white crystal burst (#00FFE5)
                let diag = Self.rotatedFourPointStar(cx: w * 0.50, cy: h * 0.50, outerR: minDim * 0.34, innerR: minDim * 0.08)
                ctx.fill(diag, with: .color(Color(red: 0.0, green: 1.0, blue: 0.90).opacity(0.72)))
                let main = Self.fourPointStar(cx: w * 0.50, cy: h * 0.50, outerR: minDim * 0.47, innerR: minDim * 0.11)
                ctx.fill(
                    main,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white,
                            Color(red: 0.0, green: 1.0, blue: 0.90), // #00FFE5 exact PogoSphere purified hex
                            Color(red: 0.06, green: 0.72, blue: 0.84)
                        ]),
                        startPoint: CGPoint(x: w * 0.2, y: h * 0.1),
                        endPoint: CGPoint(x: w * 0.8, y: h * 0.9)
                    )
                )
                let center = Path(ellipseIn: CGRect(x: w * 0.40, y: h * 0.40, width: w * 0.20, height: h * 0.20))
                ctx.fill(center, with: .color(.white))

            case .hundo:
                // Authentic Pokémon GO 4★ Red/Coral Appraisal Stamp (#FF6B6B)
                let sealRect = CGRect(x: w * 0.06, y: h * 0.06, width: w * 0.88, height: h * 0.88)
                ctx.fill(
                    Path(ellipseIn: sealRect),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 1.0, green: 0.48, blue: 0.52), // #FF7A85
                            Color(red: 0.94, green: 0.23, blue: 0.35)  // #F03A59
                        ]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: w, y: h)
                    )
                )
                let ringRect = sealRect.insetBy(dx: minDim * 0.09, dy: minDim * 0.09)
                ctx.stroke(Path(ellipseIn: ringRect), with: .color(.white.opacity(0.65)), lineWidth: max(0.85, minDim * 0.055))
                // 3 arched 5-point appraisal stars inside stamp
                let sLeft = Self.fivePointStar(cx: w * 0.30, cy: h * 0.56, outerR: minDim * 0.125, innerR: minDim * 0.055)
                let sTop = Self.fivePointStar(cx: w * 0.50, cy: h * 0.39, outerR: minDim * 0.145, innerR: minDim * 0.062)
                let sRight = Self.fivePointStar(cx: w * 0.70, cy: h * 0.56, outerR: minDim * 0.125, innerR: minDim * 0.055)
                ctx.fill(sLeft, with: .color(.white))
                ctx.fill(sTop, with: .color(.white))
                ctx.fill(sRight, with: .color(.white))

            case .interaction:
                // Authentic Pokémon GO Friendship Heart + radiating interaction arcs (#00D2FF)
                let heart = Self.heartPath(cx: w * 0.50, cy: h * 0.54, size: minDim * 0.54)
                ctx.fill(
                    heart,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.36, green: 0.88, blue: 1.0),
                            Color(red: 0.02, green: 0.64, blue: 0.96)
                        ]),
                        startPoint: CGPoint(x: w * 0.5, y: h * 0.2),
                        endPoint: CGPoint(x: w * 0.5, y: h * 0.85)
                    )
                )
                var arcs = Path()
                arcs.addArc(center: CGPoint(x: w * 0.50, y: h * 0.50), radius: minDim * 0.44, startAngle: .degrees(-150), endAngle: .degrees(-108), clockwise: false)
                arcs.addArc(center: CGPoint(x: w * 0.50, y: h * 0.50), radius: minDim * 0.44, startAngle: .degrees(-72), endAngle: .degrees(-30), clockwise: false)
                ctx.stroke(
                    arcs,
                    with: .color(Color(red: 0.56, green: 0.94, blue: 1.0)),
                    style: StrokeStyle(lineWidth: max(1.2, minDim * 0.085), lineCap: .round)
                )

            case .gift:
                // Authentic Pokémon GO PokéStop Gift (magenta/pink box + golden yellow ribbon & bow)
                var box = Path()
                box.move(to: CGPoint(x: w * 0.18, y: h * 0.42))
                box.addLine(to: CGPoint(x: w * 0.82, y: h * 0.42))
                box.addLine(to: CGPoint(x: w * 0.76, y: h * 0.88))
                box.addLine(to: CGPoint(x: w * 0.24, y: h * 0.88))
                box.closeSubpath()
                ctx.fill(
                    box,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 1.0, green: 0.26, blue: 0.62),
                            Color(red: 0.84, green: 0.12, blue: 0.48)
                        ]),
                        startPoint: CGPoint(x: 0, y: h * 0.4),
                        endPoint: CGPoint(x: 0, y: h * 0.9)
                    )
                )
                let lid = RoundedRectangle(cornerRadius: minDim * 0.07, style: .continuous)
                    .path(in: CGRect(x: w * 0.13, y: h * 0.31, width: w * 0.74, height: h * 0.15))
                ctx.fill(lid, with: .color(Color(red: 1.0, green: 0.36, blue: 0.68)))

                let gold = Color(red: 1.0, green: 0.84, blue: 0.08)
                let vRibbon = Path(CGRect(x: w * 0.43, y: h * 0.31, width: w * 0.14, height: h * 0.57))
                ctx.fill(vRibbon, with: .color(gold))

                var bow = Path()
                bow.move(to: CGPoint(x: w * 0.50, y: h * 0.32))
                bow.addQuadCurve(to: CGPoint(x: w * 0.26, y: h * 0.18), control: CGPoint(x: w * 0.28, y: h * 0.34))
                bow.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.32), control: CGPoint(x: w * 0.38, y: h * 0.08))
                bow.move(to: CGPoint(x: w * 0.50, y: h * 0.32))
                bow.addQuadCurve(to: CGPoint(x: w * 0.74, y: h * 0.18), control: CGPoint(x: w * 0.72, y: h * 0.34))
                bow.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.32), control: CGPoint(x: w * 0.62, y: h * 0.08))
                ctx.stroke(bow, with: .color(gold), style: StrokeStyle(lineWidth: max(1.3, minDim * 0.095), lineCap: .round, lineJoin: .round))

            case .mega:
                // Mega Evolution double-helix DNA emblem
                let circle = Path(ellipseIn: CGRect(x: w * 0.08, y: h * 0.08, width: w * 0.84, height: h * 0.84))
                ctx.fill(circle, with: .color(Color(red: 0.94, green: 0.38, blue: 0.72).opacity(0.20)))
                var sA = Path()
                sA.move(to: CGPoint(x: w * 0.30, y: h * 0.18))
                sA.addCurve(to: CGPoint(x: w * 0.70, y: h * 0.82), control1: CGPoint(x: w * 0.78, y: h * 0.34), control2: CGPoint(x: w * 0.22, y: h * 0.66))
                var sB = Path()
                sB.move(to: CGPoint(x: w * 0.70, y: h * 0.18))
                sB.addCurve(to: CGPoint(x: w * 0.30, y: h * 0.82), control1: CGPoint(x: w * 0.22, y: h * 0.34), control2: CGPoint(x: w * 0.78, y: h * 0.66))
                ctx.stroke(sA, with: .color(Color(red: 0.96, green: 0.45, blue: 0.74)), style: StrokeStyle(lineWidth: max(1.4, minDim * 0.10), lineCap: .round))
                ctx.stroke(sB, with: .color(Color(red: 0.24, green: 0.84, blue: 0.98)), style: StrokeStyle(lineWidth: max(1.4, minDim * 0.10), lineCap: .round))

            case .dynamax:
                // Dynamax / Gigantamax crimson X-energy swirl
                var xPath = Path()
                xPath.move(to: CGPoint(x: w * 0.20, y: h * 0.22))
                xPath.addQuadCurve(to: CGPoint(x: w * 0.80, y: h * 0.78), control: CGPoint(x: w * 0.50, y: h * 0.50))
                xPath.move(to: CGPoint(x: w * 0.80, y: h * 0.22))
                xPath.addQuadCurve(to: CGPoint(x: w * 0.20, y: h * 0.78), control: CGPoint(x: w * 0.50, y: h * 0.50))
                ctx.stroke(
                    xPath,
                    with: .linearGradient(
                        Gradient(colors: [Color(red: 1.0, green: 0.24, blue: 0.52), Color(red: 0.88, green: 0.12, blue: 0.28)]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: w, y: h)
                    ),
                    style: StrokeStyle(lineWidth: max(1.8, minDim * 0.14), lineCap: .round)
                )
                let core = Self.fourPointStar(cx: w * 0.50, cy: h * 0.50, outerR: minDim * 0.22, innerR: minDim * 0.07)
                ctx.fill(core, with: .color(Color(red: 1.0, green: 0.82, blue: 0.90)))

            case .favorite:
                let star = Self.fivePointStar(cx: w * 0.50, cy: h * 0.50, outerR: minDim * 0.44, innerR: minDim * 0.19)
                ctx.fill(star, with: .color(Color(red: 1.0, green: 0.78, blue: 0.14)))

            case .traded:
                var arr = Path()
                arr.move(to: CGPoint(x: w * 0.20, y: h * 0.36))
                arr.addLine(to: CGPoint(x: w * 0.78, y: h * 0.36))
                arr.addLine(to: CGPoint(x: w * 0.62, y: h * 0.20))
                arr.move(to: CGPoint(x: w * 0.80, y: h * 0.64))
                arr.addLine(to: CGPoint(x: w * 0.22, y: h * 0.64))
                arr.addLine(to: CGPoint(x: w * 0.38, y: h * 0.80))
                ctx.stroke(
                    arr,
                    with: .color(Color(red: 0.22, green: 0.88, blue: 0.68)),
                    style: StrokeStyle(lineWidth: max(1.4, minDim * 0.105), lineCap: .round, lineJoin: .round)
                )

            case .pvp:
                var shield = Path()
                shield.move(to: CGPoint(x: w * 0.50, y: h * 0.10))
                shield.addLine(to: CGPoint(x: w * 0.84, y: h * 0.24))
                shield.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.90), control: CGPoint(x: w * 0.82, y: h * 0.70))
                shield.addQuadCurve(to: CGPoint(x: w * 0.16, y: h * 0.24), control: CGPoint(x: w * 0.18, y: h * 0.70))
                shield.closeSubpath()
                ctx.fill(shield, with: .color(Color(red: 0.58, green: 0.38, blue: 0.98)))
                var bolt = Path()
                bolt.move(to: CGPoint(x: w * 0.54, y: h * 0.26))
                bolt.addLine(to: CGPoint(x: w * 0.38, y: h * 0.52))
                bolt.addLine(to: CGPoint(x: w * 0.53, y: h * 0.52))
                bolt.addLine(to: CGPoint(x: w * 0.46, y: h * 0.74))
                ctx.stroke(bolt, with: .color(.white), style: StrokeStyle(lineWidth: max(1.2, minDim * 0.085), lineCap: .round, lineJoin: .round))

            case .candy:
                let orb = Path(ellipseIn: CGRect(x: w * 0.14, y: h * 0.14, width: w * 0.72, height: h * 0.72))
                ctx.fill(
                    orb,
                    with: .linearGradient(
                        Gradient(colors: [Color(red: 0.42, green: 0.82, blue: 1.0), Color(red: 0.68, green: 0.46, blue: 0.98)]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: w, y: h)
                    )
                )
                var stripe = Path()
                stripe.move(to: CGPoint(x: w * 0.24, y: h * 0.62))
                stripe.addQuadCurve(to: CGPoint(x: w * 0.76, y: h * 0.38), control: CGPoint(x: w * 0.50, y: h * 0.30))
                ctx.stroke(stripe, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: max(1.2, minDim * 0.09), lineCap: .round))

            case .interactionGift:
                // Combined `interaction&cadeau` emblem: Cyan Friendship Heart (top-left) + PokéStop Gift Box (bottom-right)
                let heart = Self.heartPath(cx: w * 0.31, cy: h * 0.36, size: minDim * 0.44)
                ctx.fill(
                    heart,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.38, green: 0.90, blue: 1.0),
                            Color(red: 0.02, green: 0.64, blue: 0.96)
                        ]),
                        startPoint: CGPoint(x: w * 0.31, y: h * 0.12),
                        endPoint: CGPoint(x: w * 0.31, y: h * 0.60)
                    )
                )
                var miniBox = Path()
                miniBox.move(to: CGPoint(x: w * 0.44, y: h * 0.50))
                miniBox.addLine(to: CGPoint(x: w * 0.92, y: h * 0.50))
                miniBox.addLine(to: CGPoint(x: w * 0.88, y: h * 0.90))
                miniBox.addLine(to: CGPoint(x: w * 0.48, y: h * 0.90))
                miniBox.closeSubpath()
                ctx.fill(miniBox, with: .color(Color(red: 0.96, green: 0.20, blue: 0.58)))
                let miniLid = RoundedRectangle(cornerRadius: minDim * 0.06, style: .continuous)
                    .path(in: CGRect(x: w * 0.41, y: h * 0.40, width: w * 0.54, height: h * 0.12))
                ctx.fill(miniLid, with: .color(Color(red: 1.0, green: 0.38, blue: 0.70)))
                let miniRibbon = Path(CGRect(x: w * 0.63, y: h * 0.40, width: w * 0.10, height: h * 0.50))
                ctx.fill(miniRibbon, with: .color(Color(red: 1.0, green: 0.84, blue: 0.08)))

            case .remoteTrade:
                // Authentic Remote Trade emblem: Cyan globe + golden/emerald bidirectional trade arrows
                let globe = Path(ellipseIn: CGRect(x: w * 0.12, y: h * 0.12, width: w * 0.76, height: h * 0.76))
                ctx.fill(globe, with: .color(Color(red: 0.14, green: 0.74, blue: 0.96).opacity(0.18)))
                ctx.stroke(globe, with: .color(Color(red: 0.32, green: 0.86, blue: 1.0)), lineWidth: max(1.15, minDim * 0.08))
                var tradeArr = Path()
                tradeArr.move(to: CGPoint(x: w * 0.25, y: h * 0.40))
                tradeArr.addLine(to: CGPoint(x: w * 0.75, y: h * 0.40))
                tradeArr.addLine(to: CGPoint(x: w * 0.61, y: h * 0.26))
                tradeArr.move(to: CGPoint(x: w * 0.75, y: h * 0.60))
                tradeArr.addLine(to: CGPoint(x: w * 0.25, y: h * 0.60))
                tradeArr.addLine(to: CGPoint(x: w * 0.39, y: h * 0.74))
                ctx.stroke(
                    tradeArr,
                    with: .color(Color(red: 0.42, green: 0.98, blue: 0.78)),
                    style: StrokeStyle(lineWidth: max(1.3, minDim * 0.095), lineCap: .round, lineJoin: .round)
                )

            case .friendLevel:
                let h1 = Self.heartPath(cx: w * 0.36, cy: h * 0.56, size: minDim * 0.42)
                let h2 = Self.heartPath(cx: w * 0.66, cy: h * 0.46, size: minDim * 0.48)
                ctx.fill(h1, with: .color(Color(red: 1.0, green: 0.56, blue: 0.24).opacity(0.85)))
                ctx.fill(h2, with: .color(Color(red: 1.0, green: 0.36, blue: 0.48)))
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }

    // MARK: - Vector Geometry Helpers

    private static func shadowFlameOuterPath(w: CGFloat, h: CGFloat) -> Path {
        var p = Path()
        // Bottom center base of the Shadow Flame
        p.move(to: CGPoint(x: w * 0.50, y: h * 0.94))
        // Left rounded belly up to left flickering tongue
        p.addCurve(
            to: CGPoint(x: w * 0.22, y: h * 0.34),
            control1: CGPoint(x: w * 0.12, y: h * 0.88),
            control2: CGPoint(x: w * 0.10, y: h * 0.54)
        )
        // Left tongue cleft
        p.addQuadCurve(
            to: CGPoint(x: w * 0.35, y: h * 0.48),
            control: CGPoint(x: w * 0.30, y: h * 0.38)
        )
        // Tall S-curved central Shadow Flame peak
        p.addCurve(
            to: CGPoint(x: w * 0.55, y: h * 0.05),
            control1: CGPoint(x: w * 0.34, y: h * 0.26),
            control2: CGPoint(x: w * 0.48, y: h * 0.14)
        )
        // Sweep down from peak into right cleft
        p.addCurve(
            to: CGPoint(x: w * 0.66, y: h * 0.46),
            control1: CGPoint(x: w * 0.64, y: h * 0.18),
            control2: CGPoint(x: w * 0.58, y: h * 0.35)
        )
        // Right flickering tongue tip
        p.addQuadCurve(
            to: CGPoint(x: w * 0.81, y: h * 0.29),
            control: CGPoint(x: w * 0.72, y: h * 0.34)
        )
        // Right belly sweeping back to base
        p.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.94),
            control1: CGPoint(x: w * 0.91, y: h * 0.55),
            control2: CGPoint(x: w * 0.86, y: h * 0.88)
        )
        p.closeSubpath()
        return p
    }

    private static func shadowFlameInnerPath(w: CGFloat, h: CGFloat, scale: CGFloat, yOffset: CGFloat) -> Path {
        let base = shadowFlameOuterPath(w: w, h: h)
        var t = CGAffineTransform.identity
        t = t.translatedBy(x: w * (1.0 - scale) * 0.5, y: yOffset)
        t = t.scaledBy(x: scale, y: scale)
        return base.applying(t)
    }

    private static func fourPointStar(cx: CGFloat, cy: CGFloat, outerR: CGFloat, innerR: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: cx, y: cy - outerR))
        p.addQuadCurve(to: CGPoint(x: cx + outerR, y: cy), control: CGPoint(x: cx + innerR, y: cy - innerR))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy + outerR), control: CGPoint(x: cx + innerR, y: cy + innerR))
        p.addQuadCurve(to: CGPoint(x: cx - outerR, y: cy), control: CGPoint(x: cx - innerR, y: cy + innerR))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy - outerR), control: CGPoint(x: cx - innerR, y: cy - innerR))
        p.closeSubpath()
        return p
    }

    private static func rotatedFourPointStar(cx: CGFloat, cy: CGFloat, outerR: CGFloat, innerR: CGFloat) -> Path {
        let base = fourPointStar(cx: 0, cy: 0, outerR: outerR, innerR: innerR)
        var t = CGAffineTransform.identity
        t = t.translatedBy(x: cx, y: cy)
        t = t.rotated(by: .pi / 4.0)
        return base.applying(t)
    }

    private static func fivePointStar(cx: CGFloat, cy: CGFloat, outerR: CGFloat, innerR: CGFloat) -> Path {
        var p = Path()
        for i in 0..<10 {
            let angle = (Double(i) * .pi / 5.0) - (.pi / 2.0)
            let r = (i % 2 == 0) ? outerR : innerR
            let pt = CGPoint(x: cx + CGFloat(cos(angle)) * r, y: cy + CGFloat(sin(angle)) * r)
            if i == 0 {
                p.move(to: pt)
            } else {
                p.addLine(to: pt)
            }
        }
        p.closeSubpath()
        return p
    }

    private static func luckyCloverPath(cx: CGFloat, cy: CGFloat, r: CGFloat) -> Path {
        var p = Path()
        let offsets: [(CGFloat, CGFloat)] = [(0, -0.48), (0.48, 0), (0, 0.48), (-0.48, 0)]
        for (dx, dy) in offsets {
            let lobeR = r * 0.48
            p.addEllipse(in: CGRect(x: cx + dx * r - lobeR, y: cy + dy * r - lobeR, width: lobeR * 2, height: lobeR * 2))
        }
        return p
    }

    private static func heartPath(cx: CGFloat, cy: CGFloat, size: CGFloat) -> Path {
        let s = size
        var p = Path()
        p.move(to: CGPoint(x: cx, y: cy + s * 0.46))
        p.addCurve(
            to: CGPoint(x: cx - s * 0.52, y: cy - s * 0.14),
            control1: CGPoint(x: cx - s * 0.18, y: cy + s * 0.30),
            control2: CGPoint(x: cx - s * 0.52, y: cy + s * 0.12)
        )
        p.addArc(
            center: CGPoint(x: cx - s * 0.26, y: cy - s * 0.18),
            radius: s * 0.26,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addArc(
            center: CGPoint(x: cx + s * 0.26, y: cy - s * 0.18),
            radius: s * 0.26,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addCurve(
            to: CGPoint(x: cx, y: cy + s * 0.46),
            control1: CGPoint(x: cx + s * 0.52, y: cy + s * 0.12),
            control2: CGPoint(x: cx + s * 0.18, y: cy + s * 0.30)
        )
        p.closeSubpath()
        return p
    }
}
#endif
