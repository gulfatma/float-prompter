import UIKit
import CoreMedia
import CoreVideo

/// One word (or run) on a line.
struct Run {
    let text: String
    let highlight: Bool
    let width: CGFloat
}

/// Lays out the script into lines and draws one frame of the prompter.
/// Everything is drawn in a fixed "logical" frame of 960 x 540 (as the reader sees it).
struct PrompterLayout {
    static let LW: CGFloat = 960
    static let LH: CGFloat = 540
    static let yellow = UIColor(red: 1.0, green: 0.824, blue: 0.247, alpha: 1)

    let lines: [[Run]]
    let words: Int
    let linesVisible: Double
    let padY: CGFloat = 26
    let padX: CGFloat = 44
    let lineHeight: CGFloat
    let fontSize: CGFloat
    let spaceWidth: CGFloat

    static func font(_ highlight: Bool, _ size: CGFloat) -> UIFont {
        .systemFont(ofSize: size, weight: highlight ? .bold : .semibold)
    }

    init(text: String, linesVisible: Double) {
        self.linesVisible = max(1, linesVisible)
        let lh = (Self.LH - 2 * 26) / CGFloat(self.linesVisible)
        lineHeight = lh
        fontSize = (lh * 0.6).rounded()
        let normal = Self.font(false, fontSize)
        spaceWidth = (" " as NSString).size(withAttributes: [.font: normal]).width
        let maxW = Self.LW - 2 * 44

        var out: [[Run]] = []
        var hl = false
        var count = 0
        let paragraphs = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        for para in paragraphs {
            var toks: [(String, Bool)] = []
            for (i, part) in para.components(separatedBy: "**").enumerated() {
                if i > 0 { hl.toggle() }
                for w in part.split(whereSeparator: { $0.isWhitespace }) {
                    toks.append((String(w), hl))
                }
            }
            if toks.isEmpty {
                if let last = out.last, !last.isEmpty { out.append([]) }
                continue
            }
            count += toks.count
            var line: [Run] = []
            var width: CGFloat = 0
            for (w, h) in toks {
                let ww = (w as NSString).size(withAttributes: [.font: Self.font(h, fontSize)]).width
                let add = (line.isEmpty ? 0 : spaceWidth) + ww
                if !line.isEmpty && width + add > maxW {
                    out.append(line)
                    line = []
                    width = 0
                }
                width += (line.isEmpty ? 0 : spaceWidth) + ww
                line.append(Run(text: w, highlight: h, width: ww))
            }
            if !line.isEmpty { out.append(line) }
        }
        while let last = out.last, last.isEmpty { out.removeLast() }
        lines = out
        words = count
    }

    // MARK: drawing

    /// Draws one frame. Context must be UIKit-style (origin top-left) and pushed with UIGraphicsPushContext.
    func draw(in ctx: CGContext, t: Double, timing: Timing, playing: Bool, mirror: Bool,
              background: UIColor = .black) {
        let LW = Self.LW, LH = Self.LH
        ctx.clear(CGRect(x: 0, y: 0, width: LW, height: LH))
        ctx.setFillColor(background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: LW, height: LH))

