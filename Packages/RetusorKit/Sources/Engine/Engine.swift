import Metal

enum EngineError: Error {
    case noDevice, noLibrary, missingFunction(String), allocation
}

/// The engine's compiled shaders.
enum ShaderLibrary {
    static func load(_ device: MTLDevice) throws -> MTLLibrary {
        try device.makeDefaultLibrary(bundle: .module)
    }
}
