import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Renders a true thick-crystal hollow-ring optical refraction image directly from the
/// live screen backdrop behind the radial wheel using ScreenCaptureKit.
///
/// Unlike a masked `NSGlassEffectView` (which only computes lensing for its unmasked outer
/// rectangle and smears the interior into uniform gray blur), this renderer models a real
/// convex torus lens with:
/// - Strong radial meniscus refraction along BOTH the outer rim and the inner hole wall
/// - Subtle RGB chromatic dispersion near high-curvature glass edges
/// - Crisp specular bevel highlights and fine dark glass-thickness outlines
/// - Transparent hollow center hole (`r < innerRadius`)
enum GlassRingRenderer {
    static func captureAndRefract(
        centerPoint: NSPoint,
        outerRadius: CGFloat,
        innerRadius: CGFloat,
        scale: CGFloat = 2.0
    ) async -> NSImage? {
        guard let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(centerPoint) }) ?? NSScreen.main else {
            return nil
        }

        let displayNumber = (targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let margin: CGFloat = 28.0
        let sampleRadius = outerRadius + margin
        let sampleSize = sampleRadius * 2.0

        // Source rect in display-local Quartz (top-left origin) points.
        let screenFrame = targetScreen.frame
        let localX = (centerPoint.x - sampleRadius) - screenFrame.minX
        let localY = screenFrame.maxY - (centerPoint.y + sampleRadius)
        let clampedX = max(0, min(screenFrame.width - 1, localX))
        let clampedY = max(0, min(screenFrame.height - 1, localY))
        let clampedW = max(1, min(screenFrame.width - clampedX, sampleSize))
        let clampedH = max(1, min(screenFrame.height - clampedY, sampleSize))

        let effectiveScale = max(1.0, min(scale, 3.0))

        let backdrop: CGImage
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayNumber }) ?? content.displays.first else {
                DebugLog.write("GlassRingRenderer: no SCDisplay found")
                return nil
            }

            let myPID = ProcessInfo.processInfo.processIdentifier
            let myWindows = content.windows.filter { $0.owningApplication?.processID == myPID }
            let filter = SCContentFilter(display: display, excludingWindows: myWindows)

            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
            config.width = max(16, Int((clampedW * effectiveScale).rounded()))
            config.height = max(16, Int((clampedH * effectiveScale).rounded()))
            config.showsCursor = false
            config.capturesAudio = false

            backdrop = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            DebugLog.write("GlassRingRenderer: ScreenCaptureKit failed: \(error.localizedDescription)")
            return nil
        }

        // Perform CPU torus-lens refraction off the main actor.
        return await Task.detached(priority: .userInitiated) {
            refract(
                backdrop: backdrop,
                outerRadius: outerRadius,
                innerRadius: innerRadius,
                sampleRadius: sampleRadius,
                scale: effectiveScale
            )
        }.value
    }

    private static func refract(
        backdrop: CGImage,
        outerRadius: CGFloat,
        innerRadius: CGFloat,
        sampleRadius: CGFloat,
        scale effectiveScale: CGFloat
    ) -> NSImage? {
        let outPoints = outerRadius * 2.0 + 4.0 // 2pt AA bleed
        let outPx = Int((outPoints * effectiveScale).rounded())
        guard outPx >= 32 else { return nil }

        let srcW = backdrop.width
        let srcH = backdrop.height
        guard srcW >= 16, srcH >= 16 else { return nil }

        var srcBytes = [UInt8](repeating: 0, count: srcW * srcH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawnOK = srcBytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: srcW,
                height: srcH,
                bitsPerComponent: 8,
                bytesPerRow: srcW * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.draw(backdrop, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
            return true
        }
        guard drawnOK else { return nil }

        var nonZeroAlpha = 0
        let sampleStride = max(1, (srcW * srcH) / 64)
        var checkIdx = 3
        while checkIdx < srcBytes.count {
            if srcBytes[checkIdx] > 8 { nonZeroAlpha += 1 }
            checkIdx += sampleStride * 4
        }
        if nonZeroAlpha == 0 {
            DebugLog.write("GlassRingRenderer: captured backdrop is fully transparent, falling back to NSGlassEffectView")
            return nil
        }

        var dstBytes = [UInt8](repeating: 0, count: outPx * outPx * 4)
        let cx = Float(outPx) * 0.5
        let cy = Float(outPx) * 0.5
        let outerR = Float(outerRadius * effectiveScale)
        let innerR = Float(innerRadius * effectiveScale)
        let ringWidth = max(outerR - innerR, 1.0)
        let aaWidth: Float = max(1.15, Float(effectiveScale) * 0.65)

        let srcCenterX = Float(srcW) * 0.5
        let srcCenterY = Float(srcH) * 0.5
        let srcPerOutX = (Float(srcW) * 0.5) / Float(sampleRadius * effectiveScale)
        let srcPerOutY = (Float(srcH) * 0.5) / Float(sampleRadius * effectiveScale)

        // Torus lens optical tuning (matched to thick crystal hollow ring).
        let maxShiftPx = ringWidth * 0.44
        let midShiftPx = ringWidth * 0.05
        let chromaRatio: Float = 0.14

        // Key light direction (top-left in Quartz Y-down coords).
        let lightX: Float = -0.64
        let lightY: Float = -0.77

        srcBytes.withUnsafeBufferPointer { srcPtr in
            let sBase = srcPtr.baseAddress!

            @inline(__always)
            func sampleBilinear(_ sx: Float, _ sy: Float) -> (Float, Float, Float, Float) {
                let xClamped = max(0, min(Float(srcW - 1), sx))
                let yClamped = max(0, min(Float(srcH - 1), sy))
                let x0 = Int(xClamped)
                let y0 = Int(yClamped)
                let x1 = min(x0 + 1, srcW - 1)
                let y1 = min(y0 + 1, srcH - 1)
                let fx = xClamped - Float(x0)
                let fy = yClamped - Float(y0)
                let invFx = 1.0 - fx
                let invFy = 1.0 - fy

                let i00 = (y0 * srcW + x0) * 4
                let i10 = (y0 * srcW + x1) * 4
                let i01 = (y1 * srcW + x0) * 4
                let i11 = (y1 * srcW + x1) * 4

                let w00 = invFx * invFy
                let w10 = fx * invFy
                let w01 = invFx * fy
                let w11 = fx * fy

                let r = Float(sBase[i00]) * w00 + Float(sBase[i10]) * w10 + Float(sBase[i01]) * w01 + Float(sBase[i11]) * w11
                let g = Float(sBase[i00 + 1]) * w00 + Float(sBase[i10 + 1]) * w10 + Float(sBase[i01 + 1]) * w01 + Float(sBase[i11 + 1]) * w11
                let b = Float(sBase[i00 + 2]) * w00 + Float(sBase[i10 + 2]) * w10 + Float(sBase[i01 + 2]) * w01 + Float(sBase[i11 + 2]) * w11
                let a = Float(sBase[i00 + 3]) * w00 + Float(sBase[i10 + 3]) * w10 + Float(sBase[i01 + 3]) * w01 + Float(sBase[i11 + 3]) * w11
                return (r, g, b, a)
            }

            @inline(__always)
            func clamp01(_ v: Float) -> Float {
                v < 0 ? 0 : (v > 1 ? 1 : v)
            }

            @inline(__always)
            func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
                let t = clamp01((x - e0) / (e1 - e0))
                return t * t * (3.0 - 2.0 * t)
            }

            dstBytes.withUnsafeMutableBufferPointer { dstPtr in
                let dBase = dstPtr.baseAddress!

                for y in 0..<outPx {
                    let dy = (Float(y) + 0.5) - cy
                    let rowOffset = y * outPx * 4

                    for x in 0..<outPx {
                        let dx = (Float(x) + 0.5) - cx
                        let r = sqrtf(dx * dx + dy * dy)

                        if r < innerR - aaWidth || r > outerR + aaWidth {
                            continue
                        }

                        let outerCov = 1.0 - smoothstep(outerR - aaWidth, outerR + aaWidth, r)
                        let innerCov = smoothstep(innerR - aaWidth, innerR + aaWidth, r)
                        let coverage = outerCov * innerCov
                        if coverage <= 0.002 { continue }

                        let invR = r > 0.0001 ? 1.0 / r : 0.0
                        let nx = dx * invR
                        let ny = dy * invR

                        let t = clamp01((r - innerR) / ringWidth)
                        let u = (t - 0.5) * 2.0
                        let absU = abs(u)

                        // Steep meniscus curvature near both edges bends lines around the rim & inner hole.
                        let edgePower = powf(absU, 2.35)
                        let signU: Float = u >= 0 ? 1.0 : -1.0
                        let radialShift = (-signU * edgePower * maxShiftPx) + (signU * (1.0 - edgePower) * midShiftPx)

                        let disp = edgePower * maxShiftPx * chromaRatio

                        let shiftG = radialShift
                        let shiftR = radialShift + disp
                        let shiftB = radialShift - disp

                        let baseSX = srcCenterX + dx * srcPerOutX
                        let baseSY = srcCenterY + dy * srcPerOutY

                        let (_, g0, _, _) = sampleBilinear(baseSX + nx * shiftG * srcPerOutX, baseSY + ny * shiftG * srcPerOutY)
                        let (r0, _, _, _) = sampleBilinear(baseSX + nx * shiftR * srcPerOutX, baseSY + ny * shiftR * srcPerOutY)
                        let (_, _, b0, _) = sampleBilinear(baseSX + nx * shiftB * srcPerOutX, baseSY + ny * shiftB * srcPerOutY)

                        let blurWeight = (1.0 - edgePower) * 0.16
                        var cr = r0
                        var cg = g0
                        var cb = b0
                        if blurWeight > 0.01 {
                            let bOff = Float(effectiveScale) * 1.3
                            let s1 = sampleBilinear(baseSX + nx * shiftG * srcPerOutX + bOff, baseSY + ny * shiftG * srcPerOutY)
                            let s2 = sampleBilinear(baseSX + nx * shiftG * srcPerOutX - bOff, baseSY + ny * shiftG * srcPerOutY)
                            let s3 = sampleBilinear(baseSX + nx * shiftG * srcPerOutX, baseSY + ny * shiftG * srcPerOutY + bOff)
                            let s4 = sampleBilinear(baseSX + nx * shiftG * srcPerOutX, baseSY + ny * shiftG * srcPerOutY - bOff)
                            cr = cr * (1.0 - blurWeight) + ((s1.0 + s2.0 + s3.0 + s4.0) * 0.25) * blurWeight
                            cg = cg * (1.0 - blurWeight) + ((s1.1 + s2.1 + s3.1 + s4.1) * 0.25) * blurWeight
                            cb = cb * (1.0 - blurWeight) + ((s1.2 + s2.2 + s3.2 + s4.2) * 0.25) * blurWeight
                        }

                        var rf = cr / 255.0
                        var gf = cg / 255.0
                        var bf = cb / 255.0

                        // Cool faint glass veil + Fresnel lift near edges.
                        let fresnel = powf(absU, 2.8)
                        let veil: Float = 0.05 + fresnel * 0.13
                        rf = rf * (1.0 - veil) + 0.97 * veil
                        gf = gf * (1.0 - veil) + 0.98 * veil
                        bf = bf * (1.0 - veil) + 1.00 * veil

                        // Directional specular highlight along outer rim (top-left) and inner wall (bottom-right).
                        let dotL = nx * lightX + ny * lightY
                        let outerBevel = smoothstep(0.84, 0.985, t) * (1.0 - smoothstep(0.985, 1.0, t))
                        let innerBevel = smoothstep(0.16, 0.015, t) * (1.0 - smoothstep(0.015, 0.0, t))

                        let topLeftSpec = max(0.0, dotL)
                        let botRightSpec = max(0.0, -dotL)

                        let specOuter = outerBevel * (0.28 + topLeftSpec * 0.52 + botRightSpec * 0.16)
                        let specInner = innerBevel * (0.22 + botRightSpec * 0.45 + topLeftSpec * 0.14)
                        let spec = specOuter + specInner

                        rf = min(1.0, rf + spec)
                        gf = min(1.0, gf + spec)
                        bf = min(1.0, bf + spec)

                        // Crisp dark glass-thickness refraction crease near very outer & inner edges.
                        let outerDark = smoothstep(0.955, 0.992, t) * 0.34
                        let innerDark = smoothstep(0.045, 0.008, t) * 0.30
                        let rimShadow = max(outerDark, innerDark)
                        let innerRingDepth = expf(-powf((t - 0.935) / 0.025, 2.0)) * 0.15
                        let innerHoleDepth = expf(-powf((t - 0.065) / 0.025, 2.0)) * 0.15
                        let darken = 1.0 - min(0.52, rimShadow + innerRingDepth + innerHoleDepth)

                        rf *= darken
                        gf *= darken
                        bf *= darken

                        let alpha = clamp01(coverage)
                        let outIdx = rowOffset + x * 4
                        dBase[outIdx] = UInt8(min(255, max(0, (rf * alpha * 255.0).rounded())))
                        dBase[outIdx + 1] = UInt8(min(255, max(0, (gf * alpha * 255.0).rounded())))
                        dBase[outIdx + 2] = UInt8(min(255, max(0, (bf * alpha * 255.0).rounded())))
                        dBase[outIdx + 3] = UInt8(min(255, max(0, (alpha * 255.0).rounded())))
                    }
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(dstBytes) as CFData),
              let cgResult = CGImage(
                width: outPx,
                height: outPx,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: outPx * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        return NSImage(cgImage: cgResult, size: NSSize(width: outPoints, height: outPoints))
    }
}
