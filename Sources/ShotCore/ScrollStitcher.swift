import CoreGraphics
import Foundation

public enum ScrollAxis: Sendable, Equatable {
    case undecided
    case vertical
    case horizontal
}

public enum StitchUpdate: Sendable, Equatable {
    case initialized(width: Int, height: Int)
    case stitched(deltaPixels: Int, totalWidth: Int, totalHeight: Int)
    case noMovement
    case scrolledBack(offsetDelta: Int)
    case tooFastOrMismatch
    case reachedMaxSize
}

public struct ScrollStitcherConfiguration: Sendable {
    public var maxStitchedDimension: Int
    public var minOverlapFraction: Double
    public var maxAcceptedMAD: Double
    public var minAcceptedNCC: Double

    public init(
        maxStitchedDimension: Int = 32_768,
        minOverlapFraction: Double = 0.16,
        maxAcceptedMAD: Double = 13.0,
        minAcceptedNCC: Double = 0.82
    ) {
        self.maxStitchedDimension = maxStitchedDimension
        self.minOverlapFraction = minOverlapFraction
        self.maxAcceptedMAD = maxAcceptedMAD
        self.minAcceptedNCC = minAcceptedNCC
    }
}

/// Real-time scrolling screenshot stitcher.
/// Supports vertical and horizontal scrolling, sticky headers/footers, scrollbar ignoring,
/// and back-scroll protection without duplicating content.
public final class ScrollStitcher {
    public let configuration: ScrollStitcherConfiguration

    public private(set) var axis: ScrollAxis = .undecided
    public private(set) var baseWidth: Int = 0
    public private(set) var baseHeight: Int = 0
    public private(set) var strips: [CGImage] = []
    public private(set) var stickyTrailingImage: CGImage?
    public private(set) var frameCount: Int = 0

    public private(set) var stickyLeadingInset: Int = 0
    public private(set) var stickyTrailingInset: Int = 0

    private var lastFrame: CGImage?
    private var lastLuma: LumaBuffer?
    private var lastCoarseLuma: LumaBuffer?
    private var coarseScale: Int = 1

    private var currentScrollOffset: Int = 0
    private var maxScrollOffset: Int = 0
    private var stickyLocked: Bool = false

    public var totalWidth: Int {
        guard baseWidth > 0 else { return 0 }
        if axis == .horizontal {
            return strips.reduce(0) { $0 + $1.width } + (stickyTrailingImage?.width ?? 0)
        }
        return baseWidth
    }

    public var totalHeight: Int {
        guard baseHeight > 0 else { return 0 }
        if axis == .horizontal {
            return baseHeight
        }
        return strips.reduce(0) { $0 + $1.height } + (stickyTrailingImage?.height ?? 0)
    }

    public init(configuration: ScrollStitcherConfiguration = ScrollStitcherConfiguration()) {
        self.configuration = configuration
    }

    public func reset() {
        axis = .undecided
        baseWidth = 0
        baseHeight = 0
        strips.removeAll()
        stickyTrailingImage = nil
        frameCount = 0
        stickyLeadingInset = 0
        stickyTrailingInset = 0
        lastFrame = nil
        lastLuma = nil
        lastCoarseLuma = nil
        coarseScale = 1
        currentScrollOffset = 0
        maxScrollOffset = 0
        stickyLocked = false
    }

    /// Feeds a new captured viewport frame into the stitcher.
    @discardableResult
    public func processFrame(_ image: CGImage) -> StitchUpdate {
        guard let currLuma = LumaBuffer(cgImage: image) else {
            return .tooFastOrMismatch
        }

        if lastLuma == nil {
            baseWidth = image.width
            baseHeight = image.height
            coarseScale = computeCoarseScale(width: baseWidth, height: baseHeight)
            lastFrame = image
            lastLuma = currLuma
            lastCoarseLuma = currLuma.downsampled(by: coarseScale)
            strips = [image]
            frameCount = 1
            return .initialized(width: baseWidth, height: baseHeight)
        }

        guard image.width == baseWidth, image.height == baseHeight,
              let prevLuma = lastLuma,
              let prevCoarse = lastCoarseLuma else {
            return .tooFastOrMismatch
        }

        let currCoarse = currLuma.downsampled(by: coarseScale)

        // Exclude rightmost scrollbar region for vertical comparisons, bottom scrollbar for horizontal.
        let hRange = verticalComparisonXRange(width: baseWidth)
        let vRange = horizontalComparisonYRange(height: baseHeight)

        // Quick static check across the interior.
        let quickDiff = sampleInteriorMAD(prev: prevLuma, curr: currLuma, xRange: hRange, yRange: vRange)
        if quickDiff < 1.1 {
            return .noMovement
        }

        switch axis {
        case .vertical:
            return processVertical(
                currImage: image,
                prevLuma: prevLuma,
                currLuma: currLuma,
                prevCoarse: prevCoarse,
                currCoarse: currCoarse,
                xRange: hRange
            )
        case .horizontal:
            return processHorizontal(
                currImage: image,
                prevLuma: prevLuma,
                currLuma: currLuma,
                prevCoarse: prevCoarse,
                currCoarse: currCoarse,
                yRange: vRange
            )
        case .undecided:
            let vMatch = matchVertical(
                prevLuma: prevLuma,
                currLuma: currLuma,
                prevCoarse: prevCoarse,
                currCoarse: currCoarse,
                xRange: hRange
            )
            let hMatch = matchHorizontal(
                prevLuma: prevLuma,
                currLuma: currLuma,
                prevCoarse: prevCoarse,
                currCoarse: currCoarse,
                yRange: vRange
            )

            // Prefer vertical unless horizontal clearly wins.
            if let v = vMatch, let h = hMatch {
                if h.mad + 1.5 < v.mad && abs(h.shift) > 2 {
                    axis = .horizontal
                    return applyHorizontalMatch(h, currImage: image, currLuma: currLuma, currCoarse: currCoarse)
                } else {
                    axis = .vertical
                    return applyVerticalMatch(v, currImage: image, currLuma: currLuma, currCoarse: currCoarse)
                }
            } else if let v = vMatch {
                axis = .vertical
                return applyVerticalMatch(v, currImage: image, currLuma: currLuma, currCoarse: currCoarse)
            } else if let h = hMatch {
                axis = .horizontal
                return applyHorizontalMatch(h, currImage: image, currLuma: currLuma, currCoarse: currCoarse)
            } else {
                // Distinguish slight in-place flicker from fast scrolling.
                if quickDiff < 4.5 {
                    return .noMovement
                }
                return .tooFastOrMismatch
            }
        }
    }

