import CoreGraphics
import Foundation
import ShotCore

@main
struct ScrollStitcherTestRunner {
    static func main() {
        var passed = 0
        var failed = 0

        let cases: [(String, () throws -> Void)] = [
            ("Vertical scroll exact stitching", testVerticalScrollExactStitching),
            ("Sticky header, sticky footer, and moving scrollbar", testVerticalScrollWithStickyHeaderFooterAndScrollbar),
            ("Back-scrolling does not duplicate content", testBackScrollDoesNotDuplicateContent),
            ("Static frames and blinking caret return noMovement", testStaticFrameAndBlinkReturnsNoMovement),
            ("Horizontal scroll auto-detection and stitching", testHorizontalScrollAutoDetectionAndStitching)
        ]

        for (name, test) in cases {
            do {
                try test()
                print("PASS: \(name)")
                passed += 1
            } catch {
                print("FAIL: \(name) -> \(error)")
                failed += 1
            }
        }

        print("\nSummary: \(passed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }

    struct AssertionFailure: Error, CustomStringConvertible {
        let description: String
    }

    static func expect(_ condition: Bool, _ message: String, line: Int = #line) throws {
        if !condition {
            throw AssertionFailure(description: "Line \(line): \(message)")
        }
    }

    // MARK: - Helpers

    static func makeRichCanvas(width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let band = y / 18
            for x in 0..<width {
                let colBlock = x / 24
                let h1 = ((y &* 2654435761) ^ (x &* 2246822519)) & 0xFF
                let wave = Int((sin(Double(y) * 0.043 + Double(x) * 0.017) + 1.0) * 60.0)
                let isTextLine = (y % 22 >= 5 && y % 22 <= 13) && (((x + band * 13) % 37) < 23) && (x > 16 && x < width - 28)

                let r: UInt8
                let g: UInt8
                let b: UInt8
                if isTextLine {
                    r = UInt8((30 + (band * 19 + colBlock * 7)) % 140)
                    g = UInt8((35 + (band * 29 + h1 / 4)) % 150)
                    b = UInt8((40 + (y * 3 + x)) % 160)
                } else {
                    r = UInt8(min(255, 195 + (wave / 3) + (band % 17)))
                    g = UInt8(min(255, 200 + ((h1 % 19) + (band % 13))))
                    b = UInt8(min(255, 205 + ((wave / 4) + (colBlock % 11))))
                }

                let idx = (y * width + x) * 4
                bytes[idx] = r
                bytes[idx + 1] = g
                bytes[idx + 2] = b
                bytes[idx + 3] = 255
            }
        }
        return cgImageFromRGBA(bytes: bytes, width: width, height: height)
    }

    static func cgImageFromRGBA(bytes: [UInt8], width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let data = Data(bytes) as CFData
        let provider = CGDataProvider(data: data)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    static func crop(_ image: CGImage, x: Int, y: Int, width: Int, height: Int) -> CGImage {
        image.cropping(to: CGRect(x: x, y: y, width: width, height: height))!
    }

    static func compositeStickyFrame(
        body: CGImage,
        scrollY: Int,
        viewportHeight: Int,
        header: CGImage?,
        footer: CGImage?,
        scrollbarThumbY: Int? = nil
    ) -> CGImage {
        let w = body.width
        let h = viewportHeight
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        ctx.interpolationQuality = .none

        let bodySlice = crop(body, x: 0, y: scrollY, width: w, height: h)
        ctx.draw(bodySlice, in: CGRect(x: 0, y: 0, width: w, height: h))

        if let header {
            let hh = header.height
            ctx.draw(header, in: CGRect(x: 0, y: h - hh, width: w, height: hh))
        }
        if let footer {
            let fh = footer.height
            ctx.draw(footer, in: CGRect(x: 0, y: 0, width: w, height: fh))
        }
        if let thumbY = scrollbarThumbY {
            ctx.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 0.85))
            ctx.fill(CGRect(x: w - 12, y: h - thumbY - 40, width: 8, height: 40))
        }

        return ctx.makeImage()!
    }

