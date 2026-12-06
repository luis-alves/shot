import CoreGraphics
import Foundation

/// Contiguous 8-bit grayscale pixel buffer in top-left origin row-major order.
public struct LumaBuffer: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Renders any `CGImage` into a normalized 8-bit grayscale top-left buffer.
    public init?(cgImage: CGImage) {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .none
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Downsamples the buffer by an integer factor `scale >= 1` using box averaging.
    public func downsampled(by scale: Int) -> LumaBuffer {
        guard scale > 1 else { return self }
        let newWidth = max(1, width / scale)
        let newHeight = max(1, height / scale)
        var out = [UInt8](repeating: 0, count: newWidth * newHeight)

        let area = scale * scale
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for ny in 0..<newHeight {
                    let sy0 = ny * scale
                    let dstRowOffset = ny * newWidth
                    for nx in 0..<newWidth {
                        let sx0 = nx * scale
                        var sum = 0
                        for dy in 0..<scale {
                            let rowStart = (sy0 + dy) * width + sx0
                            for dx in 0..<scale {
                                sum += Int(src[rowStart + dx])
                            }
                        }
                        dst[dstRowOffset + nx] = UInt8(sum / area)
                    }
                }
            }
        }
        return LumaBuffer(width: newWidth, height: newHeight, pixels: out)
    }

    /// Computes horizontal gradient activity (mean absolute difference between adjacent pixels)
    /// for each row within `[xStart, xEnd)`.
    public func rowHorizontalActivity(xStart: Int, xEnd: Int) -> [Float] {
        let clampedStart = max(0, min(xStart, width - 1))
        let clampedEnd = max(clampedStart + 1, min(xEnd, width))
        let span = clampedEnd - clampedStart - 1
        var activity = [Float](repeating: 0, count: height)
        guard span > 0 else { return activity }

        pixels.withUnsafeBufferPointer { buf in
            for y in 0..<height {
                let rowStart = y * width
                var sum = 0
                for x in clampedStart..<(clampedEnd - 1) {
                    sum += abs(Int(buf[rowStart + x + 1]) - Int(buf[rowStart + x]))
                }
                activity[y] = Float(sum) / Float(span)
            }
        }
        return activity
    }

    /// Computes vertical gradient activity for each column within `[yStart, yEnd)`.
    public func columnVerticalActivity(yStart: Int, yEnd: Int) -> [Float] {
        let clampedStart = max(0, min(yStart, height - 1))
        let clampedEnd = max(clampedStart + 1, min(yEnd, height))
        let span = clampedEnd - clampedStart - 1
        var activity = [Float](repeating: 0, count: width)
        guard span > 0 else { return activity }

        pixels.withUnsafeBufferPointer { buf in
            for x in 0..<width {
                var sum = 0
                for y in clampedStart..<(clampedEnd - 1) {
                    sum += abs(Int(buf[(y + 1) * width + x]) - Int(buf[y * width + x]))
                }
                activity[x] = Float(sum) / Float(span)
            }
        }
        return activity
    }
}
