#if os(macOS)
import AppKit
import Metal
import QuartzCore

/// Draws the remote desktop with Metal: the frame the helper's tiles are copied into is kept in a
/// texture (only the changed rectangle is uploaded), and one triangle puts it on the layer, scaled
/// by the GPU. Not checked on a Mac.
///
/// If Metal can't be set up, `init?` fails and the canvas keeps its Core Graphics layer. The same
/// layer can be forced with `defaults write com.cfteamoo.orkestro.native rdpRenderer cg`.
@MainActor
final class RdpMetalRenderer {
    enum Filter { case nearest, linear, mipmapped }

    let layer = CAMetalLayer()
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let nearest: MTLSamplerState
    private let linear: MTLSamplerState
    private let mipmapped: MTLSamplerState
    private var texture: MTLTexture?
    /// The part of the frame changed since the last upload (frame pixels, top-left origin).
    private var dirty: (x0: Int, y0: Int, x1: Int, y1: Int)?

    private static let shaders = """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float4 pos [[position]]; float2 uv; };
        vertex V vmain(uint vid [[vertex_id]]) {
            float2 p = float2((vid << 1) & 2, vid & 2);
            V o;
            o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
            o.uv = float2(p.x, 1.0 - p.y);
            return o;
        }
        fragment float4 fmain(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {
            return float4(t.sample(s, in.uv).rgb, 1.0);
        }
        """

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaders, options: nil),
              let vertex = library.makeFunction(name: "vmain"), let fragment = library.makeFunction(name: "fmain")
        else { return nil }
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = vertex
        pd.fragmentFunction = fragment
        pd.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: pd) else { return nil }

        func sampler(_ minMag: MTLSamplerMinMagFilter, _ mip: MTLSamplerMipFilter) -> MTLSamplerState? {
            let d = MTLSamplerDescriptor()
            d.minFilter = minMag
            d.magFilter = minMag
            d.mipFilter = mip
            d.sAddressMode = .clampToEdge
            d.tAddressMode = .clampToEdge
            return device.makeSamplerState(descriptor: d)
        }
        guard let n = sampler(.nearest, .notMipmapped), let l = sampler(.linear, .notMipmapped), let m = sampler(.linear, .linear)
        else { return nil }

        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        nearest = n
        linear = l
        mipmapped = m

        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        // Black until the first draw into a new drawable (a new size), not the window behind.
        layer.backgroundColor = NSColor.black.cgColor
        // The helper's pixels are sRGB and go through unchanged (as the image layer showed them).
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
    }

    /// A new remote size: a new texture, to be filled whole at the next draw.
    func resize(width: Int, height: Int) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: true)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .shared
        texture = device.makeTexture(descriptor: d)
        dirty = (0, 0, width, height)
    }

    func markDirty(x: Int, y: Int, width: Int, height: Int) {
        if let d = dirty {
            dirty = (min(d.x0, x), min(d.y0, y), max(d.x1, x + width), max(d.y1, y + height))
        } else {
            dirty = (x, y, x + width, y + height)
        }
    }

    /// Upload what changed and draw the frame on the layer. False if there was nowhere to draw
    /// yet (try again at the next display refresh).
    func draw(frame base: UnsafeRawPointer, bytesPerRow: Int, filter: Filter) -> Bool {
        guard let texture, layer.drawableSize.width >= 1, layer.drawableSize.height >= 1 else { return false }
        if let d = dirty {
            let x0 = max(0, d.x0), y0 = max(0, d.y0), x1 = min(texture.width, d.x1), y1 = min(texture.height, d.y1)
            if x1 > x0, y1 > y0 {
                texture.replace(region: MTLRegionMake2D(x0, y0, x1 - x0, y1 - y0), mipmapLevel: 0,
                                withBytes: base + y0 * bytesPerRow + x0 * 4, bytesPerRow: bytesPerRow)
            }
            dirty = nil
        }
        guard let drawable = layer.nextDrawable(), let cmd = queue.makeCommandBuffer() else { return false }
        // Shown smaller than it is (a fixed resolution in a small window): smaller copies of the
        // frame keep it smooth.
        if filter == .mipmapped, texture.mipmapLevelCount > 1, let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return false }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(texture, index: 0)
        switch filter {
        case .nearest: enc.setFragmentSamplerState(nearest, index: 0)
        case .linear: enc.setFragmentSamplerState(linear, index: 0)
        case .mipmapped: enc.setFragmentSamplerState(mipmapped, index: 0)
        }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
        return true
    }
}
#endif
