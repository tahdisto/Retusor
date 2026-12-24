import CoreGraphics
import Edits
import Foundation
import Metal

/// Draws a photo with its edits. Each stage's last result is kept, so a slider reruns only what comes after it.
public actor Renderer {
    let gpu: GPU
    private var cache = StageCache()
    private let geometry = GeometryStage()
    private let stages: [any RenderStage] = [ToneStage(), EffectsStage(), DevelopStage(), FinishStage()]
    /// Each photo's surroundings, made once.
    private var locals: [(photo: UUID, texture: PooledTexture)] = []

    public init(device: MTLDevice) throws { gpu = try GPU(device: device) }

    /// The size of the finished picture at full scale.
    public nonisolated func outputSize(_ settings: EditSettings, source: SourceImage) -> PixelSize {
        GeometryTransform(settings.geometry, distortion: settings.optics.distortion, source: source.size).outputSize
    }

    public func render(_ request: RenderRequest, source: SourceImage) async throws -> RenderedFrame {
        let start = ContinuousClock.now
        let plan = try RenderPlan(request, source: source)
        let result = try draw(plan, caches: request.caches)
        do {
            try await result.work.value
        } catch {
            cache.removeAll()
            locals.removeAll()
            throw error
        }
        return RenderedFrame(region: plan.region, scale: plan.scale, milliseconds: (ContinuousClock.now - start) / .milliseconds(1),
                             computed: result.computed, image: result.image)
    }

    /// Hands the GPU every stage that has something new to do. No other render can cut in: there's no `await` here.
    private func draw(_ plan: RenderPlan, caches: Bool) throws -> (image: StageImage, work: Task<Void, any Error>, computed: [Stage]) {
        let active = stages.compactMap { stage in stage.key(plan).map { (stage: stage, key: $0) } }
        // Each stage is given the pixels around its result that it and the ones after it look at.
        var grids = [plan.grid]
        for (stage, _) in active.reversed() { grids.insert(grids[0].expanded(by: stage.margin(plan)), at: 0) }

        var keys = [StageKey().adding(geometry.key(plan, grid: grids[0]))]
        for (index, item) in active.enumerated() { keys.append(keys[index].adding(item.stage.stage).adding(item.key).adding(grids[index + 1])) }
        let names = [Stage.geometry] + active.map(\.stage.stage)

        // The last result that still holds is where the work starts.
        let photo = plan.source.id
        var found: (index: Int, entry: StageCache.Entry)?
        for index in names.indices.reversed() where caches && found == nil {
            if let entry = cache.entry(names[index], keys[index], photo: photo) { found = (index, entry) }
        }
        if let found, found.index == names.count - 1 { return (found.entry.image, found.entry.work, []) }

        guard let commands = gpu.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw EngineError.allocation }
        var results: [(stage: Stage, key: StageKey, image: StageImage)] = []
        do {
            var image: StageImage
            if let found {
                image = found.entry.image
            } else {
                let local = try local(plan.source, encoder: encoder)
                image = try geometry.encode(plan.source.color, local: local.texture, grid: grids[0], plan: plan, gpu: gpu, encoder: encoder)
                results.append((.geometry, keys[0], image))
            }
            for index in (found?.index ?? 0)..<active.count {
                image = try active[index].stage.encode(image, grid: grids[index + 1], plan: plan, gpu: gpu, encoder: encoder)
                results.append((names[index + 1], keys[index + 1], image))
            }
        } catch {
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()
        let work = submit(commands, holding: results.map(\.image))
        if caches {
            for result in results { cache.store(.init(key: result.key, image: result.image, work: work), result.stage, photo: photo) }
        }
        return (results[results.count - 1].image, work, results.map(\.stage))
    }

    private func local(_ source: SourceImage, encoder: MTLComputeCommandEncoder) throws -> PooledTexture {
        if let made = locals.first(where: { $0.photo == source.id }) { return made.texture }
        let texture = try LocalLuminance.encode(source, gpu: gpu, encoder: encoder)
        locals.append((source.id, texture))
        if locals.count > StageCache.photos { locals.removeFirst() }
        return texture
    }

    /// Starts the GPU. The task ends with it, and keeps the textures it writes from being reused until then.
    func submit(_ commands: MTLCommandBuffer, holding images: [StageImage]) -> Task<Void, any Error> {
        let (done, finish) = AsyncStream.makeStream(of: String?.self)
        commands.addCompletedHandler { commands in
            finish.yield(commands.error?.localizedDescription)
            finish.finish()
        }
        commands.commit()
        let textures = images.flatMap { [$0.color, $0.surroundings] }
        return Task {
            for await error in done { if let error { throw EngineError.failed(error) } }
            withExtendedLifetime(textures) {}
        }
    }
}