    /// Renders all stitched strips (plus sticky trailing bar if any) into a single `CGImage`.
    public func renderFinalImage() -> CGImage? {
        guard !strips.isEmpty else { return nil }
        if strips.count == 1 && stickyTrailingImage == nil {
            return strips[0]
        }

        let outWidth = totalWidth
        let outHeight = totalHeight
        guard outWidth > 0, outHeight > 0 else { return nil }

        let colorSpace = strips[0].colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .none

        if axis == .horizontal {
            var xCursor = 0
            for strip in strips {
                let w = strip.width
                ctx.draw(strip, in: CGRect(x: xCursor, y: 0, width: w, height: outHeight))
                xCursor += w
            }
            if let trailing = stickyTrailingImage {
                ctx.draw(trailing, in: CGRect(x: xCursor, y: 0, width: trailing.width, height: outHeight))
            }
        } else {
            var yFromTop = 0
            for strip in strips {
                let h = strip.height
                let cgY = outHeight - yFromTop - h
                ctx.draw(strip, in: CGRect(x: 0, y: cgY, width: outWidth, height: h))
                yFromTop += h
            }
            if let footer = stickyTrailingImage {
                let h = footer.height
                let cgY = outHeight - yFromTop - h
                ctx.draw(footer, in: CGRect(x: 0, y: cgY, width: outWidth, height: h))
            }
        }

        return ctx.makeImage()
    }

    /// Returns all strips in display order (including sticky footer/trailing slice at the end).
    public var displayStrips: [CGImage] {
        if let trailing = stickyTrailingImage {
            return strips + [trailing]
        }
        return strips
    }

    // MARK: - Vertical Matching & Application

    private struct ShiftMatch {
        let shift: Int // positive = scrolled forward (down or right)
        let mad: Double
        let ncc: Double
        let detectedLeadingSticky: Int
        let detectedTrailingSticky: Int
    }

    private func processVertical(
        currImage: CGImage,
        prevLuma: LumaBuffer,
        currLuma: LumaBuffer,
        prevCoarse: LumaBuffer,
        currCoarse: LumaBuffer,
        xRange: Range<Int>
    ) -> StitchUpdate {
        guard let match = matchVertical(
            prevLuma: prevLuma,
            currLuma: currLuma,
            prevCoarse: prevCoarse,
            currCoarse: currCoarse,
            xRange: xRange
        ) else {
            let quickDiff = sampleInteriorMAD(
                prev: prevLuma,
                curr: currLuma,
                xRange: xRange,
                yRange: stickyLeadingInset..<(baseHeight - stickyTrailingInset)
            )
            return quickDiff < 4.5 ? .noMovement : .tooFastOrMismatch
        }
        return applyVerticalMatch(match, currImage: currImage, currLuma: currLuma, currCoarse: currCoarse)
    }

