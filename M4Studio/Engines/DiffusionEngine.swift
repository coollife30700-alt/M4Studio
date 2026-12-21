import CoreGraphics
import Foundation
import MLX
import StableDiffusion

@MainActor
final class DiffusionEngine {
    private var cachedContainer: ModelContainer<TextToImageGenerator>?
    private var cachedPreset: DiffusionPresetKind?

    var isLoaded: Bool { cachedContainer != nil }

    func generate(
        preset: DiffusionPresetKind,
        prompt: String,
        negativePrompt: String,
        steps: Int,
        conserveMemory: Bool,
        onStatus: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double) -> Void,
        onIntermediateImage: @escaping @Sendable (CGImage) -> Void
    ) async throws -> CGImage {
        let sdConfig: StableDiffusionConfiguration = switch preset {
        case .sdxlTurbo:
            .presetSDXLTurbo
        case .sd21Base:
            .presetStableDiffusion21Base
        case .zImageQ3KM, .zImageQ4KM, .zImageQ6K, .qwen21TurboQ4KM, .qwen21OmniQ40:
            .presetSDXLTurbo
        }

        onStatus("모델 가중치 확인/다운로드 중...")
        do {
            try await sdConfig.download { progress in
                if progress.fractionCompleted < 0.99 {
                    onProgress(progress.fractionCompleted * 0.4)
                }
            }
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorNotConnectedToInternet {
                onStatus("오프라인 캐시에서 로드 중...")
            } else {
                throw error
            }
        }

        let loadConfig = LoadConfiguration(float16: true, quantize: true)

        let container: ModelContainer<TextToImageGenerator>
        if !conserveMemory, let existing = cachedContainer, cachedPreset == preset {
            container = existing
        } else {
            await unload()
            onStatus("4-bit 양자화 모델 메모리 로드 중...")
            let created = try ModelContainer<TextToImageGenerator>.createTextToImageGenerator(
                configuration: sdConfig,
                loadConfiguration: loadConfig
            )
            await created.setConserveMemory(conserveMemory)
            if !conserveMemory {
                self.cachedContainer = created
                self.cachedPreset = preset
            }
            container = created
        }

        let clampedSteps = max(1, min(steps, preset.maxSteps8GB))
        let baseParams = sdConfig.defaultParameters()

        let finalImage: CGImage = try await container.performTwoStage { generator in
            var parameters = baseParams
            parameters.prompt = prompt
            parameters.negativePrompt = negativePrompt
            parameters.steps = clampedSteps

            let latents: DenoiseIterator = generator.generateLatents(parameters: parameters)
            return (generator.detachedDecoder(), latents)
        } second: { decoder, latents in
            var lastXt: MLXArray?
            for (index, xt) in latents.enumerated() {
                lastXt = nil
                eval(xt)
                lastXt = xt

                let stepIndex = index + 1
                onStatus("Metal GPU 디노이징 중... (\(stepIndex)/\(clampedSteps))")
                onProgress(0.4 + 0.55 * (Double(stepIndex) / Double(clampedSteps)))

                if clampedSteps >= 8 && stepIndex % 4 == 0 {
                    let previewDecoded = decoder(xt)
                    let previewRaster = (previewDecoded * 255).asType(.uint8).squeezed()
                    let previewCG = Image(previewRaster).asCGImage()
                    onIntermediateImage(previewCG)
                }
            }

            guard let finalLatent = lastXt else {
                throw NSError(
                    domain: "M4Studio.DiffusionEngine",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: "생성된 latent가 비어 있습니다."]
                )
            }

            onStatus("VAE 디코딩 중...")
            let decoded = decoder(finalLatent)
            eval(decoded)
            let raster = (decoded * 255).asType(.uint8).squeezed()
            return Image(raster).asCGImage()
        }

        onProgress(1.0)
        return finalImage
    }

    func unload() async {
        cachedContainer = nil
        cachedPreset = nil
        Memory.clearCache()
    }
}
