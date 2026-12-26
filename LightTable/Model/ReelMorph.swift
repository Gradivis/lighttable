//
//  ReelMorph.swift
//  LightTable
//
//  REEL-1: the change from one photo to the next in a reel. Vision's optical flow, on this Mac
//  and at a reduced size, says where each part of A goes in B and each part of B in A. Both photos are then drawn as fine
//  meshes on the GPU: A pushed forward along its flow by t, B pushed back along its own by 1 - t, blended by t. Parts
//  that would be torn, folded or hidden count for little, so the other photo fills them. With no flow it is a dissolve.
//

import CoreGraphics
import CoreVideo
import Foundation
import Metal
import Vision

/// Where each pixel of one picture goes in another, in pixels of the reduced size: x to the right, y down, rows from the top.
struct ReelFlow {
    /// The reduced size's long edge.
    static let longEdge = 640

    var width: Int
    var height: Int
    /// x and y of each pixel, one after the other.
    var moves: [Float]

    /// The flow from `a` to `b` (the same size): what is at p in `a` is at p + move(p) in `b`. `unit` is the true length
    /// of one of Vision's own steps at this size (`unit(width:height:)`).
    static func between(_ a: CGImage, _ b: CGImage, unit: SIMD2<Float> = SIMD2(1, 1)) throws -> ReelFlow {
        let request = VNGenerateOpticalFlowRequest(targetedCGImage: b, options: [:])
        request.revision = VNGenerateOpticalFlowRequestRevision2
        // The lowest setting follows a part that moves far best; the higher ones lose it.
        request.computationAccuracy = .low
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        try VNImageRequestHandler(cgImage: a, options: [:]).perform([request])
        guard let buffer = request.results?.first?.pixelBuffer else { throw ReelVideo.Problem.failed("The movement between two photos could not be read.") }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let (w, h, rowBytes) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), CVPixelBufferGetBytesPerRow(buffer))
        guard w == a.width, h == a.height, let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw ReelVideo.Problem.failed("The movement between two photos could not be read.")
        }
        var moves: [Float] = []
        moves.reserveCapacity(w * h * 2)
        for y in 0..<h {
            moves += UnsafeBufferPointer(start: (base + y * rowBytes).assumingMemoryBound(to: Float.self), count: w * 2)
        }
        for i in 0..<(w * h) {
            moves[i * 2] *= unit.x
            moves[i * 2 + 1] *= unit.y
        }
        return try ReelFlow(checking: moves, width: w, height: h)
    }

    init(width: Int, height: Int, moves: [Float]) {
        (self.width, self.height, self.moves) = (width, height, moves)
    }

    /// Refuses a move that is not a number, or endless: nothing could be drawn from it.
    init(checking moves: [Float], width: Int, height: Int) throws {
        guard moves.count == width * height * 2, moves.allSatisfy(\.isFinite) else {
            throw ReelVideo.Problem.failed("The movement between two photos could not be read.")
        }
        self.init(width: width, height: height, moves: moves)
    }

    /// Vision's revision 2 gives moves in its own steps, whose length changes with the picture's size and is documented
    /// nowhere (measured 2026-12-23: 2 to 5 pixels). So it is asked about a move that is known, a pattern shifted by
    /// `shift`, and the answer gives the length. Were a later macOS to answer in pixels, this gives 1.
    static func unit(width: Int, height: Int) throws -> SIMD2<Float> {
        let shift = SIMD2<Float>(24, 16)
        guard let still = pattern(width, height, by: .zero), let moved = pattern(width, height, by: shift) else {
            throw ReelVideo.Problem.failed(ReelWords.noUnit)
        }
        let flow = try between(still, moved)
        // The middle of the picture, away from what the shift brings in at the edges.
        var (across, down): ([Float], [Float]) = ([], [])
        for y in stride(from: height / 4, to: height * 3 / 4, by: 8) {
            for x in stride(from: width / 4, to: width * 3 / 4, by: 8) {
                across.append(flow.moves[(y * width + x) * 2])
                down.append(flow.moves[(y * width + x) * 2 + 1])
            }
        }
        across.sort()
        down.sort()
        guard !across.isEmpty, across[across.count / 2] > 1, down[down.count / 2] > 1 else {
            throw ReelVideo.Problem.failed(ReelWords.noUnit)
        }
        return shift / SIMD2(across[across.count / 2], down[down.count / 2])
    }

    /// Overlapping discs of many sizes, the same every time, moved by `shift` (y down).
    private static func pattern(_ width: Int, _ height: Int, by shift: SIMD2<Float>) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        var seed: UInt64 = 3
        func next() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 33) / CGFloat(1 << 31)
        }
        for _ in 0..<(width * height / 400) {
            context.setFillColor(CGColor(srgbRed: next(), green: next(), blue: next(), alpha: 0.7))
            let size = 8 + 52 * next()
            let x = next() * CGFloat(width + 120) - 60 + CGFloat(shift.x), y = next() * CGFloat(height + 120) - 60 - CGFloat(shift.y)
            context.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size))
        }
        return context.makeImage()
    }

    /// The flow at half this size, its edges moved onto the photo's own. Near where two parts move apart, each point takes
    /// the middle move of the points around it that have its colour, so an outline is cut along the subject and not
    /// along the flow's blocks. Away from such places it is only made smaller.
    func alongEdges(of photo: CGImage) -> ReelFlow {
        let (w, h) = (max(1, width / 2), max(1, height / 2))
        var small: [SIMD2<Float>] = []
        small.reserveCapacity(w * h)
        for y in 0..<h { for x in 0..<w { small.append(move(at: SIMD2(Float(x) * 2 + 1, Float(y) * 2 + 1)) / 2) } }
        var plain: [Float] = []
        plain.reserveCapacity(w * h * 2)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            for move in small { plain += [move.x, move.y] }
            return ReelFlow(width: w, height: h, moves: plain)
        }
        context.interpolationQuality = .medium
        context.draw(photo, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let colours = (0..<(w * h)).map { SIMD3(Float(bytes[$0 * 4]), Float(bytes[$0 * 4 + 1]), Float(bytes[$0 * 4 + 2])) }
        // Pixels at half size: how far the points asked lie, how much the moves there must differ, how alike colours must be.
        let (reach, step, alike): (Int, Float, Float) = (10, 2, 14)
        for _ in 0..<2 {
            // The least and the most of the moves within reach of each point, across and then down.
            func spread(_ low: [SIMD2<Float>], _ high: [SIMD2<Float>], across: Bool) -> ([SIMD2<Float>], [SIMD2<Float>]) {
                var (l, m) = (low, high)
                for y in 0..<h { for x in 0..<w {
                    var (a, b) = (low[y * w + x], high[y * w + x])
                    for k in stride(from: -reach, through: reach, by: 2) {
                        let i = across ? y * w + min(max(x + k, 0), w - 1) : min(max(y + k, 0), h - 1) * w + x
                        a = pointwiseMin(a, low[i])
                        b = pointwiseMax(b, high[i])
                    }
                    l[y * w + x] = a
                    m[y * w + x] = b
                } }
                return (l, m)
            }
            let (l1, h1) = spread(small, small, across: true)
            let (low, high) = spread(l1, h1, across: false)
            let from = small
            /// The middle move, across or down, of the points of this one's colour, each counting by how alike it is.
            func middle(_ near: [(at: Int, weight: Float)], _ axis: Int) -> Float {
                let sorted = near.map { (move: from[$0.at][axis], weight: $0.weight) }.sorted { $0.move < $1.move }
                var left = sorted.reduce(0) { $0 + $1.weight } / 2
                for one in sorted {
                    left -= one.weight
                    if left <= 0 { return one.move }
                }
                return sorted.last?.move ?? 0
            }
            small.withUnsafeMutableBufferPointer { buffer in
                // Each row is written by one iteration only.
                nonisolated(unsafe) let out = buffer
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    for x in 0..<w {
                        let i = y * w + x, range = high[i] - low[i]
                        guard max(range.x, range.y) > step else { continue }
                        var near: [(at: Int, weight: Float)] = []
                        for dy in stride(from: -reach, through: reach, by: 2) where y + dy >= 0 && y + dy < h {
                            for dx in stride(from: -reach, through: reach, by: 2) where x + dx >= 0 && x + dx < w {
                                let j = (y + dy) * w + x + dx, off = colours[j] - colours[i]
                                let weight = exp(-(off * off).sum() / (2 * alike * alike))
                                if weight > 0.01 { near.append((j, weight)) }
                            }
                        }
                        out[i] = SIMD2(middle(near, 0), middle(near, 1))
                    }
                }
            }
        }
        for move in small { plain += [move.x, move.y] }
        return ReelFlow(width: w, height: h, moves: plain)
    }

    /// The move at a point, between pixel centres; the edge's own beyond it.
    func move(at p: SIMD2<Float>) -> SIMD2<Float> {
        let x = min(max(p.x - 0.5, 0), Float(width - 1)), y = min(max(p.y - 0.5, 0), Float(height - 1))
        let x0 = Int(x), y0 = Int(y), x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        func pixel(_ x: Int, _ y: Int) -> SIMD2<Float> { SIMD2(moves[(y * width + x) * 2], moves[(y * width + x) * 2 + 1]) }
        let (fx, fy) = (x - Float(x0), y - Float(y0))
        let top = pixel(x0, y0) * (1 - fx) + pixel(x1, y0) * fx
        let bottom = pixel(x0, y1) * (1 - fx) + pixel(x1, y1) * fx
        return top * (1 - fy) + bottom * fy
    }
}