    static func meanPixelDiff(_ a: CGImage, _ b: CGImage, excludeRightMargin: Int = 0) throws -> Double {
        try expect(a.width == b.width, "width mismatch: \(a.width) vs \(b.width)")
        try expect(a.height == b.height, "height mismatch: \(a.height) vs \(b.height)")
        let la = LumaBuffer(cgImage: a)!
        let lb = LumaBuffer(cgImage: b)!
        var sum = 0
        var count = 0
        let xEnd = max(1, a.width - excludeRightMargin)
        for y in 0..<a.height {
            let row = y * a.width
            for x in 0..<xEnd {
                sum += abs(Int(la.pixels[row + x]) - Int(lb.pixels[row + x]))
                count += 1
            }
        }
        return Double(sum) / Double(count)
    }

    // MARK: - Tests

    static func testVerticalScrollExactStitching() throws {
        let width = 320
        let viewportH = 300
        let totalH = 920
        let canvas = makeRichCanvas(width: width, height: totalH)

        let stitcher = ScrollStitcher()
        let offsets = [0, 14, 72, 165, 310, 440, 560, 620]

        for (i, y) in offsets.enumerated() {
            let frame = crop(canvas, x: 0, y: y, width: width, height: viewportH)
            let update = stitcher.processFrame(frame)
            if i == 0 {
                try expect(update == .initialized(width: width, height: viewportH), "Expected initialized, got \(update)")
            } else {
                let expectedDelta = y - offsets[i - 1]
                let expected = StitchUpdate.stitched(deltaPixels: expectedDelta, totalWidth: width, totalHeight: viewportH + y)
                try expect(update == expected, "Step \(i): expected \(expected), got \(update)")
            }
        }

        try expect(stitcher.axis == .vertical, "Expected vertical axis")
        try expect(stitcher.totalWidth == width, "Width mismatch")
        try expect(stitcher.totalHeight == totalH, "Height mismatch")

        let finalImage = stitcher.renderFinalImage()!
        let diff = try meanPixelDiff(finalImage, canvas)
        try expect(diff < 0.5, "Mean pixel diff too high: \(diff)")
    }

    static func testVerticalScrollWithStickyHeaderFooterAndScrollbar() throws {
        let width = 360
        let viewportH = 340
        let headerH = 44
        let footerH = 32
        let bodyH = 900

        let bodyCanvas = makeRichCanvas(width: width, height: bodyH)
        let headerCanvas = makeRichCanvas(width: width, height: headerH)
        let footerCanvas = makeRichCanvas(width: width, height: footerH)

        let stitcher = ScrollStitcher()
        let offsets = [0, 60, 140, 240, 350]

        for (i, y) in offsets.enumerated() {
            let thumbY = 48 + (i * 42)
            let frame = compositeStickyFrame(
                body: bodyCanvas,
                scrollY: y,
                viewportHeight: viewportH,
                header: headerCanvas,
                footer: footerCanvas,
                scrollbarThumbY: thumbY
            )
            let update = stitcher.processFrame(frame)
            if i == 0 {
                try expect(update == .initialized(width: width, height: viewportH), "Expected init")
            } else {
                let expectedDelta = y - offsets[i - 1]
                let expected = StitchUpdate.stitched(deltaPixels: expectedDelta, totalWidth: width, totalHeight: viewportH + y)
                try expect(update == expected, "Sticky step \(i): expected \(expected), got \(update)")
            }
        }

        try expect(stitcher.stickyLeadingInset >= headerH - 2, "stickyTop \(stitcher.stickyLeadingInset) < \(headerH - 2)")
        try expect(stitcher.stickyTrailingInset >= footerH - 2, "stickyBottom \(stitcher.stickyTrailingInset) < \(footerH - 2)")
        try expect(stitcher.totalHeight == viewportH + 350, "Total height mismatch: \(stitcher.totalHeight)")

        let finalImage = stitcher.renderFinalImage()!
        let topOut = crop(finalImage, x: 0, y: 0, width: width, height: headerH)
        let bottomOut = crop(finalImage, x: 0, y: finalImage.height - footerH, width: width, height: footerH)
        try expect(try meanPixelDiff(topOut, headerCanvas, excludeRightMargin: 16) < 1.0, "Header diff too high")
        try expect(try meanPixelDiff(bottomOut, footerCanvas, excludeRightMargin: 16) < 1.0, "Footer diff too high")

        let middleH = finalImage.height - headerH - footerH
        let middleOut = crop(finalImage, x: 0, y: headerH, width: width, height: middleH)
        let expectedMiddle = crop(bodyCanvas, x: 0, y: headerH, width: width, height: middleH)
        let midDiff = try meanPixelDiff(middleOut, expectedMiddle, excludeRightMargin: 16)
        try expect(midDiff < 1.0, "Middle diff too high: \(midDiff)")
    }

