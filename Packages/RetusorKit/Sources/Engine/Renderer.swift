import CoreGraphics
import Edits
import Foundation
import Metal

/// Draws a photo with its edits. Each stage's last result is kept, so a slider reruns only what comes after it.
public actor Renderer {
    let gpu: GPU
    /// One for the screen and one for the histogram, so that neither pushes out the other's.
    private var caches: [Caching: StageCache] = [:]
    private let denoise = DenoiseStage()
    private let geometry = GeometryStage()
    private let stages: [any RenderStage] = [LookStage(), LightStage(), DevelopStage(), PrintStage(), FinishStage()]
    private struct Local {
        let photo, version: UUID
        let texture: PooledTexture
        /// Done when the GPU is. Nil until it's sent there.
        var work: Task<Void, any Error>?
    }

    /// The surroundings in the open photo, with and without its strokes.
    private var locals: [Local] = []
    private var aberrations: [(photo: UUID, value: ChromaticAberration)] = []

    public init(device: MTLDevice) throws { gpu = try GPU(device: device) }

    /// The size of the finished picture at full scale.
    public nonisolated func outputSize(_ settings: EditSettings, source: SourceImage) -> PixelSize {
        GeometryTransform(settings.geometry, distortion: settings.optics.distortion, source: source.size).outputSize
    }

    public func render(_ request: RenderRequest, source: SourceImage) async throws -> RenderedFrame {
        let start = ContinuousClock.now
        let plan = try RenderPlan(request, source: source)
        let result = try await drawn(plan, caching: request.caching)
        var image = result.image
        if case .clipping(let highlights, let shadows) = request.overlay, highlights || shadows {
            var judged = image, peak = plan.peak
            if plan.isHDR, plan.peak != RenderRequest.brightest {
                var bright = request
                bright.peak = RenderRequest.brightest
                (judged, peak) = (try await drawn(try RenderPlan(bright, source: source), caching: request.caching, keeps: false).image, bright.peak)
            }
            image = try await marked(image, by: judged, highlights: highlights, shadows: shadows, peak: peak)
        }
        return RenderedFrame(region: plan.region, scale: plan.scale, peak: plan.peak, hasAlpha: source.hasAlpha || plan.settings.cutout != nil, milliseconds: (ContinuousClock.now - start) / .milliseconds(1),
                             computed: result.computed, image: image)
    }

    /// Waits for the GPU as well.
    private func drawn(_ plan: RenderPlan, caching: Caching, keeps: Bool = true) async throws -> (image: StageImage, computed: [Stage]) {
        let result = try draw(plan, caching: caching, keeps: keeps)
        do {
            try await result.work.value
        } catch {
            caches.removeAll()
            locals.removeAll()
            gpu.masks.removeAll()
            throw error
        }
        return (result.image, result.computed)
    }

    /// Hands the GPU every stage that has something new to do. No other render can cut in: there's no `await` here. Without `keeps`
    /// it takes what's in the cache, and leaves it as it is.
    private func draw(_ plan: RenderPlan, caching: Caching, keeps: Bool = true) throws -> (image: StageImage, work: Task<Void, any Error>, computed: [Stage]) {
        let active = stages.compactMap { stage in stage.key(plan).map { (stage: stage, key: $0) } }
        // Each stage is given the pixels around its result that it and the ones after it look at.
        var grids = [plan.grid]
        for (stage, _) in active.reversed() { grids.insert(grids[0].expanded(by: stage.margin(plan)), at: 0) }

        let cleaning = denoise.work(plan, for: grids[0])
        var names: [Stage] = [], keys: [StageKey] = []
        func add(_ stage: Stage, _ key: AnyHashable, _ grid: GridRect?) {
            names.append(stage)
            keys.append((keys.last ?? StageKey()).adding(stage).adding(key).adding(grid))
        }
        if let cleaning { add(.denoise, cleaning.key, nil) }
        add(.geometry, geometry.key(plan, grid: grids[0]), nil)
        for (index, item) in active.enumerated() { add(item.stage.stage, item.key, grids[index + 1]) }

        // The last result that still holds is where the work starts.
        let photo = plan.source.photo, version = plan.source.id
        var found: (index: Int, entry: StageCache.Entry)?
        for index in names.indices.reversed() where found == nil {
            if let entry = caches[caching]?.entry(names[index], keys[index], version: version) { found = (index, entry) }
        }
        if let found, found.index == names.count - 1 { return (found.entry.image, found.entry.work, []) }

        guard let commands = gpu.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw EngineError.allocation }
        var results: [(stage: Stage, key: StageKey, image: StageImage)] = []
        let hadLocal = locals.contains { $0.version == version }
        var earlier = [found?.entry.work].compactMap(\.self)
        gpu.masks.begin()
        do {
            var image = found?.entry.image
            for index in ((found?.index ?? -1) + 1)..<names.count {
                var next: StageImage
                switch names[index] {
                case .denoise:
                    next = try denoise.encode(cleaning!, plan: plan, gpu: gpu, encoder: encoder)
                case .geometry:
                    let part = image.map { SourcePart(texture: $0.color.texture, rect: cleaning!.rect) }
                        ?? SourcePart(texture: plan.source.color, rect: CGRect(origin: .zero, size: plan.source.size.cgSize))
                    let local = try local(plan.source, encoder: encoder)
                    if let work = local.work { earlier.append(work) }
                    next = try geometry.encode(part, local: local.texture.texture, aberration: aberration(plan), grid: grids[0],
                                               plan: plan, gpu: gpu, encoder: encoder)
                default:
                    let step = index - (names.count - active.count)
                    next = try active[step].stage.encode(image!, grid: grids[step + 1], plan: plan, gpu: gpu, encoder: encoder)
                }
                // The stages up to the film may want it.
                if names[index].rawValue < Stage.light.rawValue, next.cut == nil { next.cut = image?.cut }
                results.append((names[index], keys[index], next))
                image = next
            }
        } catch {
            encoder.endEncoding()
            // Never sent to the GPU, so there's nothing in it.
            if !hadLocal { locals.removeAll { $0.version == version } }
            gpu.masks.removeAll()
            throw error
        }
        encoder.endEncoding()
        let work = submit(commands, holding: results.map(\.image), after: earlier + gpu.masks.earlier)
        gpu.masks.sent(work)
        if !hadLocal, let index = locals.firstIndex(where: { $0.version == version }) { locals[index].work = work }
        if keeps, caching != .none {
            for result in results { caches[caching, default: StageCache()].store(.init(key: result.key, image: result.image, work: work), result.stage, photo: photo, version: version) }
        }
        return (results[results.count - 1].image, work, results.map(\.stage))
    }

    /// Paints over a finished frame what's clipped in the same frame as bright as the photo is.
    private func marked(_ image: StageImage, by judged: StageImage, highlights: Bool, shadows: Bool, peak: Double) async throws -> StageImage {
        guard let commands = gpu.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw EngineError.allocation }
        struct Uniforms { var highlights, shadows: UInt32, peak: Float }
        let color: PooledTexture
        do {
            color = try gpu.pool.texture(image.grid.width, image.grid.height)
            try gpu.run("overlay_clipping", on: encoder, textures: [image.color.texture, judged.color.texture, color.texture], uniforms: Uniforms(highlights: highlights ? 1 : 0, shadows: shadows ? 1 : 0, peak: Float(peak)),
                        size: (image.grid.width, image.grid.height))
        } catch {
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()
        let result = StageImage(color: color, surroundings: nil, grid: image.grid)
        try await submit(commands, holding: [image, judged, result]).value
        return result
    }

    private func aberration(_ plan: RenderPlan) -> ChromaticAberration {
        guard plan.settings.optics.removeChromaticAberration else { return .none }
        // It's the lens's, whatever was painted over.
        if let measured = aberrations.first(where: { $0.photo == plan.source.photo }) { return measured.value }
        let value = ChromaticAberration.measure(plan.source.untouched ?? plan.source)
        aberrations.append((plan.source.photo, value))
        if aberrations.count > 2 { aberrations.removeFirst() }
        return value
    }

    private func local(_ source: SourceImage, encoder: MTLComputeCommandEncoder) throws -> Local {
        if let made = locals.first(where: { $0.version == source.id }) { return made }
        let local = Local(photo: source.photo, version: source.id, texture: try LocalLuminance.encode(source, gpu: gpu, encoder: encoder))
        locals.removeAll { $0.photo != local.photo }
        locals.append(local)
        if locals.count > StageCache.versions { locals.removeFirst() }
        return local
    }

    /// Starts the GPU. The task ends with it, and keeps the textures it writes from being reused until then. It fails too if
    /// `earlier` work did, whose results it reads.
    func submit(_ commands: MTLCommandBuffer, holding images: [StageImage], after earlier: [Task<Void, any Error>] = []) -> Task<Void, any Error> {
        let (done, finish) = AsyncStream.makeStream(of: String?.self)
        commands.addCompletedHandler { commands in
            finish.yield(commands.error?.localizedDescription)
            finish.finish()
        }
        commands.commit()
        let textures = images.flatMap { [$0.color, $0.surroundings, $0.colorGain, $0.grain, $0.cut?.bright] }
        return Task {
            for work in earlier { try await work.value }
            for await error in done { if let error { throw EngineError.failed(error) } }
            withExtendedLifetime(textures) {}
        }
    }
}
