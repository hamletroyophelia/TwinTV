import Metal
import Testing
@testable import TwinTV

@Suite("Anime4K 尺寸、渲染与内存回收")
struct Anime4KTests {
    @Test func invalidDimensionsDoNotTrap() {
        let sizes = ["MAIN": (80, 45)]
        #expect(Anime4K.evaluate("MAIN.w 2 *", sizes: sizes) == 160)
        #expect(Anime4K.evaluate("MAIN.h", sizes: sizes) == 45)
        for invalid in ["", "MAIN.w MAIN.h", "0 0 /", "MAIN.w 0 /", "99999e29", "missing.w", "2 *"] {
            #expect(Anime4K.evaluate(invalid, sizes: sizes) == nil)
        }
    }

    @Test func allBundledPassesHaveValidInputsAndOutput() throws {
        for mode in Anime4K.Mode.allCases where mode != .off {
            for quality in [true, false] {
                for group in Anime4K.chain(mode: mode, highQuality: quality) {
                    let source = try #require(Anime4K.source(named: group.file))
                    var sizes = ["MAIN": (64, 36)]
                    let passes = Anime4K.parse(source)
                    try #require(!passes.isEmpty)
                    for pass in passes {
                        #expect(pass.binds.allSatisfy { sizes[$0] != nil })
                        let w = try #require(Anime4K.evaluate(pass.width, sizes: sizes))
                        let h = try #require(Anime4K.evaluate(pass.height, sizes: sizes))
                        sizes[pass.save] = (w, h)
                    }
                    #expect(sizes["MAIN"]?.0 == (group.upscale ? 128 : 64))
                    #expect(sizes["MAIN"]?.1 == (group.upscale ? 72 : 36))
                }
            }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func metalReusesAndReleasesSurfaces() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 64, height: 36, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let input = try #require(device.makeTexture(descriptor: descriptor))
        let pixels = [UInt32](repeating: 0xff804020, count: 64 * 36)
        pixels.withUnsafeBytes { data in
            if let bytes = data.baseAddress {
                input.replace(region: MTLRegionMake2D(0, 0, 64, 36), mipmapLevel: 0, withBytes: bytes, bytesPerRow: 256)
            }
        }
        let pipeline = try #require(Anime4KPipeline(device: device, mode: .a, highQuality: true))
        func frame(_ width: Int) throws -> Int {
            let commands = try #require(queue.makeCommandBuffer())
            let output = try #require(pipeline.encode(input: input, viewPixelWidth: width, commands: commands))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
            return output.width
        }
        let wide = try frame(128)
        #expect(wide == 128)
        let usage = pipeline.allocatedBytes
        #expect(usage > 0)
        _ = try frame(128)
        #expect(pipeline.allocatedBytes == usage)
        let narrow = try frame(64)
        #expect(narrow == 64)
        #expect(pipeline.allocatedBytes < usage)
        pipeline.releaseTextures()
        #expect(pipeline.allocatedBytes == 0)

        let constrained = try #require(Anime4KPipeline(
            device: device, mode: .a, highQuality: true, textureBudget: usage - 1))
        let commands = try #require(queue.makeCommandBuffer())
        let unavailable = constrained.encode(input: input, viewPixelWidth: 128, commands: commands)
        #expect(unavailable == nil)
        #expect(constrained.allocatedBytes == 0)
    }
}