    private func applyVerticalMatch(
        _ match: ShiftMatch,
        currImage: CGImage,
        currLuma: LumaBuffer,
        currCoarse: LumaBuffer
    ) -> StitchUpdate {
        let dy = match.shift
        guard dy != 0 else { return .noMovement }

        if !stickyLocked && dy > 0 {
            stickyLeadingInset = match.detectedLeadingSticky
            stickyTrailingInset = match.detectedTrailingSticky
            stickyLocked = true

            // If a sticky footer exists, trim it off the base strip so it only appears once at the bottom.
            if stickyTrailingInset > 0, let first = strips.first {
                let keepH = baseHeight - stickyTrailingInset
                if keepH > 0,
                   let trimmed = first.cropping(to: CGRect(x: 0, y: 0, width: baseWidth, height: keepH)),
                   let footer = currImage.cropping(to: CGRect(x: 0, y: keepH, width: baseWidth, height: stickyTrailingInset)) {
                    strips[0] = trimmed
                    stickyTrailingImage = footer
                }
            }
        } else if stickyTrailingInset > 0 {
            let keepH = baseHeight - stickyTrailingInset
            if let footer = currImage.cropping(to: CGRect(x: 0, y: keepH, width: baseWidth, height: stickyTrailingInset)) {
                stickyTrailingImage = footer
            }
        }

        let newScrollY = currentScrollOffset + dy
        lastFrame = currImage
        lastLuma = currLuma
        lastCoarseLuma = currCoarse
        currentScrollOffset = newScrollY

        if newScrollY > maxScrollOffset {
            let activeBottom = baseHeight - stickyTrailingInset
            let activeHeight = max(1, activeBottom - stickyLeadingInset)
            let desiredAppend = min(newScrollY - maxScrollOffset, activeHeight)

            if totalHeight + desiredAppend > configuration.maxStitchedDimension {
                return .reachedMaxSize
            }

            let cropY = activeBottom - desiredAppend
            guard desiredAppend > 0,
                  cropY >= 0,
                  cropY + desiredAppend <= baseHeight,
                  let strip = currImage.cropping(to: CGRect(x: 0, y: cropY, width: baseWidth, height: desiredAppend)) else {
                return .tooFastOrMismatch
            }

            strips.append(strip)
            maxScrollOffset = newScrollY
            frameCount += 1
            return .stitched(deltaPixels: desiredAppend, totalWidth: totalWidth, totalHeight: totalHeight)
        } else {
            return .scrolledBack(offsetDelta: dy)
        }
    }