/// A picture's flow as a grid of points for the GPU, with how far each point can be trusted.
struct ReelMesh {
    /// Per point: its place and its move (both as shares of the picture) and its weight.
    static let floats = 5

    var columns: Int
    var rows: Int
    var points: [Float]
    /// The share of points whose way there and way back do not agree.
    var disagreement: Double

    init(_ there: ReelFlow, back: ReelFlow) {
        let (columns, rows) = (max(1, there.width - 1), max(1, there.height - 1))
        let size = SIMD2(Float(there.width), Float(there.height))
        // Each point is the middle of a flow pixel and has exactly its move (a mean over two parts that move apart would
        // belong to neither); the outermost lie on the photo's edge.
        func place(_ i: Int, _ j: Int) -> SIMD2<Float> {
            SIMD2(i == 0 ? 0 : i == columns ? size.x : Float(i) + 0.5, j == 0 ? 0 : j == rows ? size.y : Float(j) + 0.5)
        }
        var moves: [SIMD2<Float>] = []
        moves.reserveCapacity((columns + 1) * (rows + 1))
        for j in 0...rows { for i in 0...columns { moves.append(there.move(at: SIMD2(Float(i) + 0.5, Float(j) + 0.5))) } }
        // The move of the picture as a whole: what moves differently passes in front of what moves with it.
        let whole = SIMD2(moves.map(\.x).sorted()[moves.count / 2], moves.map(\.y).sorted()[moves.count / 2])
        var points: [Float] = []
        points.reserveCapacity(moves.count * Self.floats)
        var apart = 0
        for j in 0...rows {
            for i in 0...columns {
                let p = place(i, j), move = moves[j * (columns + 1) + i]
                let home = back.move(at: p + move)
                let miss = move + home
                // The usual test for two flows (UnFlow, 2017): the round trip may miss by a tenth of the way plus a pixel
                // (0.5 at the flow's own size, so a quarter of it at half).
                let ratio = (miss * miss).sum() / (0.01 * ((move * move).sum() + (home * home).sum()) + 0.125)
                if ratio > 1 { apart += 1 }
                let ramp = min(max((ratio - 1) / 3, 0), 1)
                let trust = max(0.02, 1 - ramp * ramp * (3 - 2 * ramp))
                let apartness = ((move - whole) * (move - whole)).sum().squareRoot()
                let front = 1 + 20 * trust * apartness / (apartness + 0.05 * max(size.x, size.y))
                points += [p.x / size.x, p.y / size.y, move.x / size.x, move.y / size.y, trust * front]
            }
        }
        (self.columns, self.rows, self.points) = (columns, rows, points)
        disagreement = Double(apart) / Double(moves.count)
    }
}

