import Foundation
import Metal

enum SceneError: Error {
    case missingShader(String)
    /// The Mac would not provide a texture, or a queue for the GPU's work.
    case noTexture, noCommandQueue
    /// The Mac would not provide what is needed to give the GPU work.
    case noCommandBuffer, noEncoder, noBuffer
}

/// Compiles shaders from the text files bundled with the library, joined together in the order given.
func makeShaderLibrary(_ names: [String], device: MTLDevice) throws -> MTLLibrary {
    let sources = try names.map { name in
        guard let url = Bundle.module.url(forResource: name, withExtension: "metal", subdirectory: "Shaders") else {
            throw SceneError.missingShader(name)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
    return try device.makeLibrary(source: sources.joined(separator: "\n"), options: nil)
}