        ctx.saveGState()
        if mirror {
            ctx.translateBy(x: LW, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }

        if t < 0.01 && !playing {
            drawCentered("▶  Tap play to start", font: .systemFont(ofSize: 60, weight: .bold),
                         color: Self.yellow, centerY: LH / 2 - 36)
            drawCentered(timing.countdown > 0 ? "\(Int(timing.countdown)) sec countdown" : "No countdown",
                         font: .systemFont(ofSize: 34, weight: .medium), color: .lightGray, centerY: LH / 2 + 46)
        } else if t < timing.countdown {
            let n = Int(ceil(timing.countdown - t))
            drawCentered("\(n)", font: .systemFont(ofSize: 260, weight: .bold), color: Self.yellow, centerY: LH / 2)
        } else {
            let off = CGFloat(max(0, t - timing.start) * timing.pps)
            let first = max(0, Int(off / lineHeight) - 1)
            let last = min(lines.count, first + Int(ceil(linesVisible)) + 3)
            let textH = Self.font(false, fontSize).lineHeight
            if first < last {
                for i in first..<last {
                    let line = lines[i]
                    if line.isEmpty { continue }
                    let top = padY + CGFloat(i) * lineHeight - off
                    if top < -lineHeight || top > LH { continue }
                    let y = top + (lineHeight - textH) / 2
                    var w: CGFloat = 0
                    for (j, r) in line.enumerated() { w += r.width + (j > 0 ? spaceWidth : 0) }
                    var x = (LW - w) / 2
                    for r in line {
                        let attrs: [NSAttributedString.Key: Any] = [
                            .font: Self.font(r.highlight, fontSize),
                            .foregroundColor: r.highlight ? Self.yellow : UIColor.white,
                        ]
                        (r.text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
                        x += r.width + spaceWidth
                    }
                }
            }
            if off > CGFloat(lines.count) * lineHeight {
                drawCentered("— End —", font: .systemFont(ofSize: 44, weight: .semibold), color: .gray, centerY: LH / 2)
            }
            // reading marker
            let my = padY + lineHeight / 2
            ctx.setFillColor(Self.yellow.cgColor)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 8, y: my - 14))
            ctx.addLine(to: CGPoint(x: 24, y: my))
            ctx.addLine(to: CGPoint(x: 8, y: my + 14))
            ctx.closePath()
            ctx.fillPath()
        }
        ctx.restoreGState()

        // soft fade at the bottom edge
        let colors = [background.withAlphaComponent(0).cgColor, background.cgColor] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: LH - 70), end: CGPoint(x: 0, y: LH), options: [])
        }

        if !playing && t > 0.01 && t < timing.total - 0.05 {
            let s = "❚❚ PAUSED" as NSString
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 26, weight: .bold),
                                                     .foregroundColor: UIColor(white: 1, alpha: 0.75)]
            let size = s.size(withAttributes: a)
            let r = CGRect(x: LW - size.width - 36, y: 14, width: size.width + 24, height: size.height + 8)
            ctx.setFillColor(UIColor(white: 0, alpha: 0.7).cgColor)
            ctx.fill(r)
            s.draw(at: CGPoint(x: r.minX + 12, y: r.minY + 4), withAttributes: a)
        }
    }

    private func drawCentered(_ text: String, font: UIFont, color: UIColor, centerY: CGFloat) {
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let s = text as NSString
        let size = s.size(withAttributes: a)
        s.draw(at: CGPoint(x: (Self.LW - size.width) / 2, y: centerY - size.height / 2), withAttributes: a)
    }
}

/// Time line of one run: countdown, short hold, scrolling, end.
struct Timing {
    let countdown: Double
    let hold: Double
    let speak: Double
    let pps: Double      // points per second of scrolling
    let start: Double    // time when scrolling starts
    let total: Double

    init(layout: PrompterLayout, settings: PrompterSettings) {
        countdown = Double(settings.countdown)
        hold = 0.5
        speak = max(2, Double(layout.words) / max(30, settings.wpm) * 60)
        let height = Double(layout.lines.count) * Double(layout.lineHeight)
        pps = height / speak
        start = countdown + hold
        total = start + speak + 1.5
    }
}

/// Turns drawings into sample buffers for AVSampleBufferDisplayLayer.
final class FrameMaker {
    private var pool: CVPixelBufferPool?
    private var poolW = 0
    private var poolH = 0
    private var format: CMVideoFormatDescription?

    func make(width: Int, height: Int, draw: (CGContext) -> Void) -> CMSampleBuffer? {
        if pool == nil || poolW != width || poolH != height {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &p)
            pool = p
            poolW = width
            poolH = height
            format = nil
        }
        guard let pool else { return nil }
        var pbOut: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOut) == kCVReturnSuccess,
              let pb = pbOut else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb),
                               width: width, height: height, bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                               space: space,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            // UIKit-style coordinates (origin top-left)
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            draw(ctx)
            UIGraphicsPopContext()
        }
        CVPixelBufferUnlockBaseAddress(pb, [])

        if format == nil {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &f)
            format = f
        }
        guard let format else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sbOut: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                       formatDescription: format, sampleTiming: &timing,
                                                       sampleBufferOut: &sbOut) == noErr,
              let sb = sbOut else { return nil }

        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(arr) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }
}
