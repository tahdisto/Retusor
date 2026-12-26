import Foundation
import os
import UniformTypeIdentifiers

/// Which files are photos, by their names: opening each to find out would take too long.
public enum PhotoTypes {
    public static let all: [UTType] = [.heic, .heif, .jpeg, .png, .tiff, .webP, .rawImage]

    enum Kind { case raw, camera, other }

    private static let known = OSAllocatedUnfairLock(initialState: [String: Kind?]())

    public static func isPhoto(_ name: String) -> Bool { kind(name) != nil }
    public static func isRaw(_ name: String) -> Bool { kind(name) == .raw }

    /// `camera` is what cameras save beside a RAW.
    static func kind(_ name: String) -> Kind? {
        let ending = (name as NSString).pathExtension.lowercased()
        return known.withLock { known in
            if let kind = known[ending] { return kind }
            let kind: Kind? = UTType(filenameExtension: ending).flatMap { type in
                if type.conforms(to: .rawImage) { return .raw }
                if [.jpeg, .heic, .heif].contains(where: type.conforms) { return .camera }
                return all.contains(where: type.conforms) ? .other : nil
            }
            known[ending] = .some(kind)
            return kind
        }
    }
}