    static func testBackScrollDoesNotDuplicateContent() throws {
        let width = 300
        let viewportH = 260
        let canvas = makeRichCanvas(width: width, height: 700)
        let stitcher = ScrollStitcher()

        try expect(stitcher.processFrame(crop(canvas, x: 0, y: 0, width: width, height: viewportH)) == .initialized(width: width, height: viewportH), "Init failed")
        try expect(stitcher.processFrame(crop(canvas, x: 0, y: 90, width: width, height: viewportH)) == .stitched(deltaPixels: 90, totalWidth: width, totalHeight: 350), "Forward 90 failed")
        let back1 = stitcher.processFrame(crop(canvas, x: 0, y: 50, width: width, height: viewportH))
        try expect(back1 == .scrolledBack(offsetDelta: -40), "Expected scrolledBack(-40), got \(back1)")
        try expect(stitcher.totalHeight == 350, "Height changed on backscroll")
        let back2 = stitcher.processFrame(crop(canvas, x: 0, y: 70, width: width, height: viewportH))
        try expect(back2 == .scrolledBack(offsetDelta: 20), "Expected scrolledBack(20), got \(back2)")
        try expect(stitcher.totalHeight == 350, "Height changed on re-scroll")
        let fwd = stitcher.processFrame(crop(canvas, x: 0, y: 160, width: width, height: viewportH))
        try expect(fwd == .stitched(deltaPixels: 70, totalWidth: width, totalHeight: 420), "Expected stitched(70), got \(fwd)")

        let finalImage = stitcher.renderFinalImage()!
        let expected = crop(canvas, x: 0, y: 0, width: width, height: 420)
        try expect(try meanPixelDiff(finalImage, expected) < 0.5, "Backscroll final diff too high")
    }

    static func testStaticFrameAndBlinkReturnsNoMovement() throws {
        let width = 300
        let viewportH = 260
        let canvas = makeRichCanvas(width: width, height: 400)
        let frame0 = crop(canvas, x: 0, y: 0, width: width, height: viewportH)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = CGContext(data: nil, width: width, height: viewportH, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo)!
        ctx.draw(frame0, in: CGRect(x: 0, y: 0, width: width, height: viewportH))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 120, y: 120, width: 2, height: 18))
        let frameBlink = ctx.makeImage()!

        let stitcher = ScrollStitcher()
        try expect(stitcher.processFrame(frame0) == .initialized(width: width, height: viewportH), "Init failed")
        try expect(stitcher.processFrame(frame0) == .noMovement, "Identical frame should be noMovement")
        try expect(stitcher.processFrame(frameBlink) == .noMovement, "Blink frame should be noMovement")
        try expect(stitcher.totalHeight == viewportH, "Height should stay unchanged")
    }

    static func testHorizontalScrollAutoDetectionAndStitching() throws {
        let viewportW = 300
        let height = 240
        let totalW = 720
        let canvas = makeRichCanvas(width: totalW, height: height)

        let stitcher = ScrollStitcher()
        let xOffsets = [0, 80, 190, 310, 420]

        for (i, x) in xOffsets.enumerated() {
            let frame = crop(canvas, x: x, y: 0, width: viewportW, height: height)
            let update = stitcher.processFrame(frame)
            if i == 0 {
                try expect(update == .initialized(width: viewportW, height: height), "Init failed")
            } else {
                let expectedDelta = x - xOffsets[i - 1]
                let expected = StitchUpdate.stitched(deltaPixels: expectedDelta, totalWidth: viewportW + x, totalHeight: height)
                try expect(update == expected, "Horizontal step \(i): expected \(expected), got \(update)")
            }
        }

        try expect(stitcher.axis == .horizontal, "Expected horizontal axis")
        let finalImage = stitcher.renderFinalImage()!
        let diff = try meanPixelDiff(finalImage, canvas)
        try expect(diff < 0.5, "Horizontal final diff too high: \(diff)")
    }
}
