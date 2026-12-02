// 앱 아이콘(Resources/AppIcon.icns)을 그린다. 아이콘 디자인을 바꿀 때만 다시 실행한다.
//
//   swift scripts/make-icon.swift <출력 iconset 디렉터리>
//   iconutil -c icns <iconset 디렉터리> -o Resources/AppIcon.icns
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "AppIcon.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func draw(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(pixels)

    // macOS 아이콘 격자: 1024 기준 824 크기의 둥근 사각형, 바깥 여백 100.
    let inset = s * 100 / 1024
    let body = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let shape = NSBezierPath(roundedRect: body, xRadius: s * 185 / 1024, yRadius: s * 185 / 1024)
    NSGradient(colors: [
        NSColor(calibratedRed: 0.13, green: 0.16, blue: 0.24, alpha: 1),
        NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.14, alpha: 1),
    ])!.draw(in: shape, angle: -90)

    // 막대 4개. 마지막 막대(오늘)만 강조색이다.
    let heights: [CGFloat] = [0.34, 0.58, 0.44, 0.80]
    let plot = body.insetBy(dx: body.width * 0.20, dy: body.height * 0.22)
    let gap = plot.width * 0.09
    let barWidth = (plot.width - gap * CGFloat(heights.count - 1)) / CGFloat(heights.count)
    for (index, height) in heights.enumerated() {
        let rect = NSRect(
            x: plot.minX + CGFloat(index) * (barWidth + gap), y: plot.minY,
            width: barWidth, height: plot.height * height
        )
        let isLast = index == heights.count - 1
        (isLast
            ? NSColor(calibratedRed: 0.36, green: 0.62, blue: 1.0, alpha: 1)
            : NSColor(calibratedWhite: 1, alpha: 0.55)).setFill()
        NSBezierPath(roundedRect: rect, xRadius: barWidth * 0.22, yRadius: barWidth * 0.22).fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try draw(pixels: points).write(to: output.appending(path: "icon_\(points)x\(points).png"))
    try draw(pixels: points * 2).write(to: output.appending(path: "icon_\(points)x\(points)@2x.png"))
}
print("wrote \(output.path)")
