import Foundation

enum MemoryTier: String, Sendable {
    case optimal = "8GB 최적"
    case light = "초경량"
    case tight = "8GB 주의 (단독 실행)"
}

struct LLMModelPreset: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let repoID: String
    let estimatedRAMGB: Double
    let memoryTier: MemoryTier
    let summary: String
}

enum DiffusionPresetKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case sdxlTurbo = "sdxl-turbo"
    case sd21Base = "sd-2.1-base"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sdxlTurbo:
            return "SDXL Turbo (MLX Quantized)"
        case .sd21Base:
            return "Stable Diffusion 2.1 Base (MLX Quantized)"
        }
    }

    var estimatedRAMGB: Double {
        switch self {
        case .sdxlTurbo: return 2.8
        case .sd21Base: return 2.1
        }
    }

    var defaultSteps: Int {
        switch self {
        case .sdxlTurbo: return 2
        case .sd21Base: return 15
        }
    }

    var maxSteps8GB: Int {
        switch self {
        case .sdxlTurbo: return 4
        case .sd21Base: return 20
        }
    }

    var memoryTier: MemoryTier {
        switch self {
        case .sdxlTurbo: return .optimal
        case .sd21Base: return .light
        }
    }

    var summary: String {
        switch self {
        case .sdxlTurbo:
            return "1~4 스텝 고속 고화질 생성 · M4 Metal GPU 4-bit 양자화"
        case .sd21Base:
            return "가벼운 메모리 사용 · 네거티브 프롬프트 지원"
        }
    }
}

enum ModelCatalog {
    static let llmPresets: [LLMModelPreset] = [
        LLMModelPreset(
            id: "qwen3-4b",
            displayName: "Qwen3 4B (4-bit)",
            repoID: "mlx-community/Qwen3-4B-4bit",
            estimatedRAMGB: 2.6,
            memoryTier: .optimal,
            summary: "한국어·코딩·프롬프트 강화 균형 최상 (M4 ~50 tok/s)"
        ),
        LLMModelPreset(
            id: "qwen2.5-3b",
            displayName: "Qwen2.5 3B Instruct (4-bit)",
            repoID: "mlx-community/Qwen2.5-3B-Instruct-4bit",
            estimatedRAMGB: 2.0,
            memoryTier: .light,
            summary: "빠른 응답과 넉넉한 메모리 여유"
        ),
        LLMModelPreset(
            id: "gemma3-1b",
            displayName: "Gemma 3 1B QAT (4-bit)",
            repoID: "mlx-community/gemma-3-1b-it-qat-4bit",
            estimatedRAMGB: 0.9,
            memoryTier: .light,
            summary: "초고속 경량 모델 · 즉시 로드 및 프롬프트 보조"
        ),
        LLMModelPreset(
            id: "qwen3-8b",
            displayName: "Qwen3 8B (4-bit)",
            repoID: "mlx-community/Qwen3-8B-4bit",
            estimatedRAMGB: 4.7,
            memoryTier: .tight,
            summary: "고성능 추론 (Increased Memory Limit 권장 · 단독 실행)"
        ),
    ]

    static let defaultLLM = llmPresets[0]
    static let defaultDiffusion = DiffusionPresetKind.sdxlTurbo
}