    private func matchVertical(
        prevLuma: LumaBuffer,
        currLuma: LumaBuffer,
        prevCoarse: LumaBuffer,
        currCoarse: LumaBuffer,
        xRange: Range<Int>
    ) -> ShiftMatch? {
        let H = baseHeight

        // Detect static textured sticky bands if not yet locked.
        let (candTop, candBottom): (Int, Int)
        if stickyLocked {
            candTop = stickyLeadingInset
            candBottom = stickyTrailingInset
        } else {
            (candTop, candBottom) = detectVerticalStickyInsets(prev: prevLuma, curr: currLuma, xRange: xRange)
        }

        let activeTop = min(candTop, H * 40 / 100)
        let activeBottom = max(activeTop + 32, H - min(candBottom, H * 40 / 100))
        let activeHeight = activeBottom - activeTop
        guard activeHeight >= 32 else { return nil }

        let minOverlap = max(20, Int(Double(activeHeight) * configuration.minOverlapFraction))
        let maxShift = activeHeight - minOverlap
        guard maxShift >= 2 else { return nil }

        // Baseline: dy = 0 MAD over active band.
        let zeroStats = evaluateVerticalShift(
            prev: prevLuma,
            curr: currLuma,
            dy: 0,
            activeTop: activeTop,
            activeBottom: activeBottom,
            xRange: xRange,
            xStep: 2
        )
        if zeroStats.mad < 1.2 {
            return nil
        }

        // Coarse search on downsampled buffers.
        let s = coarseScale
        let cTop = activeTop / s
        let cBottom = max(cTop + 8, min(currCoarse.height, (activeBottom + s - 1) / s))
        let cXStart = xRange.lowerBound / s
        let cXEnd = max(cXStart + 4, min(currCoarse.width, xRange.upperBound / s))
        let cActiveH = cBottom - cTop
        let cMinOverlap = max(6, Int(Double(cActiveH) * configuration.minOverlapFraction))
        let cMaxShift = max(1, cActiveH - cMinOverlap)

        var candidates: [(shift: Int, mad: Double)] = []
        candidates.reserveCapacity(12)

        func insertCandidate(_ shift: Int, _ mad: Double) {
            if candidates.count < 8 {
                candidates.append((shift, mad))
                candidates.sort { $0.mad < $1.mad }
            } else if mad < candidates[candidates.count - 1].mad {
                candidates[candidates.count - 1] = (shift, mad)
                candidates.sort { $0.mad < $1.mad }
            }
        }

        // Search downward shifts (dy > 0) and upward shifts (dy < 0).
        let maxBackCoarse = min(cMaxShift, max(1, cActiveH / 2))
        for cdy in 1...cMaxShift {
            let stats = evaluateVerticalShift(
                prev: prevCoarse,
                curr: currCoarse,
                dy: cdy,
                activeTop: cTop,
                activeBottom: cBottom,
                xRange: cXStart..<cXEnd,
                xStep: 1
            )
            if stats.stdDev >= 2.0 {
                insertCandidate(cdy, stats.mad)
            }
        }
        if currentScrollOffset > 0 {
            for cdy in 1...maxBackCoarse {
                let stats = evaluateVerticalShift(
                    prev: prevCoarse,
                    curr: currCoarse,
                    dy: -cdy,
                    activeTop: cTop,
                    activeBottom: cBottom,
                    xRange: cXStart..<cXEnd,
                    xStep: 1
                )
                if stats.stdDev >= 2.0 {
                    insertCandidate(-cdy, stats.mad)
                }
            }
        }

        // Fine search around top coarse candidates in full resolution.
        var bestShift: Int = 0
        var bestMAD: Double = .greatestFiniteMagnitude
        var bestNCC: Double = -1.0
        var bestStd: Double = 0.0
        var evaluated = Set<Int>()

        let fineRadius = s + 2
        for cand in candidates {
            let center = cand.shift * s
            let lo = max(-maxShift, center - fineRadius)
            let hi = min(maxShift, center + fineRadius)
            for dy in lo...hi {
                if dy == 0 || evaluated.contains(dy) { continue }
                if dy < 0 && currentScrollOffset <= 0 { continue }
                evaluated.insert(dy)

                let stats = evaluateVerticalShift(
                    prev: prevLuma,
                    curr: currLuma,
                    dy: dy,
                    activeTop: activeTop,
                    activeBottom: activeBottom,
                    xRange: xRange,
                    xStep: 2
                )
                guard stats.stdDev >= 2.5 else { continue }
                if stats.mad < bestMAD - 0.05 || (abs(stats.mad - bestMAD) <= 0.05 && stats.ncc > bestNCC) {
                    bestMAD = stats.mad
                    bestNCC = stats.ncc
                    bestStd = stats.stdDev
                    bestShift = dy
                }
            }
        }

        // Also check tiny shifts (+/- 1..6 px) directly at full resolution so slow smooth trackpad scrolling is ultra-accurate.
        let tinyMax = min(maxShift, max(6, s * 2))
        for dy in 1...tinyMax {
            if !evaluated.contains(dy) {
                evaluated.insert(dy)
                let stats = evaluateVerticalShift(
                    prev: prevLuma,
                    curr: currLuma,
                    dy: dy,
                    activeTop: activeTop,
                    activeBottom: activeBottom,
                    xRange: xRange,
                    xStep: 2
                )
                if stats.stdDev >= 2.5 && (stats.mad < bestMAD - 0.05 || (abs(stats.mad - bestMAD) <= 0.05 && stats.ncc > bestNCC)) {
                    bestMAD = stats.mad
                    bestNCC = stats.ncc
                    bestStd = stats.stdDev
                    bestShift = dy
                }
            }
        }

        guard bestShift != 0 else { return nil }

        // Final full-column (xStep: 1) refinement within +/- 2 pixels of bestShift.
        let refineLo = max(-maxShift, bestShift - 2)
        let refineHi = min(maxShift, bestShift + 2)
        var finalShift = bestShift
        var finalMAD = Double.greatestFiniteMagnitude
        var finalNCC = -1.0
        var finalStd = bestStd
        for dy in refineLo...refineHi where dy != 0 {
            if dy < 0 && currentScrollOffset <= 0 { continue }
            let stats = evaluateVerticalShift(
                prev: prevLuma,
                curr: currLuma,
                dy: dy,
                activeTop: activeTop,
                activeBottom: activeBottom,
                xRange: xRange,
                xStep: 1
            )
            if stats.mad < finalMAD - 0.02 || (abs(stats.mad - finalMAD) <= 0.02 && stats.ncc > finalNCC) {
                finalMAD = stats.mad
                finalNCC = stats.ncc
                finalStd = stats.stdDev
                finalShift = dy
            }
        }

        // Confidence gating: must beat dy=0 decisively and satisfy MAD/NCC thresholds.
        guard finalStd >= 2.5 else { return nil }
        guard finalMAD <= configuration.maxAcceptedMAD else { return nil }
        guard finalNCC >= configuration.minAcceptedNCC || finalMAD <= 3.0 else { return nil }
        guard finalMAD < zeroStats.mad * 0.68 && (zeroStats.mad - finalMAD) > 1.5 else { return nil }

        return ShiftMatch(
            shift: finalShift,
            mad: finalMAD,
            ncc: finalNCC,
            detectedLeadingSticky: candTop,
            detectedTrailingSticky: candBottom
        )
    }

    // MARK: - Horizontal Matching & Application

    private func processHorizontal(
        currImage: CGImage,
        prevLuma: LumaBuffer,
        currLuma: LumaBuffer,
        prevCoarse: LumaBuffer,
        currCoarse: LumaBuffer,
        yRange: Range<Int>
    ) -> StitchUpdate {
        guard let match = matchHorizontal(
            prevLuma: prevLuma,
            currLuma: currLuma,
            prevCoarse: prevCoarse,
            currCoarse: currCoarse,
            yRange: yRange
        ) else {
            let quickDiff = sampleInteriorMAD(
                prev: prevLuma,
                curr: currLuma,
                xRange: stickyLeadingInset..<(baseWidth - stickyTrailingInset),
                yRange: yRange
            )
            return quickDiff < 4.5 ? .noMovement : .tooFastOrMismatch
        }
        return applyHorizontalMatch(match, currImage: currImage, currLuma: currLuma, currCoarse: currCoarse)
    }

