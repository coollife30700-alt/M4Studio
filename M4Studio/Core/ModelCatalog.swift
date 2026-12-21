import Foundation

enum MemoryTier: String, Sendable {
    case optimal = "8GB 최적"
    case light = "초경량"
    case tight = "8GB 주의 (단독)"
    case iramPlus = "iRAM+ 권장"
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
    case zImageQ4KM = "z-image-turbo-q4_k_m"
    case zImageQ3KM = "z-image-turbo-q3_k_m"
    case zImageQ6K = "z-image-turbo-q6_k"
    case qwen21TurboQ4KM = "qwen-image-2.1-turbo-q4_k_m"
    case qwen21OmniQ40 = "qwen-image-2.1-omni-v0.2-q4_0"
    case sdxlTurbo = "sdxl-turbo"
    case sd21Base = "sd-2.1-base"

    var id: String { rawValue }

    var isZImage: Bool {
        switch self {
        case .zImageQ3KM, .zImageQ4KM, .zImageQ6K: return true
        default: return false
        }
    }

    var isQwenImage21: Bool {
        switch self {
        case .qwen21TurboQ4KM, .qwen21OmniQ40: return true
        default: return false
        }
    }

    var usesMirageEngine: Bool {
        isZImage || isQwenImage21
    }

    var displayName: String {
        switch self {
        case .zImageQ4KM: return "Z-Image-Turbo 6B (GGUF Q4_K · 추천)"
        case .zImageQ3KM: return "Z-Image-Turbo 6B (GGUF Q3_K_M · 안정)"
        case .zImageQ6K: return "Z-Image-Turbo 6B (GGUF Q6_K · 극한 화질)"
        case .qwen21TurboQ4KM: return "Qwen-Image-2.1 Turbo (8스텝 고속 · Q4_K_M)"
        case .qwen21OmniQ40: return "Qwen-Image-2.1 Omni v0.2 (chatrlabs Q4_0)"
        case .sdxlTurbo: return "SDXL Turbo (MLX 4-bit · 초고속)"
        case .sd21Base: return "Stable Diffusion 2.1 Base (MLX 4-bit)"
        }
    }

    var zImageGGUFFilename: String? {
        switch self {
        case .zImageQ3KM: return "z-image-turbo-Q3_K_M-ios.gguf"
        case .zImageQ4KM: return "z_image_turbo-Q4_K.gguf"
        case .zImageQ6K: return "z_image_turbo-Q6_K.gguf"
        case .qwen21TurboQ4KM: return "qwen-image-2.1-turbo-Q4_K_M.gguf"
        case .qwen21OmniQ40: return "qwen-image-2.1-omni-v0.2-Q4_0.gguf"
        default: return nil
        }
    }

    var zImageGGUFDownloadURL: URL? {
        switch self {
        case .zImageQ3KM:
            return URL(string: "https://huggingface.co/jc-builds/Z-Image-Turbo-iOS/resolve/main/z-image-turbo-Q3_K_M.gguf")
        case .zImageQ4KM:
            return URL(string: "https://huggingface.co/leejet/Z-Image-Turbo-GGUF/resolve/main/z_image_turbo-Q4_K.gguf")
        case .zImageQ6K:
            return URL(string: "https://huggingface.co/leejet/Z-Image-Turbo-GGUF/resolve/main/z_image_turbo-Q6_K.gguf")
        case .qwen21TurboQ4KM:
            return URL(string: "https://huggingface.co/unsloth/Qwen-Image-2.1-Turbo-GGUF/resolve/main/qwen-image-2.1-turbo-Q4_K_M.gguf")
        case .qwen21OmniQ40:
            return URL(string: "https://huggingface.co/chatrlabs/Qwen-Image-2.1-Uncensored-Omni-Quantized/resolve/main/omni_v0.2/qwen-image-2.1-omni-v0.2-Q4_0.gguf")
        default:
            return nil
        }
    }

    var defaultCFGScale: Float {
        switch self {
        case .qwen21OmniQ40: return 4.5
        default: return 1.0
        }
    }

    var customSigmas: [Float]? {
        switch self {
        case .qwen21TurboQ4KM:
            // Official sd.cpp qwen-image-2.1-turbo 8-step sigma schedule
            return [1.0, 0.978453, 0.95418, 0.926626, 0.89508, 0.845148, 0.704534, 0.414568, 0.0]
        default:
            return nil
        }
    }

    var estimatedRAMGB: Double {
        switch self {
        case .zImageQ3KM: return 3.9
        case .zImageQ4KM: return 3.9
        case .zImageQ6K: return 5.3
        case .qwen21TurboQ4KM: return 3.9
        case .qwen21OmniQ40: return 3.9
        case .sdxlTurbo: return 2.8
        case .sd21Base: return 2.1
        }
    }

