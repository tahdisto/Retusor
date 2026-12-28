// Lays out the window that opens with the disk image: draws its background and writes down how Finder shows it.
//
//     swiftc -O -swift-version 5 tools/disk-image/window.swift -o /tmp/window
//     /tmp/window <the folder the disk image is made from> <the disk's name>
//
// scripts/package.sh calls it. Finder keeps the look of a folder in the hidden file .DS_Store. Asking Finder to set it needs a
// permission and someone logged in, so the file is written here, in the format that https://github.com/dmgbuild/ds_store reads.
import AppKit
import ImageIO
import simd
import UniformTypeIdentifiers

// MARK: The layout, in points from the upper left of the window's content

let size = (width: 660, height: 440), titleBar = 32
let icons = [("Retusor.app", 173, 174), ("Applications", 487, 174)]
let picture = ".background.tiff"
/// Below the window, for those who have Finder show hidden files.
let hidden = [(picture, 173, 640), (".VolumeIcon.icns", 330, 640), (".DS_Store", 487, 640)]

// MARK: Bytes

extension Data {
    mutating func add(_ value: UInt32) { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    mutating func add(_ value: UInt16) { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    mutating func add(_ text: String) { append(contentsOf: text.utf8) }
    mutating func add(utf16 text: String) { text.utf16.forEach { add($0) } }
    mutating func pad(to count: Int) { append(Data(count: count - self.count)) }
}

/// An alias of the picture, as Finder knew them before there were bookmarks. The system's own would tell where the disk image was
/// made. By its names alone it's found as well, if `ș` is written as `s` and a comma.
func alias(of file: String, on disk: String) -> Data {
    let disk = disk.decomposedStringWithCanonicalMapping
    func short(_ text: String, _ count: Int) -> Data {
        var data = Data([UInt8(text.utf8.count)])
        data.add(text)
        data.pad(to: count)
        return data
    }
    var data = Data()
    data.add(UInt32(0))
    data.add(UInt16(0)) // How long it is, once that's known.
    data.add(UInt16(2)) // The version.
    data.add(UInt16(0)) // A file.
    data.append(short(disk, 28))
    data.add(UInt32(0)) // When the disk was made.
    data.add("H+")
    data.add(UInt16(5)) // It can be ejected.
    data.add(UInt32(0)) // The folder's number.
    data.append(short(file, 64))
    data.append(Data(count: 16)) // The file's number, date, type and creator.
    data.add(UInt32.max) // No way from one to the other.
    data.append(Data(count: 16))
    func note(_ tag: UInt16, _ value: Data) {
        data.add(tag)
        data.add(UInt16(value.count))
        data.append(value)
        if value.count % 2 == 1 { data.append(0) }
    }
    func counted(_ text: String) -> Data {
        var data = Data()
        data.add(UInt16(text.utf16.count))
        data.add(utf16: text)
        return data
    }
    note(0, Data(disk.utf8)) // The folder it's in.
    note(2, Data("\(disk):\(file)".utf8))
    note(14, counted(file))
    note(15, counted(disk))
    note(18, Data("/\(file)".utf8))
    note(19, Data("/Volumes/\(disk)".utf8))
    note(.max, Data())
    data.replaceSubrange(4..<6, with: [UInt8(data.count >> 8), UInt8(data.count & 255)])
    return data
}

// MARK: .DS_Store

struct Record {
    var name: String, code: String, type: String, value: Data

    static func blob(_ name: String, _ code: String, _ value: Data) -> Record {
        var data = Data()
        data.add(UInt32(value.count))
        return Record(name: name, code: code, type: "blob", value: data + value)
    }
    static func list(_ code: String, _ value: [String: Any]) throws -> Record {
        blob(".", code, try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0))
    }
    var bytes: Data {
        var data = Data()
        data.add(UInt32(name.utf16.count))
        data.add(utf16: name)
        data.add(code)
        data.add(type)
        return data + value
    }
}

/// The file is a disk of its own with blocks of 2ⁿ bytes. This one has four: its header, what is where, the root of the tree, and
/// the tree's only leaf with all the records.
func store(_ records: [Record]) -> Data {
    let sorted = records.sorted { ($0.name.lowercased(), $0.code) < ($1.name.lowercased(), $1.code) }
    var leaf = Data()
    leaf.add(UInt32(0))
    leaf.add(UInt32(sorted.count))
    sorted.forEach { leaf.append($0.bytes) }
    precondition(leaf.count <= 0x1000, "The records need more than one leaf")
    leaf.pad(to: 0x1000)

    var tree = Data()
    for value in [2, 0, UInt32(sorted.count), 1, 0x1000] { tree.add(value) } // The leaf's block, levels above it, records, leaves, their size.
    tree.pad(to: 0x20)

    var map = Data()
    // Where the blocks are, and in the lowest bits which power of two their size is.
    let blocks: [UInt32] = [0x800 | 11, 0x20 | 5, 0x1000 | 12]
    map.add(UInt32(blocks.count))
    map.add(UInt32(0))
    blocks.forEach { map.add($0) }
    map.pad(to: 8 + 256 * 4)
    map.add(UInt32(1))
    map.append(4)
    map.add("DSDB")
    map.add(UInt32(1))
    // What's free, by size. All of it together is 2 GB, most of it past the end of the file.
    for power in 0..<32 {
        let isFree = (6...10).contains(power) || (13...30).contains(power)
        map.add(UInt32(isFree ? 1 : 0))
        if isFree { map.add(UInt32(1) << UInt32(power)) }
    }
    map.pad(to: 0x800)

    var file = Data()
    file.add(UInt32(1))
    file.add("Bud1")
    for value: UInt32 in [0x800, 0x800, 0x800, 0x100C, 0x87, 0x200B, 0] { file.add(value) }
    file.append(tree)
    file.pad(to: 4 + 0x800)
    file.append(map)
    file.append(leaf)
    return file
}

func window(on disk: String) throws -> Data {
    var records = [
        // `y` counts from the bottom of the screen. Finder moves the window to where it fits.
        try Record.list("bwsp", ["WindowBounds": "{{200, 400}, {\(size.width), \(size.height + titleBar)}}", "SidebarWidth": 180, "ShowSidebar": false, "ContainerShowSidebar": false,
                                 "ShowToolbar": false, "ShowTabView": false, "ShowPathbar": false, "ShowStatusBar": false, "PreviewPaneVisibility": false]),
        // Finder passes over all of this if the color is missing, though the picture covers it.
        try Record.list("icvp", ["viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": alias(of: picture, on: disk),
                                 "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0, "arrangeBy": "none", "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0,
                                 "iconSize": 128.0, "textSize": 13.0, "labelOnBottom": true, "showIconPreview": false, "showItemInfo": false, "scrollPositionX": 0.0, "scrollPositionY": 0.0]),
        Record(name: ".", code: "vSrn", type: "long", value: Data([0, 0, 0, 1])),
        // Icons, whatever someone's Finder shows by default.
        Record(name: ".", code: "vstl", type: "type", value: Data("icnv".utf8)),
    ]
    for (name, x, y) in icons + hidden {
        var position = Data()
        for value in [UInt32(x), UInt32(y), 0xFFFFFFFF, 0xFFFF0000] { position.add(value) }
        records.append(.blob(name, "Iloc", position))
    }
    return store(records)
}

// MARK: The picture: two frames of a film on a light table

typealias V2 = SIMD2<Double>
typealias V3 = SIMD3<Double>
/// Larger than the window, which can be made larger too. Past the picture Finder shows white.
let canvas = (width: 1280, height: 800)
let space = CGColorSpace(name: CGColorSpace.displayP3)!
func hex(_ h: Int) -> V3 { V3(Double(h >> 16 & 255), Double(h >> 8 & 255), Double(h & 255)) / 255 }
func mix(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * min(1, max(0, t)) }
func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }

// 35 mm film as in the app's icon. The gap between two frames is in the middle of the window, and the film ends past its right side.
let middle = V2(Double(size.width) / 2, 185), height = 290.0, mm = height / 35, end = 1190.0
let frame = 36 * mm, gap = 2 * mm, pitch = 4.75 * mm

/// The evening of the icon, faded, as Finder writes the names in black on every picture.
func evening(_ x: Double, _ y: Double) -> V3 {
    let sky = [(0, 0x0A1FB8), (0.22, 0x1557F2), (0.42, 0x9A62FF), (0.56, 0xFF5FB4), (0.72, 0xFF8A4C), (0.88, 0xFFC24A), (1, 0xFFE08A)]
    let at = y + 0.05 * sin(x * 5 + 0.6)
    var c = hex(sky[0].1)
    for (a, b) in zip(sky, sky.dropFirst()) where at > a.0 { c = mix(hex(a.1), hex(b.1), smooth(a.0, b.0, at)) }
    let hill = 0.80 + 0.045 * sin(x * 6.5 + 1) + 0.02 * sin(x * 15)
    c = mix(c, mix(hex(0x5A1E8C), hex(0x2A0F5E), (y - hill) / 0.2), smooth(hill - 0.005, hill + 0.005, y))
    return mix(c, hex(0xFFF8F0), 0.64)
}

func table(_ p: V2) -> V3 {
    let far = simd_length((p - V2(330, 200)) / V2(460, 330))
    let c = mix(mix(hex(0xFFFEFA), hex(0xEFEAE2), smooth(0, 1, far)), V3(1, 1, 1), smooth(1, 1.7, far))
    // The film's shadow.
    let past = V2(p.x - end - 2, abs(p.y - middle.y - 4) - height / 2), away = simd_length(simd_max(past, V2(0, 0))) + min(0, max(past.x, past.y))
    return mix(c, hex(0x6A5646), 0.42 * (1 - smooth(-10, 13, away)))
}

