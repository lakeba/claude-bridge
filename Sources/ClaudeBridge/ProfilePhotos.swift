import AppKit
import BridgeCore

/// Photos the user chose for profiles. Stored locally as 256 px PNGs in
/// `~/Library/Application Support/ClaudeBridge/photos/<profile>.png`.
enum ProfilePhotos {
    static var folder: URL { ConfigStore.directory.appendingPathComponent("photos", isDirectory: true) }

    static func url(for id: String) -> URL {
        let safe = id.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return folder.appendingPathComponent("\(safe).png")
    }

    static func load(_ ids: [String]) -> [String: NSImage] {
        var out: [String: NSImage] = [:]
        for id in ids { if let img = NSImage(contentsOf: url(for: id)) { out[id] = img } }
        return out
    }

    /// Crops the image to a centred square, scales it to 256 px and saves it.
    static func save(_ image: NSImage, for id: String) throws -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw NSError(domain: "ClaudeBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "That file is not an image."])
        }
        let side = min(cg.width, cg.height)
        let crop = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)) ?? cg
        let size = 256
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        NSGraphicsContext.current?.cgContext.draw(crop, in: CGRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ClaudeBridge", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not convert the image."])
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: url(for: id), options: .atomic)
        return NSImage(data: png) ?? image
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: url(for: id))
    }
}