/// Where the flow comes from: Vision, or a test's own.
struct ReelSight {
    /// The length of one of its steps, for pictures of this size.
    var unit: (_ width: Int, _ height: Int) throws -> SIMD2<Float> = { try ReelFlow.unit(width: $0, height: $1) }
    var flow: (_ a: CGImage, _ b: CGImage, _ unit: SIMD2<Float>) throws -> ReelFlow = { try ReelFlow.between($0, $1, unit: $2) }
}

final class ReelMorph {
    /// Above this share of points that do not agree, there and back, the change is a plain dissolve. Set on synthetic
    /// pairs only; not judged on real photos yet.
    static let dissolveAbove = 0.45

    /// One photo of the reel at the video's size, and small for its flow.
    struct Picture {
        var texture: MTLTexture
        var small: CGImage
    }

    /// How one photo becomes the next: the two meshes, or a dissolve.
    struct Change {
        fileprivate var meshes: (there: Uploaded, back: Uploaded)?
        var disagreement: Double
        /// The flow could not be made, so it dissolves for that reason and not because the photos differ.
        var failed = false
        var isDissolve: Bool { meshes == nil }
    }

    fileprivate struct Uploaded {
        var points: MTLBuffer
        var indices: MTLBuffer
        var count: Int
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let push: MTLRenderPipelineState
    private let settle: MTLRenderPipelineState
    private let width: Int
    private let height: Int
    private let sums: MTLTexture
    private let sight: ReelSight
    private var unit: SIMD2<Float>?

    init(width: Int, height: Int, sight: ReelSight = ReelSight()) throws {
        let refusal = ReelVideo.Problem.failed("The graphics processor is not available for the video.")
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw refusal }
        (self.device, self.queue, self.width, self.height, self.sight) = (device, queue, width, height, sight)
        // Compiled from the text below, so the test bundle, which has no Metal library of its own, runs the same code.
        let library = try device.makeLibrary(source: Self.shaders, options: nil)
        let pushing = MTLRenderPipelineDescriptor()
        pushing.vertexFunction = library.makeFunction(name: "reelPush")
        pushing.fragmentFunction = library.makeFunction(name: "reelWeigh")
        let sum = pushing.colorAttachments[0]!
        sum.pixelFormat = .rgba16Float
        sum.isBlendingEnabled = true
        (sum.sourceRGBBlendFactor, sum.destinationRGBBlendFactor, sum.sourceAlphaBlendFactor, sum.destinationAlphaBlendFactor) = (.one, .one, .one, .one)
        push = try device.makeRenderPipelineState(descriptor: pushing)
        let settling = MTLRenderPipelineDescriptor()
        settling.vertexFunction = library.makeFunction(name: "reelWhole")
        settling.fragmentFunction = library.makeFunction(name: "reelSettle")
        settling.colorAttachments[0].pixelFormat = .bgra8Unorm
        settle = try device.makeRenderPipelineState(descriptor: settling)
        let sumsSize = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        sumsSize.usage = [.renderTarget, .shaderRead]
        sumsSize.storageMode = .private
        guard let sums = device.makeTexture(descriptor: sumsSize) else { throw refusal }
        self.sums = sums
    }

