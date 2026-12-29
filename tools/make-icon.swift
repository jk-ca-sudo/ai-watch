#!/usr/bin/env swift
// Generates the AI Watch macOS app icon (.iconset PNGs and optional light/dark preview sheet).
// Usage:
//   swift tools/make-icon.swift <output-folder>
//   swift tools/make-icon.swift <output-folder> --preview <preview.png>

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AppKit

// MARK: - Color & Geometry Helpers

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

private func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r, g, b, a])!
}

private func rad(_ degrees: CGFloat) -> CGFloat {
    degrees * .pi / 180.0
}

/// CoreGraphics shadow offsets and blur radii are specified in default device space,
/// not scaled by the CTM. Multiply by `scale` so shadows scale identically at every icon size.
private func setScaledShadow(
    _ ctx: CGContext,
    offset: CGSize,
    blur: CGFloat,
    color: CGColor,
    scale: CGFloat
) {
    ctx.setShadow(
        offset: CGSize(width: offset.width * scale, height: offset.height * scale),
        blur: blur * scale,
        color: color
    )
}

/// Exact macOS continuous-curvature squircle path normalized to Apple's 824x824 icon plate.
private func makeMacOSSquircle(in rect: CGRect) -> CGPath {
    let sx = rect.width / 824.0
    let sy = rect.height / 824.0
    let ox = rect.origin.x
    let oy = rect.origin.y
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: ox + x * sx, y: oy + y * sy)
    }

    let p = CGMutablePath()
    p.move(to: pt(824.0, 412.0))
    p.addLine(to: pt(824.0, 540.5855189085007))
    p.addCurve(
        to: pt(810.1114263147116, 706.921015059948),
        control1: pt(824.0, 622.1939522743226),
        control2: pt(824.0, 662.9973401546479)
    )
    p.addCurve(
        to: pt(706.921015059948, 810.1114263147116),
        control1: pt(792.6562747508287, 754.8784279465675),
        control2: pt(754.8784279465675, 792.6562747508287)
    )
    p.addCurve(
        to: pt(540.5855189085007, 824.0),
        control1: pt(662.9973401546479, 824.0),
        control2: pt(622.1939522743226, 824.0)
    )
    p.addLine(to: pt(283.41448109149934, 824.0))
    p.addCurve(
        to: pt(117.07898494005204, 810.1114263147116),
        control1: pt(201.8060477256775, 824.0),
        control2: pt(161.00265984535218, 824.0)
    )
    p.addCurve(
        to: pt(13.88857368528843, 706.921015059948),
        control1: pt(69.12157205343247, 792.6562747508287),
        control2: pt(31.343725249171257, 754.8784279465675)
    )
    p.addCurve(
        to: pt(0.0, 540.5855189085007),
        control1: pt(0.0, 662.9973401546479),
        control2: pt(0.0, 622.1939522743226)
    )
    p.addLine(to: pt(0.0, 283.41448109149934))
    p.addCurve(
        to: pt(13.88857368528843, 117.07898494005204),
        control1: pt(0.0, 201.8060477256775),
        control2: pt(0.0, 161.00265984535218)
    )
    p.addCurve(
        to: pt(117.07898494005204, 13.88857368528843),
        control1: pt(31.343725249171257, 69.12157205343247),
        control2: pt(69.12157205343247, 31.343725249171257)
    )
    p.addCurve(
        to: pt(283.41448109149934, 0.0),
        control1: pt(161.00265984535218, 0.0),
        control2: pt(201.8060477256775, 0.0)
    )
    p.addLine(to: pt(540.5855189085007, 0.0))
    p.addCurve(
        to: pt(706.921015059948, 13.88857368528843),
        control1: pt(622.1939522743226, 0.0),
        control2: pt(662.9973401546479, 0.0)
    )
    p.addCurve(
        to: pt(810.1114263147116, 117.07898494005204),
        control1: pt(754.8784279465675, 31.343725249171257),
        control2: pt(792.6562747508287, 69.12157205343247)
    )
    p.addCurve(
        to: pt(824.0, 283.41448109149934),
        control1: pt(824.0, 161.00265984535218),
        control2: pt(824.0, 201.8060477256775)
    )
    p.closeSubpath()
    return p
}

