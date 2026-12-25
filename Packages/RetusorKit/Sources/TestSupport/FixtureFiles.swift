import CoreImage
import Edits
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photos written on the spot, since real ones are neither small nor known pixel by pixel.
public enum FixtureFiles {
    /// A new empty folder, for one test.
    public static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "RetusorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private static let context = CIContext(options: [.workingFormat: CIFormat.RGBAf, .workingColorSpace: linear])

    // MARK: RAW

    public static func bayerDNG(at url: URL, steps: Int = 16) throws {
        try bayerDNG(at: url, levels: (0..<steps).map { Double($0) / Double(steps - 1) })
    }

    /// What a camera's sensor sees of gray stripes, one for each of `levels` of light: RGGB, 16 bits.
    public static func bayerDNG(at url: URL, levels: [Double], size: PixelSize = PixelSize(width: 512, height: 384), orientation: UInt16 = 1,
                                toneCurve: [Float]? = nil) throws {
        let width = size.width, height = size.height, black = 512.0, white = 16383.0, neutral = [0.5, 1, 0.6]
        // Every other row is the same.
        let rows = (0..<2).map { y in
            (0..<width).reduce(into: Data(capacity: width * 2)) { row, x in
                let filter = y == 0 && x % 2 == 0 ? 0 : y == 1 && x % 2 == 1 ? 2 : 1
                let light = levels[min(levels.count - 1, x * levels.count / width)]
                row.append(little: UInt16((black + (white - black) * light * neutral[filter]).rounded()))
            }
        }
        var pixels = Data(capacity: width * height * 2)
        for y in 0..<height { pixels.append(rows[y % 2]) }
        let cameraFromXYZ = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]
        func short(_ values: UInt16...) -> Data { values.reduce(into: Data()) { $0.append(little: $1) } }
        func long(_ value: UInt32) -> Data { var data = Data(); data.append(little: value); return data }
        func ratios(_ values: [Double]) -> Data {
            values.reduce(into: Data()) { $0.append(little: Int32(($1 * 10000).rounded())); $0.append(little: UInt32(10000)) }
        }
        // Tag, type, count, value; in the order of their numbers.
        var tags: [(UInt16, UInt16, UInt32, Data?)] = [
            (254, 4, 1, long(0)), (256, 4, 1, long(UInt32(width))), (257, 4, 1, long(UInt32(height))), (258, 3, 1, short(16)),
            (259, 3, 1, short(1)), (262, 3, 1, short(32803)), (271, 2, 8, Data("Retusor\0".utf8)), (272, 2, 8, Data("Fixture\0".utf8)),
            (273, 4, 1, nil), (274, 3, 1, short(orientation)), (277, 3, 1, short(1)), (278, 4, 1, long(UInt32(height))),
            (279, 4, 1, long(UInt32(pixels.count))), (284, 3, 1, short(1)), (33421, 3, 2, short(2, 2)), (33422, 1, 4, Data([0, 1, 1, 2])),
            (50706, 1, 4, Data([1, 4, 0, 0])), (50707, 1, 4, Data([1, 1, 0, 0])), (50708, 2, 16, Data("Retusor Fixture\0".utf8)),
            (50714, 3, 1, short(UInt16(black))), (50717, 3, 1, short(UInt16(white))),
            (50721, 10, 9, ratios(cameraFromXYZ.enumerated().map { $1 * neutral[$0 / 3] })), (50728, 5, 3, ratios(neutral)), (50778, 3, 1, short(21)),
        ]
        if let toneCurve { tags.append((50940, 11, UInt32(toneCurve.count), toneCurve.reduce(into: Data()) { $0.append(little: $1.bitPattern) })) }
        let extra = 8 + 2 + 12 * tags.count + 4
        var values = Data()
        var places: [Int?] = []
        for (_, _, _, value) in tags {
            guard let value, value.count > 4 else { places.append(nil); continue }
            if values.count % 2 == 1 { values.append(0) }
            places.append(extra + values.count)
            values.append(value)
        }
        if values.count % 2 == 1 { values.append(0) }
        var file = Data("II*\0".utf8) + long(8) + short(UInt16(tags.count))
        for (tag, place) in zip(tags, places) {
            file += short(tag.0, tag.1) + long(tag.2)
            if let place { file += long(UInt32(place)) } else if let value = tag.3 { file += value + Data(count: 4 - value.count) } else { file += long(UInt32(extra + values.count)) }
        }
        try (file + long(0) + values + pixels).write(to: url)
    }

    // MARK: Pictures

    private static func gray(_ value: CGFloat, _ rect: CGRect) -> CIImage {
        CIImage(color: CIColor(red: value, green: value, blue: value, colorSpace: linear)!).cropped(to: rect)
    }

    /// 1024 by 512 with an HDR gain map. The left half is 0.5, the right one 1 and in HDR 4.
    public static func gainMapPhoto(at url: URL, type: UTType, orientation: CGImagePropertyOrientation = .up) throws {
        let left = CGRect(x: 0, y: 0, width: 512, height: 512), right = left.offsetBy(dx: 512, dy: 0)
        let properties = [kCGImagePropertyOrientation as String: orientation.rawValue]
        let base = gray(1, right).composited(over: gray(0.5, left)).settingProperties(properties), bright = gray(4, right).composited(over: gray(0.5, left))
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        if type == .heic {
            try context.writeHEIFRepresentation(of: base, to: url, format: .RGBA8, colorSpace: space, options: [.hdrImage: bright])
        } else {
            try context.writeJPEGRepresentation(of: base, to: url, colorSpace: space, options: [.hdrImage: bright])
        }
    }

    /// 1024 by 16, 16 bits: a ramp in sRGB's own scale. With alpha, the lower half is half transparent.
    public static func png16(at url: URL, alpha: Bool) throws {
        let width = 1024, height = 16, channels = 4
        var pixels = [UInt16](repeating: 0, count: width * height * channels)
        for y in 0..<height {
            for x in 0..<width {
                let opacity = alpha && y >= height / 2 ? 0.5 : 1, value = UInt16((Double(x) / 1023 * 65535 * opacity).rounded())
                for channel in 0..<3 { pixels[(y * width + x) * channels + channel] = value }
                pixels[(y * width + x) * channels + 3] = UInt16((65535 * opacity).rounded())
            }
        }
        let info = CGBitmapInfo.byteOrder16Little.rawValue | (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
        let context = pixels.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * channels * 2,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
        }
        try write(context!, to: url, type: .png)
    }

    /// One color all over, saved in a color space of its own.
    public static func flat(at url: URL, type: UTType, size: PixelSize, color: CGColor, space: CFString) throws {
        let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        try write(context.makeImage()!, to: url, type: type)
    }

    public static func write(_ image: CGImage, to url: URL, type: UTType, properties: [CFString: Any] = [:]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

private extension Data {
    mutating func append(little value: some FixedWidthInteger) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