    private func applyHorizontalMatch(
        _ match: ShiftMatch,
        currImage: CGImage,
        currLuma: LumaBuffer,
        currCoarse: LumaBuffer
    ) -> StitchUpdate {
        let dx = match.shift
        guard dx != 0 else { return .noMovement }

        if !stickyLocked && dx > 0 {
            stickyLeadingInset = match.detectedLeadingSticky
            stickyTrailingInset = match.detectedTrailingSticky
            stickyLocked = true

            if stickyTrailingInset > 0, let first = strips.first {
                let keepW = baseWidth - stickyTrailingInset
                if keepW > 0,
                   let trimmed = first.cropping(to: CGRect(x: 0, y: 0, width: keepW, height: baseHeight)),
                   let trailing = currImage.cropping(to: CGRect(x: keepW, y: 0, width: stickyTrailingInset, height: baseHeight)) {
                    strips[0] = trimmed
                    stickyTrailingImage = trailing
                }
            }
        } else if stickyTrailingInset > 0 {
            let keepW = baseWidth - stickyTrailingInset
            if let trailing = currImage.cropping(to: CGRect(x: keepW, y: 0, width: stickyTrailingInset, height: baseHeight)) {
                stickyTrailingImage = trailing
            }
        }

        let newScrollX = currentScrollOffset + dx
        lastFrame = currImage
        lastLuma = currLuma
        lastCoarseLuma = currCoarse
        currentScrollOffset = newScrollX

        if newScrollX > maxScrollOffset {
            let activeRight = baseWidth - stickyTrailingInset
            let activeWidth = max(1, activeRight - stickyLeadingInset)
            let desiredAppend = min(newScrollX - maxScrollOffset, activeWidth)

            if totalWidth + desiredAppend > configuration.maxStitchedDimension {
                return .reachedMaxSize
            }

            let cropX = activeRight - desiredAppend
            guard desiredAppend > 0,
                  cropX >= 0,
                  cropX + desiredAppend <= baseWidth,
                  let strip = currImage.cropping(to: CGRect(x: cropX, y: 0, width: desiredAppend, height: baseHeight)) else {
                return .tooFastOrMismatch
            }

            strips.append(strip)
            maxScrollOffset = newScrollX
            frameCount += 1
            return .stitched(deltaPixels: desiredAppend, totalWidth: totalWidth, totalHeight: totalHeight)
        } else {
            return .scrolledBack(offsetDelta: dx)
        }
    }