/// Calibrated arc band sweeping clockwise from startDeg to endDeg, with optional rounded caps
/// on the outer ends and sharp radial cuts at the zone split.
private func makeGaugeSegmentPath(
    center: CGPoint,
    radius: CGFloat,
    thickness: CGFloat,
    startDeg: CGFloat,
    endDeg: CGFloat,
    roundStart: Bool,
    roundEnd: Bool
) -> CGPath {
    let rOut = radius + thickness * 0.5
    let rIn = radius - thickness * 0.5
    let capR = thickness * 0.5
    let aStart = rad(startDeg)
    let aEnd = rad(endDeg)

    let p = CGMutablePath()
    if roundStart {
        let capCenter = CGPoint(x: center.x + cos(aStart) * radius, y: center.y + sin(aStart) * radius)
        p.addArc(center: capCenter, radius: capR, startAngle: aStart + .pi, endAngle: aStart, clockwise: true)
    } else {
        p.move(to: CGPoint(x: center.x + cos(aStart) * rOut, y: center.y + sin(aStart) * rOut))
    }

    p.addArc(center: center, radius: rOut, startAngle: aStart, endAngle: aEnd, clockwise: true)

    if roundEnd {
        let capCenter = CGPoint(x: center.x + cos(aEnd) * radius, y: center.y + sin(aEnd) * radius)
        p.addArc(center: capCenter, radius: capR, startAngle: aEnd, endAngle: aEnd + .pi, clockwise: true)
    } else {
        p.addLine(to: CGPoint(x: center.x + cos(aEnd) * rIn, y: center.y + sin(aEnd) * rIn))
    }

    p.addArc(center: center, radius: rIn, startAngle: aEnd, endAngle: aStart, clockwise: false)
    p.closeSubpath()
    return p
}

/// Geometric 4-point compass-spark path (astroid-style star).
private func makeSparkPath(center: CGPoint, radius: CGFloat, pinch: CGFloat = 0.21) -> CGPath {
    let p = CGMutablePath()
    let r = radius
    let k = radius * pinch
    p.move(to: CGPoint(x: center.x, y: center.y + r))
    p.addQuadCurve(to: CGPoint(x: center.x + r, y: center.y),
                   control: CGPoint(x: center.x + k, y: center.y + k))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - r),
                   control: CGPoint(x: center.x + k, y: center.y - k))
    p.addQuadCurve(to: CGPoint(x: center.x - r, y: center.y),
                   control: CGPoint(x: center.x - k, y: center.y - k))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + r),
                   control: CGPoint(x: center.x - k, y: center.y + k))
    p.closeSubpath()
    return p
}

// MARK: - AI Watch Icon Renderer (1024x1024 logical coordinate space, origin bottom-left)