    var defaultSteps: Int {
        switch self {
        case .zImageQ3KM, .zImageQ4KM, .zImageQ6K: return 9
        case .qwen21TurboQ4KM: return 8
        case .qwen21OmniQ40: return 16
        case .sdxlTurbo: return 2
        case .sd21Base: return 15
        }
    }

    var maxSteps8GB: Int {
        switch self {
        case .zImageQ3KM, .zImageQ4KM, .zImageQ6K: return 12
        case .qwen21TurboQ4KM: return 8
        case .qwen21OmniQ40: return 24
        case .sdxlTurbo: return 4
        case .sd21Base: return 20
        }
    }

    var memoryTier: MemoryTier {
        switch self {
        case .zImageQ3KM: return .optimal
        case .zImageQ4KM: return .optimal
        case .zImageQ6K: return .iramPlus
        case .qwen21TurboQ4KM: return .iramPlus
        case .qwen21OmniQ40: return .iramPlus
        case .sdxlTurbo: return .optimal
        case .sd21Base: return .light
        }
    }

    var summary: String {
        switch self {
        case .zImageQ4KM:
            return "6B Single-Stream DiT · 8GB 스윗스팟 최상급 실사·구도·텍스트 (3.86 GB)"
        case .zImageQ3KM:
            return "6B DiT Mirage 공식 iOS 검증 번들 (3.9 GB)"
        case .zImageQ6K:
            return "6-bit 초고화질 · iRAM+ 활성 시 강력 추천 (5.26 GB)"
        case .qwen21TurboQ4KM:
            return "공식 Qwen-Image-2.1 8스텝 터보 · 글자/레이아웃·실사 강점 · iRAM+ 필요 (3.91 GB)"
        case .qwen21OmniQ40:
            return "chatrlabs Omni v0.2 Uncensored · 비터보(CFG 4.5, 16스텝, 느림) · iRAM+ 필요 (3.91 GB)"
        case .sdxlTurbo:
            return "1~4 스텝 초고속 생성 · MLX Metal GPU (구세대 경량)"
        case .sd21Base:
            return "가벼운 메모리 사용 · 네거티브 프롬프트 지원"
        }
    }
}

enum ZImageResolutionPreset: Int, CaseIterable, Identifiable, Sendable {
    case px256 = 256
    case px512 = 512
    case px768 = 768
    case px1024 = 1024

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .px256: return "256×256 (초고속 검증 · 2x→512)"
        case .px512: return "512×512 (빠름 · 2x→1024)"
        case .px768: return "768×768 (고화질 · 2x→1536)"
        case .px1024: return "1024×1024 (원본 대형 · iRAM+)"
        }
    }
}

enum ModelCatalog {
    static let llmPresets: [LLMModelPreset] = [
        LLMModelPreset(
            id: "qwen3.5-4b",
            displayName: "Qwen3.5 4B (4-bit · 최신 권장)",
            repoID: "mlx-community/Qwen3.5-4B-4bit",
            estimatedRAMGB: 2.9,
            memoryTier: .optimal,
            summary: "8GB M4 아이패드 최신 주력 Qwen · 한국어·코딩·추론 대폭 강화 (2.85 GB)"
        ),
        LLMModelPreset(
            id: "qwen3.5-2b",
            displayName: "Qwen3.5 2B (4-bit · 초고속)",
            repoID: "mlx-community/Qwen3.5-2B-4bit",
            estimatedRAMGB: 1.7,
            memoryTier: .light,
            summary: "가볍고 초고속 응답 · 메모리 여유 넉넉 (1.63 GB)"
        ),
        LLMModelPreset(
            id: "qwen3-4b",
            displayName: "Qwen3 4B (4-bit)",
            repoID: "mlx-community/Qwen3-4B-4bit",
            estimatedRAMGB: 2.6,
            memoryTier: .optimal,
            summary: "안정적인 구세대 4B 모델 (2.26 GB)"
        ),
        LLMModelPreset(
            id: "gemma3-1b",
            displayName: "Gemma 3 1B QAT (4-bit)",
            repoID: "mlx-community/gemma-3-1b-it-qat-4bit",
            estimatedRAMGB: 0.9,
            memoryTier: .light,
            summary: "초경량 테스트/즉시 응답용 (0.9 GB)"
        ),
        LLMModelPreset(
            id: "qwen3-8b",
            displayName: "Qwen3 8B (4-bit)",
            repoID: "mlx-community/Qwen3-8B-4bit",
            estimatedRAMGB: 4.7,
            memoryTier: .iramPlus,
            summary: "고성능 추론 (iRAM+ 활성 권장 · 단독 실행)"
        ),
    ]

    static let defaultLLM = llmPresets[0]
    static let defaultDiffusion = DiffusionPresetKind.zImageQ3KM
}