    private func matchHorizontal(
        prevLuma: LumaBuffer,
        currLuma: LumaBuffer,
        prevCoarse: LumaBuffer,
        currCoarse: LumaBuffer,
        yRange: Range<Int>
    ) -> ShiftMatch? {
        let W = baseWidth
        let (candLeft, candRight): (Int, Int)
        if stickyLocked {
            candLeft = stickyLeadingInset
            candRight = stickyTrailingInset
        } else {
            (candLeft, candRight) = detectHorizontalStickyInsets(prev: prevLuma, curr: currLuma, yRange: yRange)
        }

        let activeLeft = min(candLeft, W * 40 / 100)
        let activeRight = max(activeLeft + 32, W - min(candRight, W * 40 / 100))
        let activeWidth = activeRight - activeLeft
        guard activeWidth >= 32 else { return nil }

        let minOverlap = max(20, Int(Double(activeWidth) * configuration.minOverlapFraction))
        let maxShift = activeWidth - minOverlap
        guard maxShift >= 2 else { return nil }

        let zeroStats = evaluateHorizontalShift(
            prev: prevLuma,
            curr: currLuma,
            dx: 0,
            activeLeft: activeLeft,
            activeRight: activeRight,
            yRange: yRange,
            yStep: 2
        )
        if zeroStats.mad < 1.2 {
            return nil
        }

        let s = coarseScale
        let cLeft = activeLeft / s
        let cRight = max(cLeft + 8, min(currCoarse.width, (activeRight + s - 1) / s))
        let cYStart = yRange.lowerBound / s
        let cYEnd = max(cYStart + 4, min(currCoarse.height, yRange.upperBound / s))
        let cActiveW = cRight - cLeft
        let cMinOverlap = max(6, Int(Double(cActiveW) * configuration.minOverlapFraction))
        let cMaxShift = max(1, cActiveW - cMinOverlap)

        var candidates: [(shift: Int, mad: Double)] = []
        candidates.reserveCapacity(12)

        func insertCandidate(_ shift: Int, _ mad: Double) {
            if candidates.count < 8 {
                candidates.append((shift, mad))
                candidates.sort { $0.mad < $1.mad }
            } else if mad < candidates[candidates.count - 1].mad {
                candidates[candidates.count - 1] = (shift, mad)
                candidates.sort { $0.mad < $1.mad }
            }
        }

        for cdx in 1...cMaxShift {
            let stats = evaluateHorizontalShift(
                prev: prevCoarse,
                curr: currCoarse,
                dx: cdx,
                activeLeft: cLeft,
                activeRight: cRight,
                yRange: cYStart..<cYEnd,
                yStep: 1
            )
            if stats.stdDev >= 2.0 {
                insertCandidate(cdx, stats.mad)
            }
        }
        if currentScrollOffset > 0 {
            let maxBackCoarse = min(cMaxShift, max(1, cActiveW / 2))
            for cdx in 1...maxBackCoarse {
                let stats = evaluateHorizontalShift(
                    prev: prevCoarse,
                    curr: currCoarse,
                    dx: -cdx,
                    activeLeft: cLeft,
                    activeRight: cRight,
                    yRange: cYStart..<cYEnd,
                    yStep: 1
                )
                if stats.stdDev >= 2.0 {
                    insertCandidate(-cdx, stats.mad)
                }
            }
        }

        var bestShift = 0
        var bestMAD = Double.greatestFiniteMagnitude
        var bestNCC = -1.0
        var bestStd = 0.0
        var evaluated = Set<Int>()

        let fineRadius = s + 2
        for cand in candidates {
            let center = cand.shift * s
            let lo = max(-maxShift, center - fineRadius)
            let hi = min(maxShift, center + fineRadius)
            for dx in lo...hi where dx != 0 && !evaluated.contains(dx) {
                if dx < 0 && currentScrollOffset <= 0 { continue }
                evaluated.insert(dx)
                let stats = evaluateHorizontalShift(
                    prev: prevLuma,
                    curr: currLuma,
                    dx: dx,
                    activeLeft: activeLeft,
                    activeRight: activeRight,
                    yRange: yRange,
                    yStep: 2
                )
                guard stats.stdDev >= 2.5 else { continue }
                if stats.mad < bestMAD - 0.05 || (abs(stats.mad - bestMAD) <= 0.05 && stats.ncc > bestNCC) {
                    bestMAD = stats.mad
                    bestNCC = stats.ncc
                    bestStd = stats.stdDev
                    bestShift = dx
                }
            }
        }

        guard bestShift != 0 else { return nil }

        let refineLo = max(-maxShift, bestShift - 2)
        let refineHi = min(maxShift, bestShift + 2)
        var finalShift = bestShift
        var finalMAD = Double.greatestFiniteMagnitude
        var finalNCC = -1.0
        var finalStd = bestStd
        for dx in refineLo...refineHi where dx != 0 {
            if dx < 0 && currentScrollOffset <= 0 { continue }
            let stats = evaluateHorizontalShift(
                prev: prevLuma,
                curr: currLuma,
                dx: dx,
                activeLeft: activeLeft,
                activeRight: activeRight,
                yRange: yRange,
                yStep: 1
            )
            if stats.mad < finalMAD - 0.02 || (abs(stats.mad - finalMAD) <= 0.02 && stats.ncc > finalNCC) {
                finalMAD = stats.mad
                finalNCC = stats.ncc
                finalStd = stats.stdDev
                finalShift = dx
            }
        }

        guard finalStd >= 2.5 else { return nil }
        guard finalMAD <= configuration.maxAcceptedMAD else { return nil }
        guard finalNCC >= configuration.minAcceptedNCC || finalMAD <= 3.0 else { return nil }
        guard finalMAD < zeroStats.mad * 0.68 && (zeroStats.mad - finalMAD) > 1.5 else { return nil }

        return ShiftMatch(
            shift: finalShift,
            mad: finalMAD,
            ncc: finalNCC,
            detectedLeadingSticky: candLeft,
            detectedTrailingSticky: candRight
        )
    }

    // MARK: - Low-Level Evaluation & Sticky Detection

    private struct MatchStats {
        let mad: Double
        let ncc: Double
        let stdDev: Double
    }

    private func computeCoarseScale(width: Int, height: Int) -> Int {
        let sx = max(1, width / 96)
        let sy = max(1, height / 160)
        return max(1, min(6, min(sx, sy)))
    }

    private func verticalComparisonXRange(width: Int) -> Range<Int> {
        if width < 80 {
            return 0..<width
        }
        let left = min(6, width / 25)
        // Exclude macOS overlay scrollbar on the right (~16pt = 32px on Retina).
        let rightMargin = min(36, max(20, width / 18))
        let right = max(left + 32, width - rightMargin)
        return left..<right
    }

    private func horizontalComparisonYRange(height: Int) -> Range<Int> {
        if height < 80 {
            return 0..<height
        }
        let top = min(6, height / 25)
        let bottomMargin = min(36, max(20, height / 18))
        let bottom = max(top + 32, height - bottomMargin)
        return top..<bottom
    }