    /// Loads Vision's flow and measures its unit: seconds the first time on a Mac, so done before the first frame.
    /// Throws when it can't be measured: every change would be a dissolve then, which is not what was asked for.
    func prepare() throws {
        let small = smallSize
        do { unit = try sight.unit(small.width, small.height) } catch { throw ReelVideo.Problem.failed(ReelWords.noUnit) }
    }

    /// The photo laid out on the video's frame, in sRGB: filling it (cropped at the centre) or whole on the background.
    func picture(_ image: CGImage, fit: Bool, white: Bool) throws -> Picture {
        let refusal = ReelVideo.Problem.failed("A photo could not be laid out for the video.")
        guard let context = Self.context(width, height) else { throw refusal }
        context.setFillColor(CGColor(srgbRed: white ? 1 : 0, green: white ? 1 : 0, blue: white ? 1 : 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        let across = CGFloat(width) / CGFloat(image.width), down = CGFloat(height) / CGFloat(image.height)
        let scale = fit ? min(across, down) : max(across, down)
        let (w, h) = (CGFloat(image.width) * scale, CGFloat(image.height) * scale)
        context.draw(image, in: CGRect(x: (CGFloat(width) - w) / 2, y: (CGFloat(height) - h) / 2, width: w, height: h))
        let kind = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        kind.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: kind), let laid = context.makeImage() else { throw refusal }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: context.data!, bytesPerRow: context.bytesPerRow)
        let (sw, sh) = smallSize
        guard let reduced = Self.context(sw, sh) else { throw refusal }
        reduced.interpolationQuality = .high
        reduced.draw(laid, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        guard let small = reduced.makeImage() else { throw refusal }
        return Picture(texture: texture, small: small)
    }

    private var smallSize: (width: Int, height: Int) {
        let share = min(1, CGFloat(ReelFlow.longEdge) / CGFloat(max(width, height)))
        return (max(1, Int((CGFloat(width) * share).rounded())), max(1, Int((CGFloat(height) * share).rounded())))
    }

    /// The flow both ways, or a dissolve: when the two disagree too much, or (`failed`) when it could not be made.
    func change(from a: Picture, to b: Picture) -> Change {
        guard let unit, let forward = try? sight.flow(a.small, b.small, unit), let backward = try? sight.flow(b.small, a.small, unit) else {
            return Change(meshes: nil, disagreement: 1, failed: true)
        }
        let (onto, home) = (forward.alongEdges(of: a.small), backward.alongEdges(of: b.small))
        let there = ReelMesh(onto, back: home), back = ReelMesh(home, back: onto)
        let disagreement = (there.disagreement + back.disagreement) / 2
        guard disagreement <= Self.dissolveAbove else { return Change(meshes: nil, disagreement: disagreement) }
        guard let up = upload(there), let down = upload(back) else { return Change(meshes: nil, disagreement: disagreement, failed: true) }
        return Change(meshes: (up, down), disagreement: disagreement)
    }

    /// Draws the frame `t` of the way (0: `a`, 1: `b`) into the buffer. Nil for `change` is a dissolve too.
    func draw(_ a: Picture, _ b: Picture, _ change: Change?, at t: Float, into buffer: CVPixelBuffer) throws {
        let refusal = ReelVideo.Problem.failed("A video frame could not be drawn.")
        let kind = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        kind.usage = .renderTarget
        guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue(),
              let out = device.makeTexture(descriptor: kind, iosurface: surface, plane: 0), let commands = queue.makeCommandBuffer() else { throw refusal }

        let summing = MTLRenderPassDescriptor()
        summing.colorAttachments[0].texture = sums
        summing.colorAttachments[0].loadAction = .clear
        summing.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        summing.colorAttachments[0].storeAction = .store
        guard let pushes = commands.makeRenderCommandEncoder(descriptor: summing) else { throw refusal }
        if let meshes = change?.meshes {
            pushes.setRenderPipelineState(push)
            for (mesh, picture, along, share) in [(meshes.there, a, t, 1 - t), (meshes.back, b, 1 - t, t)] {
                var how = SIMD2<Float>(along, share)
                pushes.setVertexBuffer(mesh.points, offset: 0, index: 0)
                pushes.setVertexBytes(&how, length: MemoryLayout.size(ofValue: how), index: 1)
                pushes.setFragmentTexture(picture.texture, index: 0)
                pushes.drawIndexedPrimitives(type: .triangle, indexCount: mesh.count, indexType: .uint32, indexBuffer: mesh.indices, indexBufferOffset: 0)
            }
        }
        pushes.endEncoding()

        let settling = MTLRenderPassDescriptor()
        settling.colorAttachments[0].texture = out
        settling.colorAttachments[0].loadAction = .dontCare
        settling.colorAttachments[0].storeAction = .store
        guard let last = commands.makeRenderCommandEncoder(descriptor: settling) else { throw refusal }
        last.setRenderPipelineState(settle)
        last.setFragmentTexture(sums, index: 0)
        last.setFragmentTexture(a.texture, index: 1)
        last.setFragmentTexture(b.texture, index: 2)
        var share = t
        last.setFragmentBytes(&share, length: MemoryLayout<Float>.size, index: 0)
        last.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        last.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
    }

    private func upload(_ mesh: ReelMesh) -> Uploaded? {
        var indices: [UInt32] = []
        indices.reserveCapacity(mesh.columns * mesh.rows * 6)
        let line = UInt32(mesh.columns + 1)
        for j in 0..<UInt32(mesh.rows) {
            for i in 0..<UInt32(mesh.columns) {
                let p = j * line + i
                indices += [p, p + 1, p + line, p + 1, p + line + 1, p + line]
            }
        }
        guard let points = device.makeBuffer(bytes: mesh.points, length: mesh.points.count * MemoryLayout<Float>.stride),
              let order = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride) else { return nil }
        return Uploaded(points: points, indices: order, count: indices.count)
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// Every layer adds its colour times its weight and the weight itself; the last pass divides. A plain dissolve is
    /// added at a very small weight, so it shows only where nothing better reaches (and alone when there are no meshes).
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    constant float scale = 64;      // keeps the smallest weights exact in half floats
    constant float least = 0.00001; // the plain dissolve's weight
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);