private func drawAIWatchIcon(in ctx: CGContext, pixelSize: Int) {
    let plateRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = makeMacOSSquircle(in: plateRect)
    let scale = CGFloat(pixelSize) / 1024.0

    let isMicro = pixelSize <= 16
    let isSmall = pixelSize <= 32
    let isMedium = pixelSize <= 64

    // 1. Soft macOS drop shadow contained strictly within the 100 px transparent margin
    if isMicro {
        ctx.saveGState()
        setScaledShadow(ctx, offset: CGSize(width: 0, height: -18), blur: 22, color: rgba(0, 0, 0, 0.34), scale: scale)
        ctx.addPath(squircle)
        ctx.setFillColor(rgba(0.05, 0.07, 0.12, 1.0))
        ctx.fillPath()
        ctx.restoreGState()
    } else {
        // Two-stage ambient + contact shadow for natural macOS elevation without clipping canvas edge
        ctx.saveGState()
        setScaledShadow(ctx, offset: CGSize(width: 0, height: -22), blur: 28, color: rgba(0, 0, 0, 0.30), scale: scale)
        ctx.addPath(squircle)
        ctx.setFillColor(rgba(0.05, 0.07, 0.12, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        setScaledShadow(ctx, offset: CGSize(width: 0, height: -7), blur: 11, color: rgba(0, 0, 0, 0.36), scale: scale)
        ctx.addPath(squircle)
        ctx.setFillColor(rgba(0.05, 0.07, 0.12, 1.0))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 2. Dark obsidian-navy instrument plate
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: sRGB,
        colors: [
            rgba(0.118, 0.162, 0.258, 1.0), // upper slate-navy
            rgba(0.058, 0.085, 0.150, 1.0), // mid deep navy
            rgba(0.032, 0.046, 0.088, 1.0)  // lower obsidian navy
        ] as CFArray,
        locations: [0.0, 0.50, 1.0]
    )!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Subtle cool upper light falloff
    let topSheen = CGGradient(
        colorsSpace: sRGB,
        colors: [rgba(0.28, 0.58, 1.0, 0.12), rgba(0.28, 0.58, 1.0, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        topSheen,
        startCenter: CGPoint(x: 512, y: 840), startRadius: 0,
        endCenter: CGPoint(x: 512, y: 760), endRadius: 540,
        options: [.drawsBeforeStartLocation]
    )

    // Subtle warm load reflection on the right side (64 px and up)
    if !isSmall {
        let warmGlow = CGGradient(
            colorsSpace: sRGB,
            colors: [rgba(1.0, 0.48, 0.14, 0.075), rgba(1.0, 0.48, 0.14, 0.0)] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawRadialGradient(
            warmGlow,
            startCenter: CGPoint(x: 735, y: 520), startRadius: 0,
            endCenter: CGPoint(x: 735, y: 520), endRadius: 270,
            options: [.drawsBeforeStartLocation]
        )
    }

    // Dial center: slightly lower at 16 px where the 6-o'clock spark is omitted for cleaner balance
    let center = CGPoint(x: 512, y: isMicro ? 496 : 514)

    // Recessed circular instrument well (64 px and up)
    if !isSmall {
        let wellR: CGFloat = 344.0
        let wellRect = CGRect(x: center.x - wellR, y: center.y - wellR, width: wellR * 2, height: wellR * 2)
        ctx.saveGState()
        ctx.addEllipse(in: wellRect)
        ctx.clip()
        let wellGrad = CGGradient(
            colorsSpace: sRGB,
            colors: [
                rgba(0.024, 0.036, 0.072, 0.62),
                rgba(0.048, 0.070, 0.130, 0.26)
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(
            wellGrad,
            start: CGPoint(x: 512, y: center.y + wellR),
            end: CGPoint(x: 512, y: center.y - wellR),
            options: []
        )
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addEllipse(in: wellRect)
        ctx.setLineWidth(isMedium ? 5.0 : 3.0)
        ctx.setStrokeColor(rgba(0.62, 0.80, 1.0, 0.10))
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Subtle specular rim bevel inside plate boundary for crisp edge definition on dark desktops
    ctx.saveGState()
    let rimInset: CGFloat = isMicro ? 18.0 : (isSmall ? 12.0 : 3.5)
    let rimPath = makeMacOSSquircle(in: plateRect.insetBy(dx: rimInset, dy: rimInset))
    ctx.addPath(rimPath)
    ctx.setLineWidth(isMicro ? 32.0 : (isSmall ? 22.0 : 6.0))
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimGrad = CGGradient(
        colorsSpace: sRGB,
        colors: [
            rgba(0.75, 0.88, 1.0, isSmall ? 0.28 : 0.28),
            rgba(0.55, 0.75, 1.0, isSmall ? 0.20 : 0.14),
            rgba(0.35, 0.55, 0.85, isSmall ? 0.15 : 0.09)
        ] as CFArray,
        locations: [0.0, 0.45, 1.0]
    )!
    ctx.drawLinearGradient(rimGrad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    ctx.restoreGState() // End plate clip

    // 3. Dual-Zone Calibrated Power Arc
    // Sweeps 268 deg clockwise from 224 deg (7:30) through 90 deg (12:00) to -44 deg (4:30).
    // Split at exact 2/3 point (45.333 deg): electric blue (power in / nominal) -> warm orange (load).
    let startDeg: CGFloat = 224.0
    let endDeg: CGFloat = -44.0
    let splitCenterDeg: CGFloat = startDeg + (endDeg - startDeg) * (2.0 / 3.0) // 45.333...
    let splitHalfGap: CGFloat = isMicro ? 5.5 : (isSmall ? 4.0 : 2.6)

    let radius: CGFloat = isMicro ? 278.0 : (isSmall ? 274.0 : 276.0)
    let arcThickness: CGFloat = isMicro ? 110.0 : (isSmall ? 86.0 : 60.0)

    // Subtle dark groove beneath the illuminated scale (64 px and up)
    if !isSmall {
        let trackPath = makeGaugeSegmentPath(
            center: center, radius: radius, thickness: arcThickness + 12.0,
            startDeg: startDeg, endDeg: endDeg, roundStart: true, roundEnd: true
        )
        ctx.saveGState()
        ctx.addPath(trackPath)
        ctx.setFillColor(rgba(0.015, 0.024, 0.050, 0.56))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Electric Blue segment (power in / nominal draw)
    let blueSeg = makeGaugeSegmentPath(
        center: center, radius: radius, thickness: arcThickness,
        startDeg: startDeg, endDeg: splitCenterDeg + splitHalfGap,
        roundStart: true, roundEnd: false
    )
    ctx.saveGState()
    setScaledShadow(ctx, offset: .zero, blur: isSmall ? 18 : 34, color: rgba(0.14, 0.60, 1.0, 0.34), scale: scale)
    ctx.addPath(blueSeg)
    ctx.setFillColor(rgba(0.16, 0.62, 1.0, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(blueSeg)
    ctx.clip()
    let blueGrad = CGGradient(
        colorsSpace: sRGB,
        colors: [
            rgba(0.10, 0.44, 0.96, 1.0), // deep electric blue at 7:30
            rgba(0.18, 0.69, 1.00, 1.0), // luminous blue across upper-left
            rgba(0.32, 0.85, 1.00, 1.0)  // crisp cyan-blue approaching threshold
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(blueGrad, start: CGPoint(x: 230, y: 290), end: CGPoint(x: 690, y: 780), options: [])
    ctx.restoreGState()

    // Warm Amber-Orange segment (heavy AI load / peak wattage)
    let orangeSeg = makeGaugeSegmentPath(
        center: center, radius: radius, thickness: arcThickness,
        startDeg: splitCenterDeg - splitHalfGap, endDeg: endDeg,
        roundStart: false, roundEnd: true
    )
    ctx.saveGState()
    setScaledShadow(ctx, offset: .zero, blur: isSmall ? 18 : 36, color: rgba(1.0, 0.46, 0.10, 0.42), scale: scale)
    ctx.addPath(orangeSeg)
    ctx.setFillColor(rgba(1.0, 0.52, 0.14, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(orangeSeg)
    ctx.clip()
    let orangeGrad = CGGradient(
        colorsSpace: sRGB,
        colors: [
            rgba(1.00, 0.69, 0.16, 1.0), // warm amber at threshold
            rgba(1.00, 0.47, 0.11, 1.0), // vivid signal orange mid-zone
            rgba(0.95, 0.32, 0.09, 1.0)  // deep load orange at 4:30 cap
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(orangeGrad, start: CGPoint(x: 700, y: 710), end: CGPoint(x: 760, y: 280), options: [])
    ctx.restoreGState()

    // 4. Calibrated Inner Graduation Ticks (64 px and up; dropped at 16 & 32 px for legibility)
    if !isSmall {
        ctx.saveGState()
        let tickCount = 13 // 12 equal intervals: i=0 (7:30), i=6 (12:00), i=8 (exact 2/3 split), i=12 (4:30)
        let rOuter = radius - arcThickness * 0.5 - 20.0
        for i in 0..<tickCount {
            let t = CGFloat(i) / CGFloat(tickCount - 1)
            let deg = startDeg + t * (endDeg - startDeg)
            let a = rad(deg)
            let isMajor = (i % 2 == 0)
            let isThreshold = (i == 8)
            let len: CGFloat = isMajor ? 26.0 : 14.0
            let rInner = rOuter - len

            let p1 = CGPoint(x: center.x + cos(a) * rInner, y: center.y + sin(a) * rInner)
            let p2 = CGPoint(x: center.x + cos(a) * rOuter, y: center.y + sin(a) * rOuter)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.setLineWidth(isMajor ? (isMedium ? 9.0 : 6.5) : (isMedium ? 5.0 : 3.8))
            ctx.setLineCap(.round)

            if isThreshold {
                ctx.setStrokeColor(rgba(1.0, 0.78, 0.42, 0.85))
            } else if i > 8 {
                ctx.setStrokeColor(rgba(1.0, 0.62, 0.25, isMajor ? 0.68 : 0.34))
            } else {
                ctx.setStrokeColor(rgba(0.68, 0.86, 1.0, isMajor ? 0.55 : 0.26))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    // 5. Machined Two-Facet Instrument Needle (pointing into active load zone at 30 deg)
    let needleDeg: CGFloat = 30.0
    let nRad = rad(needleDeg)
    let dx = cos(nRad)
    let dy = sin(nRad)
    let px = -dy
    let py = dx

    let nLen: CGFloat = isMicro ? 210.0 : (isSmall ? 212.0 : 216.0)
    let tailLen: CGFloat = isMicro ? 56.0 : (isSmall ? 58.0 : 66.0)
    let baseHalfW: CGFloat = isMicro ? 42.0 : (isSmall ? 30.0 : 22.0)
    let tailHalfW: CGFloat = isMicro ? 24.0 : (isSmall ? 18.0 : 13.0)
    let tipHalfW: CGFloat = isMicro ? 16.0 : (isSmall ? 8.5 : 2.0)

    let tipCenter = CGPoint(x: center.x + dx * nLen, y: center.y + dy * nLen)
    let tipApex = CGPoint(x: center.x + dx * (nLen + tipHalfW * 0.9), y: center.y + dy * (nLen + tipHalfW * 0.9))
    let tailCenter = CGPoint(x: center.x - dx * tailLen, y: center.y - dy * tailLen)

    let fullNeedle = CGMutablePath()
    fullNeedle.move(to: CGPoint(x: tailCenter.x + px * tailHalfW, y: tailCenter.y + py * tailHalfW))
    fullNeedle.addLine(to: CGPoint(x: center.x + px * baseHalfW, y: center.y + py * baseHalfW))
    fullNeedle.addLine(to: CGPoint(x: tipCenter.x + px * tipHalfW, y: tipCenter.y + py * tipHalfW))
    fullNeedle.addLine(to: tipApex)
    fullNeedle.addLine(to: CGPoint(x: tipCenter.x - px * tipHalfW, y: tipCenter.y - py * tipHalfW))
    fullNeedle.addLine(to: CGPoint(x: center.x - px * baseHalfW, y: center.y - py * baseHalfW))
    fullNeedle.addLine(to: CGPoint(x: tailCenter.x - px * tailHalfW, y: tailCenter.y - py * tailHalfW))
    fullNeedle.closeSubpath()

    // Needle drop shadow
    ctx.saveGState()
    setScaledShadow(ctx, offset: CGSize(width: 0, height: -14), blur: isSmall ? 16 : 26, color: rgba(0, 0, 0, 0.56), scale: scale)
    ctx.addPath(fullNeedle)
    ctx.setFillColor(rgba(0.98, 0.99, 1.0, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Brushed horological two-facet bevel (64 px and up)
    if !isSmall {
        let topFacet = CGMutablePath()
        topFacet.move(to: tailCenter)
        topFacet.addLine(to: CGPoint(x: tailCenter.x + px * tailHalfW, y: tailCenter.y + py * tailHalfW))
        topFacet.addLine(to: CGPoint(x: center.x + px * baseHalfW, y: center.y + py * baseHalfW))
        topFacet.addLine(to: tipApex)
        topFacet.closeSubpath()
        ctx.saveGState()
        ctx.addPath(topFacet)
        ctx.setFillColor(rgba(0.995, 0.998, 1.0, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        let botFacet = CGMutablePath()
        botFacet.move(to: tailCenter)
        botFacet.addLine(to: tipApex)
        botFacet.addLine(to: CGPoint(x: center.x - px * baseHalfW, y: center.y - py * baseHalfW))
        botFacet.addLine(to: CGPoint(x: tailCenter.x - px * tailHalfW, y: tailCenter.y - py * tailHalfW))
        botFacet.closeSubpath()
        ctx.saveGState()
        ctx.addPath(botFacet)
        ctx.setFillColor(rgba(0.75, 0.84, 0.94, 1.0))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Machined center pivot cap
    let hubR: CGFloat = isMicro ? 60.0 : (isSmall ? 50.0 : 42.0)
    ctx.saveGState()
    setScaledShadow(ctx, offset: CGSize(width: 0, height: -8), blur: isSmall ? 12 : 18, color: rgba(0, 0, 0, 0.45), scale: scale)
    ctx.addEllipse(in: CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2))
    ctx.clip()
    let hubGrad = CGGradient(
        colorsSpace: sRGB,
        colors: [
            rgba(0.995, 0.998, 1.0, 1.0),
            rgba(isSmall ? 0.86 : 0.72, isSmall ? 0.92 : 0.81, isSmall ? 0.98 : 0.92, 1.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        hubGrad,
        start: CGPoint(x: center.x, y: center.y + hubR),
        end: CGPoint(x: center.x, y: center.y - hubR),
        options: []
    )
    ctx.restoreGState()

    // Recessed obsidian center jewel (omitted at 16 px so the hub reads solidly bright)
    if !isMicro {
        let jewelR = hubR * (isSmall ? 0.34 : 0.46)
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: center.x - jewelR, y: center.y - jewelR, width: jewelR * 2, height: jewelR * 2))
        ctx.setFillColor(rgba(0.06, 0.09, 0.16, 1.0))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 6. Architectural 4-Point AI Spark seated in the 6-o'clock dial opening (32 px and up)
    if !isMicro {
        let sparkCenter = CGPoint(x: 512, y: isSmall ? 268.0 : 264.0)
        let sparkR: CGFloat = isSmall ? 66.0 : 58.0
        let pinch: CGFloat = isSmall ? 0.25 : 0.21
        let sparkPath = makeSparkPath(center: sparkCenter, radius: sparkR, pinch: pinch)

        ctx.saveGState()
        setScaledShadow(ctx, offset: .zero, blur: isSmall ? 16 : 30, color: rgba(0.28, 0.78, 1.0, 0.52), scale: scale)
        ctx.addPath(sparkPath)
        ctx.setFillColor(rgba(0.75, 0.92, 1.0, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(sparkPath)
        ctx.clip()
        let sparkGrad = CGGradient(
            colorsSpace: sRGB,
            colors: [
                rgba(1.00, 1.00, 1.00, 1.0),
                rgba(0.58, 0.87, 1.00, 1.0)
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(
            sparkGrad,
            start: CGPoint(x: sparkCenter.x - sparkR * 0.25, y: sparkCenter.y + sparkR),
            end: CGPoint(x: sparkCenter.x + sparkR * 0.25, y: sparkCenter.y - sparkR),
            options: []
        )

        // Subtle precision facet highlight along upper-left half at >= 64 px
        if !isSmall {
            let facet = CGMutablePath()
            facet.move(to: CGPoint(x: sparkCenter.x, y: sparkCenter.y + sparkR))
            facet.addLine(to: sparkCenter)
            facet.addLine(to: CGPoint(x: sparkCenter.x - sparkR, y: sparkCenter.y))
            facet.addLine(to: CGPoint(x: sparkCenter.x - sparkR, y: sparkCenter.y + sparkR))
            facet.closeSubpath()
            ctx.addPath(facet)
            ctx.setFillColor(rgba(1.0, 1.0, 1.0, 0.16))
            ctx.fillPath()
        }
        ctx.restoreGState()
    }
}

private func renderIcon(pixelSize: Int) -> CGImage {
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext for size \(pixelSize)")
    }
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)
    drawAIWatchIcon(in: ctx, pixelSize: pixelSize)
    guard let image = ctx.makeImage() else {
        fatalError("Failed to create CGImage for size \(pixelSize)")
    }
    return image
}

private func writePNG(_ image: CGImage, to url: URL, dpi: Double = 72.0) throws {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not open \(url.path) for PNG output"])
    }
    let props: [CFString: Any] = [
        kCGImagePropertyDPIWidth: dpi,
        kCGImagePropertyDPIHeight: dpi
    ]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "make-icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to write PNG at \(url.path)"])
    }
}

// MARK: - Preview Sheet Renderer (512, 128, 64, 32, 16 px on Light & Dark side by side)

private func drawLabel(_ text: String, at centerX: CGFloat, y: CGFloat, fontSize: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
        .foregroundColor: color
    ]
    let str = NSAttributedString(string: text, attributes: attrs)
    let size = str.size()
    str.draw(at: NSPoint(x: round(centerX - size.width / 2.0), y: round(y)))
}

private func writePreviewSheet(to url: URL) throws {
    let panelW: CGFloat = 680
    let totalW = Int(panelW * 2)
    let totalH = 840

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: totalW,
        pixelsHigh: totalH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to allocate preview bitmap")
    }

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create NSGraphicsContext")
    }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.interpolationQuality = .high

    // Backgrounds: left light macOS surface, right dark macOS surface
    ctx.setFillColor(rgba(0.945, 0.952, 0.965, 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: panelW, height: CGFloat(totalH)))
    ctx.setFillColor(rgba(0.105, 0.115, 0.140, 1.0))
    ctx.fill(CGRect(x: panelW, y: 0, width: panelW, height: CGFloat(totalH)))

    // Subtle center divider
    ctx.setFillColor(rgba(0.5, 0.54, 0.60, 0.18))
    ctx.fill(CGRect(x: panelW - 0.5, y: 0, width: 1.0, height: CGFloat(totalH)))

    let img512 = renderIcon(pixelSize: 512)
    let smallSizes = [128, 64, 32, 16]
    let smallImages = smallSizes.map { renderIcon(pixelSize: $0) }

    let panels: [(offsetX: CGFloat, title: String, titleColor: NSColor, labelColor: NSColor)] = [
        (0, "Light Appearance", NSColor(srgbRed: 0.16, green: 0.19, blue: 0.25, alpha: 0.85), NSColor(srgbRed: 0.30, green: 0.34, blue: 0.42, alpha: 0.78)),
        (panelW, "Dark Appearance", NSColor(srgbRed: 0.88, green: 0.91, blue: 0.96, alpha: 0.88), NSColor(srgbRed: 0.66, green: 0.71, blue: 0.80, alpha: 0.78))
    ]

    for panel in panels {
        let midX = panel.offsetX + panelW / 2.0
        drawLabel(panel.title, at: midX, y: CGFloat(totalH) - 52, fontSize: 16, weight: .semibold, color: panel.titleColor)

        // Hero 512x512 icon
        let heroY: CGFloat = 252
        ctx.draw(img512, in: CGRect(x: midX - 256, y: heroY, width: 512, height: 512))
        drawLabel("512 px", at: midX, y: heroY - 22, fontSize: 12, weight: .medium, color: panel.labelColor)

        // Lower row: 128, 64, 32, 16 px centered horizontally, bottom-aligned along a common baseline
        let gaps: CGFloat = 46
        let rowWidth = CGFloat(smallSizes.reduce(0, +)) + gaps * CGFloat(smallSizes.count - 1)
        var cursorX = midX - rowWidth / 2.0
        let baselineY: CGFloat = 78

        for (idx, sz) in smallSizes.enumerated() {
            let fsz = CGFloat(sz)
            let drawY = baselineY + (128.0 - fsz) / 2.0
            ctx.draw(smallImages[idx], in: CGRect(x: round(cursorX), y: round(drawY), width: fsz, height: fsz))
            drawLabel("\(sz) px", at: cursorX + fsz / 2.0, y: 42, fontSize: 12, weight: .medium, color: panel.labelColor)
            cursorX += fsz + gaps
        }
    }

    NSGraphicsContext.restoreGraphicsState()

    guard let cgImage = rep.cgImage else {
        fatalError("Failed to finalize preview CGImage")
    }
    try writePNG(cgImage, to: url, dpi: 72.0)
}

// MARK: - CLI Entry Point

private struct IconSpec {
    let filename: String
    let pixelSize: Int
    let dpi: Double
}

private let iconsetSpecs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", pixelSize: 16, dpi: 72.0),
    IconSpec(filename: "icon_16x16@2x.png", pixelSize: 32, dpi: 144.0),
    IconSpec(filename: "icon_32x32.png", pixelSize: 32, dpi: 72.0),
    IconSpec(filename: "icon_32x32@2x.png", pixelSize: 64, dpi: 144.0),
    IconSpec(filename: "icon_128x128.png", pixelSize: 128, dpi: 72.0),
    IconSpec(filename: "icon_128x128@2x.png", pixelSize: 256, dpi: 144.0),
    IconSpec(filename: "icon_256x256.png", pixelSize: 256, dpi: 72.0),
    IconSpec(filename: "icon_256x256@2x.png", pixelSize: 512, dpi: 144.0),
    IconSpec(filename: "icon_512x512.png", pixelSize: 512, dpi: 72.0),
    IconSpec(filename: "icon_512x512@2x.png", pixelSize: 1024, dpi: 144.0)
]

let args = Array(CommandLine.arguments.dropFirst())
guard let outputFolderPath = args.first, !outputFolderPath.hasPrefix("-") else {
    fputs("Usage: swift tools/make-icon.swift <output-folder> [--preview <preview.png>]\n", stderr)
    exit(1)
}

var previewPath: String? = nil
var i = 1
while i < args.count {
    if args[i] == "--preview", i + 1 < args.count {
        previewPath = args[i + 1]
        i += 2
    } else {
        fputs("Unknown argument: \(args[i])\n", stderr)
        exit(1)
    }
}

let fm = FileManager.default
let outputURL = URL(fileURLWithPath: outputFolderPath, isDirectory: true)

do {
    try fm.createDirectory(at: outputURL, withIntermediateDirectories: true)

    var cache: [Int: CGImage] = [:]
    for spec in iconsetSpecs {
        let img = cache[spec.pixelSize] ?? renderIcon(pixelSize: spec.pixelSize)
        cache[spec.pixelSize] = img
        let fileURL = outputURL.appendingPathComponent(spec.filename)
        try writePNG(img, to: fileURL, dpi: spec.dpi)
    }
    print("Generated \(iconsetSpecs.count) iconset PNGs in \(outputURL.path)")

    if let previewPath = previewPath {
        let previewURL = URL(fileURLWithPath: previewPath)
        try fm.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writePreviewSheet(to: previewURL)
        print("Generated preview sheet at \(previewURL.path)")
    }
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
