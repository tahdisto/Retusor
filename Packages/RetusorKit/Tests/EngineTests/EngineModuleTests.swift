import Metal
import Testing
@testable import Engine

@Suite struct EngineModuleTests {
    @Test func shadersAreInThePackage() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        #expect(try ShaderLibrary.load(device).functionNames.contains("copy_texture"))
    }
}
