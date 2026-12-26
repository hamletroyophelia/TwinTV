import Foundation
import Metal

/// Anime4K（bloc97/Anime4K，MIT）的 Metal 实现。
///
/// Anime4K 发布的是 mpv 用户着色器（GLSL “hook” 格式）。这里在运行时把它们翻译成 Metal 计算着色器：
/// - 每个 `//!DESC` 开始一个 pass；`//!BIND` 是输入纹理，`//!SAVE` 是输出名，`//!WIDTH` / `//!HEIGHT` 是逆波兰式尺寸；
/// - mpv 提供的 `NAME_tex(p)`、`NAME_texOff(o)`、`NAME_pos`、`NAME_size`、`NAME_pt` 用宏与局部变量模拟；
/// - GLSL 类型用宏换成 Metal 类型（mat4 由 16 个标量按列构造，与 GLSL 相同）；
/// - `hook()` 的返回值写入输出纹理。
/// 中间结果用 RGBA16F 纹理；名为 MAIN 的输出替换当前画面，供下一组着色器继续处理。
enum Anime4K {
    /// 预设，对应 Anime4K 官方 mpv 配置的思路（修复 → 放大）。
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case off, a, b, c
        var id: String { rawValue }
        var title: String {
            switch self {
            case .off: "关"
            case .a: "模式 A：修复 + 放大（推荐）"
            case .b: "模式 B：柔和修复 + 放大"
            case .c: "模式 C：仅放大"
            }
        }
    }

    static let modeKey = "enhance.anime4k"
    static let qualityKey = "enhance.anime4kQuality"  // "m"（高质量）/ "s"（省电）
    static let animeOnlyKey = "enhance.anime4kAnimeOnly"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [modeKey: Mode.off.rawValue, qualityKey: "m", animeOnlyKey: true])
    }

    static var mode: Mode { Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .off }

    /// 当前模式要依次运行的着色器文件（不含扩展名）。upscale 表示这一组会把画面放大 2 倍。
    static func chain(mode: Mode, highQuality: Bool) -> [(file: String, upscale: Bool)] {
        let restore = highQuality ? "Anime4K_Restore_CNN_M" : "Anime4K_Restore_CNN_S"
        let upscale = highQuality ? "Anime4K_Upscale_CNN_x2_M" : "Anime4K_Upscale_CNN_x2_S"
        switch mode {
        case .off: return []
        case .a: return [(restore, false), (upscale, true)]
        case .b: return [("Anime4K_Restore_CNN_Soft_M", false), (upscale, true)]
        case .c: return [(upscale, true)]
        }
    }

    // MARK: - 着色器文件解析

    struct Pass {
        var desc = ""
        var binds: [String] = []
        var save = ""
        var width = ""
        var height = ""
        var code = ""
    }

    /// 读取 Resources/anime4k/<名字>.glsl（开发时回退到仓库里的 Support/Anime4K）。
    static func source(named name: String) -> String? {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("anime4k/\(name).glsl")
        let repo = ResourcePaths.development?.appendingPathComponent("Anime4K/\(name).glsl")
        for url in [bundled, repo].compactMap({ $0 }) {
            if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        }
        return nil
    }

    static func parse(_ text: String) -> [Pass] {
        var passes: [Pass] = []
        var current: Pass?
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//!") {
                let parts = line.dropFirst(3).split(separator: " ", maxSplits: 1).map(String.init)
                let key = parts.first ?? "", value = parts.count > 1 ? parts[1] : ""
                if key == "DESC" {
                    if let current { passes.append(current) }
                    current = Pass(desc: value)
                }
                switch key {
                case "BIND": current?.binds.append(value)
                case "SAVE": current?.save = value
                case "WIDTH": current?.width = value
                case "HEIGHT": current?.height = value
                default: break
                }
            } else if current != nil {
                current?.code += raw + "\n"
            }
        }
        if let current { passes.append(current) }
        return passes
    }

    /// 逆波兰式尺寸，例如 "conv2d_last_tf.w 2 *"。
    static func evaluate(_ expr: String, sizes: [String: (Int, Int)]) -> Int? {
        var stack: [Double] = []
        for token in expr.split(separator: " ").map(String.init) {
            if let v = Double(token) {
                stack.append(v)
            } else if token.hasSuffix(".w") || token.hasSuffix(".h"), let s = sizes[String(token.dropLast(2))] {
                stack.append(Double(token.hasSuffix(".w") ? s.0 : s.1))
            } else if ["+", "-", "*", "/"].contains(token), stack.count >= 2 {
                let b = stack.removeLast(), a = stack.removeLast()
                stack.append(token == "+" ? a + b : token == "-" ? a - b : token == "*" ? a * b : a / b)
            } else {
                return nil
            }
        }
        guard stack.count == 1, let value = stack.first else { return nil }
        return Int(exactly: value.rounded())
    }

    // MARK: - 翻译成 Metal

    private static let returnRegex = try! NSRegularExpression(pattern: #"return\s+([^;]+);"#)

    static func metalSource(for pass: Pass) -> String {
        var defs = ""
        var setup = ""
        var params: [String] = []
        for (i, name) in pass.binds.enumerated() {
            params.append("texture2d<float, access::sample> t\(i) [[texture(\(i))]]")
            setup += "    float2 \(name)_size = float2(t\(i).get_width(), t\(i).get_height());\n"
            setup += "    float2 \(name)_pt = 1.0 / \(name)_size;\n"
            setup += "    float2 \(name)_pos = pos;\n"
            defs += "#define \(name)_tex(p) t\(i).sample(smp, (p))\n"
            defs += "#define \(name)_texOff(o) t\(i).sample(smp, \(name)_pos + \(name)_pt * (o))\n"
            if name == "MAIN" {
                setup += "    float2 HOOKED_size = MAIN_size; float2 HOOKED_pt = MAIN_pt; float2 HOOKED_pos = pos;\n"
                defs += "#define HOOKED_tex(p) MAIN_tex(p)\n#define HOOKED_texOff(o) MAIN_texOff(o)\n"
            }
        }
        params.append("texture2d<float, access::write> outTex [[texture(\(pass.binds.count))]]")

        // 拆出 hook() 之前的宏定义和 hook() 的函数体。
        let code = pass.code
        var prelude = code, body = ""
        if let start = code.range(of: "vec4 hook()") {
            prelude = String(code[..<start.lowerBound])
            let afterSig = code[start.upperBound...]
            if let open = afterSig.firstIndex(of: "{"), let close = afterSig.lastIndex(of: "}") {
                body = String(afterSig[afterSig.index(after: open)..<close])
            }
        }
        // return X; → 写出并结束。
        body = Self.returnRegex.stringByReplacingMatches(
            in: body, range: NSRange(body.startIndex..., in: body), withTemplate: "{ outTex.write(float4($1), gid); return; }")

        return """
            #include <metal_stdlib>
            using namespace metal;
            constexpr sampler smp(coord::normalized, address::clamp_to_edge, filter::linear);
            #define vec2 float2
            #define vec3 float3
            #define vec4 float4
            #define ivec2 int2
            #define mat4 a4k_mat4
            inline float4x4 a4k_mat4(float a0, float a1, float a2, float a3, float a4, float a5, float a6, float a7,
                                     float a8, float a9, float a10, float a11, float a12, float a13, float a14, float a15) {
                return float4x4(float4(a0, a1, a2, a3), float4(a4, a5, a6, a7),
                                float4(a8, a9, a10, a11), float4(a12, a13, a14, a15));
            }
            \(defs)
            \(prelude)
            kernel void anime4k_pass(\(params.joined(separator: ", ")), uint2 gid [[thread_position_in_grid]]) {
                if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
                float2 pos = (float2(gid) + 0.5) / float2(outTex.get_width(), outTex.get_height());
            \(setup)
            \(body)
            }
            """
    }
}