    struct Pushed { float4 position [[position]]; float2 place; float weight; };

    vertex Pushed reelPush(uint id [[vertex_id]], const device float *points [[buffer(0)]], constant float2 &how [[buffer(1)]]) {
        const device float *p = points + id * 5;
        float t = how.x;
        float2 place = float2(p[0], p[1]);
        float2 at = place + t * float2(p[2], p[3]);
        Pushed out;
        out.position = float4(at.x * 2 - 1, 1 - at.y * 2, 0, 1);
        out.place = place;
        out.weight = how.y * p[4];
        return out;
    }

    fragment float4 reelWeigh(Pushed in [[stage_in]], texture2d<float> photo [[texture(0)]]) {
        // Toward the photo's own edge it gives way, so an edge drawn into the frame is not a hard line.
        float2 inside = min(in.place, 1 - in.place);
        // How far this triangle is stretched (its longest pull on one photo pixel) or folded over (a negative area). A
        // torn one still fills a hole that nothing else reaches.
        float2 size = float2(photo.get_width(), photo.get_height());
        float2 right = dfdx(in.place) * size, down = dfdy(in.place) * size;
        float area = right.x * down.y - right.y * down.x;
        float stretch = max(length(right), length(down)) / max(abs(area), 1e-6);
        float whole = area > 0 ? max(1 - smoothstep(1.3, 2.0, stretch), 0.00005) : 0;
        float weight = scale * in.weight * whole * mix(0.02, 1.0, smoothstep(0.0, 0.04, min(inside.x, inside.y)));
        return float4(photo.sample(smooth, in.place).rgb * weight, weight);
    }

    struct Whole { float4 position [[position]]; };

    vertex Whole reelWhole(uint id [[vertex_id]]) {
        return { float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1) };
    }

    fragment float4 reelSettle(Whole in [[stage_in]], texture2d<float> sums [[texture(0)]], texture2d<float> a [[texture(1)]],
                               texture2d<float> b [[texture(2)]], constant float &t [[buffer(0)]]) {
        uint2 p = uint2(in.position.xy);
        float4 sum = sums.read(p);
        float3 dissolve = mix(a.read(p).rgb, b.read(p).rgb, t);
        return float4((sum.rgb + scale * least * dissolve) / (sum.a + scale * least), 1);
    }
    """
}