    private func sampleInteriorMAD(
        prev: LumaBuffer,
        curr: LumaBuffer,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Double {
        let w = prev.width
        let xStart = max(0, xRange.lowerBound)
        let xEnd = min(w, xRange.upperBound)
        let yStart = max(0, yRange.lowerBound)
        let yEnd = min(prev.height, yRange.upperBound)
        guard xEnd > xStart, yEnd > yStart else { return 0 }

        var sumDiff = 0
        var count = 0
        prev.pixels.withUnsafeBufferPointer { pBuf in
            curr.pixels.withUnsafeBufferPointer { cBuf in
                var y = yStart
                while y < yEnd {
                    let row = y * w
                    var x = xStart
                    while x < xEnd {
                        sumDiff += abs(Int(pBuf[row + x]) - Int(cBuf[row + x]))
                        count += 1
                        x += 2
                    }
                    y += 2
                }
            }
        }
        return count > 0 ? Double(sumDiff) / Double(count) : 0
    }

    /// Detects textured static rows at the top and bottom (sticky headers / sticky footers).
    private func detectVerticalStickyInsets(
        prev: LumaBuffer,
        curr: LumaBuffer,
        xRange: Range<Int>
    ) -> (top: Int, bottom: Int) {
        let H = prev.height
        let W = prev.width
        let xStart = xRange.lowerBound
        let xEnd = xRange.upperBound
        let span = max(1, xEnd - xStart)

        var rowDiff = [Float](repeating: 0, count: H)
        prev.pixels.withUnsafeBufferPointer { pBuf in
            curr.pixels.withUnsafeBufferPointer { cBuf in
                for y in 0..<H {
                    let row = y * W
                    var sum = 0
                    for x in xStart..<xEnd {
                        sum += abs(Int(pBuf[row + x]) - Int(cBuf[row + x]))
                    }
                    rowDiff[y] = Float(sum) / Float(span)
                }
            }
        }

        let changeThreshold: Float = 2.8
        guard let firstChanged = rowDiff.firstIndex(where: { $0 > changeThreshold }),
              let lastChanged = rowDiff.lastIndex(where: { $0 > changeThreshold }) else {
            return (0, 0)
        }

        let activity = curr.rowHorizontalActivity(xStart: xStart, xEnd: xEnd)
        let maxSticky = H * 40 / 100

        // Top sticky header: scan backward from firstChanged - 1 to drop blank whitespace padding.
        var stickyTop = 0
        if firstChanged >= 8 && firstChanged <= maxSticky {
            var texturedEnd = -1
            var texturedCount = 0
            for y in stride(from: firstChanged - 1, through: 0, by: -1) {
                if activity[y] > 2.5 {
                    if texturedEnd == -1 { texturedEnd = y }
                    texturedCount += 1
                }
            }
            if texturedEnd >= 6 && texturedCount >= 4 {
                // Include 1px border transition below textured header, capped at firstChanged.
                stickyTop = min(firstChanged, texturedEnd + 1)
            }
        }

        // Bottom sticky footer: scan forward from lastChanged + 1 to drop blank whitespace padding.
        var stickyBottom = 0
        let staticTail = H - 1 - lastChanged
        if staticTail >= 8 && staticTail <= maxSticky {
            var texturedStart = -1
            var texturedCount = 0
            for y in (lastChanged + 1)..<H {
                if activity[y] > 2.5 {
                    if texturedStart == -1 { texturedStart = y }
                    texturedCount += 1
                }
            }
            if texturedStart != -1 && (H - texturedStart) >= 6 && texturedCount >= 4 {
                stickyBottom = min(staticTail, H - texturedStart)
            }
        }

        return (stickyTop, stickyBottom)
    }

    private func detectHorizontalStickyInsets(
        prev: LumaBuffer,
        curr: LumaBuffer,
        yRange: Range<Int>
    ) -> (left: Int, right: Int) {
        let W = prev.width
        let yStart = yRange.lowerBound
        let yEnd = yRange.upperBound
        let span = max(1, yEnd - yStart)

        var colDiff = [Float](repeating: 0, count: W)
        prev.pixels.withUnsafeBufferPointer { pBuf in
            curr.pixels.withUnsafeBufferPointer { cBuf in
                for x in 0..<W {
                    var sum = 0
                    for y in yStart..<yEnd {
                        let idx = y * W + x
                        sum += abs(Int(pBuf[idx]) - Int(cBuf[idx]))
                    }
                    colDiff[x] = Float(sum) / Float(span)
                }
            }
        }

        let changeThreshold: Float = 2.8
        guard let firstChanged = colDiff.firstIndex(where: { $0 > changeThreshold }),
              let lastChanged = colDiff.lastIndex(where: { $0 > changeThreshold }) else {
            return (0, 0)
        }

        let activity = curr.columnVerticalActivity(yStart: yStart, yEnd: yEnd)
        let maxSticky = W * 40 / 100

        var stickyLeft = 0
        if firstChanged >= 8 && firstChanged <= maxSticky {
            var texturedEnd = -1
            var texturedCount = 0
            for x in stride(from: firstChanged - 1, through: 0, by: -1) {
                if activity[x] > 2.5 {
                    if texturedEnd == -1 { texturedEnd = x }
                    texturedCount += 1
                }
            }
            if texturedEnd >= 6 && texturedCount >= 4 {
                stickyLeft = min(firstChanged, texturedEnd + 1)
            }
        }

        var stickyRight = 0
        let staticTail = W - 1 - lastChanged
        if staticTail >= 8 && staticTail <= maxSticky {
            var texturedStart = -1
            var texturedCount = 0
            for x in (lastChanged + 1)..<W {
                if activity[x] > 2.5 {
                    if texturedStart == -1 { texturedStart = x }
                    texturedCount += 1
                }
            }
            if texturedStart != -1 && (W - texturedStart) >= 6 && texturedCount >= 4 {
                stickyRight = min(staticTail, W - texturedStart)
            }
        }

        return (stickyLeft, stickyRight)
    }

    private func evaluateVerticalShift(
        prev: LumaBuffer,
        curr: LumaBuffer,
        dy: Int,
        activeTop: Int,
        activeBottom: Int,
        xRange: Range<Int>,
        xStep: Int
    ) -> MatchStats {
        let w = prev.width
        let xStart = xRange.lowerBound
        let xEnd = xRange.upperBound

        let currStartY: Int
        let prevStartY: Int
        let overlapH: Int

        if dy >= 0 {
            // Downward scroll: curr[y] matches prev[y + dy]
            currStartY = activeTop
            prevStartY = activeTop + dy
            overlapH = activeBottom - activeTop - dy
        } else {
            // Upward scroll: curr[y + |dy|] matches prev[y]
            let ady = -dy
            currStartY = activeTop + ady
            prevStartY = activeTop
            overlapH = activeBottom - activeTop - ady
        }

        guard overlapH > 0, xEnd > xStart else {
            return MatchStats(mad: 255.0, ncc: -1.0, stdDev: 0.0)
        }

        var sumAbsDiff: Double = 0
        var sumA: Double = 0
        var sumB: Double = 0
        var sumAA: Double = 0
        var sumBB: Double = 0
        var sumAB: Double = 0
        var count: Int = 0

        let yStep = overlapH > 120 ? 2 : 1

        prev.pixels.withUnsafeBufferPointer { pBuf in
            curr.pixels.withUnsafeBufferPointer { cBuf in
                var i = 0
                while i < overlapH {
                    let pRow = (prevStartY + i) * w
                    let cRow = (currStartY + i) * w
                    var x = xStart
                    while x < xEnd {
                        let a = Double(pBuf[pRow + x])
                        let b = Double(cBuf[cRow + x])
                        sumAbsDiff += abs(a - b)
                        sumA += a
                        sumB += b
                        sumAA += a * a
                        sumBB += b * b
                        sumAB += a * b
                        count += 1
                        x += xStep
                    }
                    i += yStep
                }
            }
        }

        guard count > 0 else {
            return MatchStats(mad: 255.0, ncc: -1.0, stdDev: 0.0)
        }

        let n = Double(count)
        let mad = sumAbsDiff / n
        let meanA = sumA / n
        let meanB = sumB / n
        let varA = max(0.0, sumAA / n - meanA * meanA)
        let varB = max(0.0, sumBB / n - meanB * meanB)
        let stdA = sqrt(varA)
        let stdB = sqrt(varB)
        let denom = stdA * stdB
        let ncc = denom > 1e-6 ? ((sumAB / n) - meanA * meanB) / denom : 0.0

        return MatchStats(mad: mad, ncc: ncc, stdDev: min(stdA, stdB))
    }

    private func evaluateHorizontalShift(
        prev: LumaBuffer,
        curr: LumaBuffer,
        dx: Int,
        activeLeft: Int,
        activeRight: Int,
        yRange: Range<Int>,
        yStep: Int
    ) -> MatchStats {
        let w = prev.width
        let yStart = yRange.lowerBound
        let yEnd = yRange.upperBound

        let currStartX: Int
        let prevStartX: Int
        let overlapW: Int

        if dx >= 0 {
            currStartX = activeLeft
            prevStartX = activeLeft + dx
            overlapW = activeRight - activeLeft - dx
        } else {
            let adx = -dx
            currStartX = activeLeft + adx
            prevStartX = activeLeft
            overlapW = activeRight - activeLeft - adx
        }

        guard overlapW > 0, yEnd > yStart else {
            return MatchStats(mad: 255.0, ncc: -1.0, stdDev: 0.0)
        }

        var sumAbsDiff: Double = 0
        var sumA: Double = 0
        var sumB: Double = 0
        var sumAA: Double = 0
        var sumBB: Double = 0
        var sumAB: Double = 0
        var count: Int = 0

        let xStep = overlapW > 120 ? 2 : 1

        prev.pixels.withUnsafeBufferPointer { pBuf in
            curr.pixels.withUnsafeBufferPointer { cBuf in
                var y = yStart
                while y < yEnd {
                    let row = y * w
                    var i = 0
                    while i < overlapW {
                        let a = Double(pBuf[row + prevStartX + i])
                        let b = Double(cBuf[row + currStartX + i])
                        sumAbsDiff += abs(a - b)
                        sumA += a
                        sumB += b
                        sumAA += a * a
                        sumBB += b * b
                        sumAB += a * b
                        count += 1
                        i += xStep
                    }
                    y += yStep
                }
            }
        }

        guard count > 0 else {
            return MatchStats(mad: 255.0, ncc: -1.0, stdDev: 0.0)
        }

        let n = Double(count)
        let mad = sumAbsDiff / n
        let meanA = sumA / n
        let meanB = sumB / n
        let varA = max(0.0, sumAA / n - meanA * meanA)
        let varB = max(0.0, sumBB / n - meanB * meanB)
        let stdA = sqrt(varA)
        let stdB = sqrt(varB)
        let denom = stdA * stdB
        let ncc = denom > 1e-6 ? ((sumAB / n) - meanA * meanB) / denom : 0.0

        return MatchStats(mad: mad, ncc: ncc, stdDev: min(stdA, stdB))
    }
}