/// 编译好的 Anime4K 管线：一串 pass，每个 pass 一个计算管线状态。
final class Anime4KPipeline {
    struct CompiledPass {
        let pass: Anime4K.Pass
        let state: MTLComputePipelineState
    }

    let device: MTLDevice
    private let groups: [(passes: [CompiledPass], upscale: Bool)]
    private enum Slot: Hashable {
        case temporary(String)
        case output(Int)
    }

    private var textures: [Slot: MTLTexture] = [:]
    private let textureBudget: UInt64
    private(set) var allocatedBytes: UInt64 = 0

    init?(device: MTLDevice, mode: Anime4K.Mode, highQuality: Bool, textureBudget: UInt64? = nil) {
        self.device = device
        // Leave space for the decoder, display, and the rest of the system.
        let recommended = device.recommendedMaxWorkingSetSize
        self.textureBudget = textureBudget ?? (recommended > 0 ? recommended / 4 : UInt64(device.maxBufferLength))
        var groups: [(passes: [CompiledPass], upscale: Bool)] = []
        for (file, upscale) in Anime4K.chain(mode: mode, highQuality: highQuality) {
            guard let text = Anime4K.source(named: file) else { return nil }
            var compiled: [CompiledPass] = []
            for pass in Anime4K.parse(text) {
                let source = Anime4K.metalSource(for: pass)
                do {
                    let library = try device.makeLibrary(source: source, options: nil)
                    guard let fn = library.makeFunction(name: "anime4k_pass") else { return nil }
                    compiled.append(CompiledPass(pass: pass, state: try device.makeComputePipelineState(function: fn)))
                } catch {
                    NSLog("[Anime4K] 编译失败 %@ %@: %@", file, pass.desc, String(describing: error))
                    return nil
                }
            }
            guard !compiled.isEmpty else { return nil }
            groups.append((compiled, upscale))
        }
        self.groups = groups
    }