func color(_ p: V2) -> V3 {
    let s = p.x - middle.x, v = p.y - middle.y, edge = min(height / 2 - abs(v), end - p.x)
    guard edge >= 0 else { return table(p) }
    // The perforations.
    let row = height / 2 - abs(v) - 3.4 * mm, half = V2(1.98, 2.8) * mm / 2, corner = 0.5 * mm
    let hole = V2(abs((s / pitch - 0.5 - (s / pitch - 0.5).rounded()) * pitch), abs(row))
    let inside = simd_length(simd_max(hole - half + corner, V2(0, 0))) - corner
    if inside < 0, hole.x < half.x, hole.y < half.y { return mix(table(V2(p.x, -200)), hex(0xB08A6A), 0.35 * exp(-pow(((v < 0 ? row : -row) + half.y) / 5, 2))) }
    var c = mix(hex(0xE8A06A), hex(0xD98B54), 0.5 + 0.5 * sin(s / 190 + 0.8))
    let place = (s - gap / 2) / (frame + gap), index = place.rounded(.down), x = (place - index) * (frame + gap) / frame
    if abs(v) < 12 * mm, x < 1 { c = evening((x + index) * 0.62 + 0.62, (v / (24 * mm) + 0.5) * 0.88) }
    // Light catches every cut edge.
    return mix(c, hex(0xFFE9CF), 0.85 * (1 - smooth(0.5, 1.6, min(edge, max(0, inside)))))
}

func draw(_ scale: Int) -> CGImage {
    let w = canvas.width * scale, h = canvas.height * scale, samples = 3
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    nonisolated(unsafe) let to = context.data!.assumingMemoryBound(to: UInt8.self)
    DispatchQueue.concurrentPerform(iterations: h) { y in
        for x in 0..<w {
            var sum = V3()
            for i in 0..<samples * samples {
                sum += color((V2(Double(x), Double(y)) + (V2(Double(i % samples), Double(i / samples)) + 0.5) / Double(samples)) / Double(scale))
            }
            sum = simd_clamp(sum / Double(samples * samples), V3(), V3(1, 1, 1)) * 255
            for k in 0..<3 { to[(y * w + x) * 4 + k] = UInt8(sum[k].rounded()) }
        }
    }
    context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    context.translateBy(x: 0, y: -CGFloat(canvas.height))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    func ink(_ h: Int, _ alpha: Double = 1) -> NSColor { let c = hex(h); return NSColor(displayP3Red: c.x, green: c.y, blue: c.z, alpha: alpha) }
    func write(_ text: String, _ font: NSFont, _ color: NSColor, x: Double, y: Double, spacing: Double = 0) {
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .kern: spacing]), size = line.size()
        line.draw(at: NSPoint(x: x - size.width / 2, y: y - size.height / 2))
    }
    // From one frame to the next.
    let arrow = NSBezierPath(), y = Double(icons[0].2)
    arrow.move(to: NSPoint(x: middle.x - 29, y: y))
    arrow.line(to: NSPoint(x: middle.x + 29, y: y))
    arrow.move(to: NSPoint(x: middle.x + 12, y: y - 17))
    arrow.line(to: NSPoint(x: middle.x + 29, y: y))
    arrow.line(to: NSPoint(x: middle.x + 12, y: y + 17))
    (arrow.lineWidth, arrow.lineCapStyle, arrow.lineJoinStyle) = (7, .round, .round)
    ink(0x4A1E7A).setStroke()
    arrow.stroke()
    // What the maker exposes on the edge of a film.
    let print = NSFont.monospacedSystemFont(ofSize: 7.5, weight: .semibold)
    for index in -2..<4 {
        let x = middle.x + (Double(index) + 0.5) * (frame + gap), number = index + 7
        guard number > 5 else { continue }
        write("\u{25B8} \(number)", print, ink(0x8A4A1E, 0.9), x: x - frame * 0.36, y: middle.y + height / 2 - 1.05 * mm)
        write("\u{25B8} \(number)A", print, ink(0x8A4A1E, 0.9), x: x + frame * 0.14, y: middle.y + height / 2 - 1.05 * mm)
        write("RETUȘOR 400", print, ink(0x8A4A1E, 0.9), x: x, y: middle.y - height / 2 + 1.05 * mm, spacing: 1.2)
    }
    // Lower down Finder may show its path bar and its status bar.
    write("If macOS blocks it: System Settings  ›  Privacy & Security  ›  Open Anyway", .systemFont(ofSize: 12, weight: .medium), ink(0x6A5646), x: middle.x, y: 364)
    return context.makeImage()!
}

/// Two pictures in one file, for screens with two pixels to a point and with one.
func write(to file: URL) throws {
    guard let to = CGImageDestinationCreateWithURL(file as CFURL, UTType.tiff.identifier as CFString, 2, nil) else { throw CocoaError(.fileWriteUnknown) }
    for scale in [1, 2] {
        CGImageDestinationAddImage(to, draw(scale), [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale, kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(to) else { throw CocoaError(.fileWriteUnknown) }
}

let disk = URL(filePath: CommandLine.arguments[1])
try write(to: disk.appending(path: picture))
try window(on: CommandLine.arguments[2]).write(to: disk.appending(path: ".DS_Store"))