    /// 处理一帧：input 为当前画面；viewWidth 为显示区域的像素宽度（已经不比画面小时跳过放大组）。
    /// 返回最终画面纹理（RGBA16F）。
    func encode(input: MTLTexture, viewPixelWidth: Int, commands: MTLCommandBuffer) -> MTLTexture? {
        var main = input
        var used: Set<Slot> = []
        for (index, group) in groups.enumerated() {
            if group.upscale, Double(viewPixelWidth) < Double(main.width) * 1.2 { continue }
            var named: [String: MTLTexture] = ["MAIN": main]
            for compiled in group.passes {
                let pass = compiled.pass
                let sizes = named.mapValues { ($0.width, $0.height) }
                // Each group reads only MAIN from the previous group. Reuse its
                // intermediate surfaces after the corresponding encoder has ended.
                let name = pass.save.isEmpty ? "MAIN" : pass.save
                let slot: Slot = name == "MAIN" ? .output(index) : .temporary(name)
                guard let w = Anime4K.evaluate(pass.width, sizes: sizes),
                      let h = Anime4K.evaluate(pass.height, sizes: sizes),
                      pass.binds.allSatisfy({ named[$0] != nil }),
                      let out = texture(slot, width: w, height: h),
                      !pass.binds.contains(where: { named[$0] === out }),
                      let encoder = commands.makeComputeCommandEncoder() else {
                    releaseTextures()
                    return nil
                }
                used.insert(slot)
                encoder.setComputePipelineState(compiled.state)
                for (i, bind) in pass.binds.enumerated() {
                    encoder.setTexture(named[bind] ?? main, index: i)
                }
                encoder.setTexture(out, index: pass.binds.count)
                let tw = compiled.state.threadExecutionWidth
                let th = max(1, compiled.state.maxTotalThreadsPerThreadgroup / tw)
                encoder.dispatchThreads(
                    MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
                encoder.endEncoding()
                named[name] = out
            }
            main = named["MAIN"] ?? main
        }
        if textures.count > used.count {
            for key in textures.keys.filter({ !used.contains($0) }) { discard(key) }
        }
        return main
    }

    func releaseTextures() {
        textures.removeAll()
        allocatedBytes = 0
    }

    private func discard(_ slot: Slot) {
        if let old = textures.removeValue(forKey: slot) { allocatedBytes -= UInt64(old.allocatedSize) }
    }

    private func texture(_ slot: Slot, width: Int, height: Int) -> MTLTexture? {
        guard (1...16_384).contains(width), (1...16_384).contains(height) else { return nil }
        if let t = textures[slot], t.width == width, t.height == height { return t }
        discard(slot)
        let available = textureBudget - allocatedBytes
        guard UInt64(width * height * 8) <= available else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        guard let t = device.makeTexture(descriptor: desc), t.allocatedSize <= available else { return nil }
        textures[slot] = t
        allocatedBytes += UInt64(t.allocatedSize)
        return t
    }
}
