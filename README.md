# M4 Studio — iPad Pro M4 (8GB) 네이티브 로컬 AI 머신

탈옥이나 JIT 없이 **Apple M4 Metal GPU**로 **로컬 LLM(MLX Swift)** + **로컬 사진 생성(MLX Stable Diffusion 4-bit)** + **내장 OpenAI 호환 `localhost:11434` API 서버**를 하나로 통합한 iPadOS 네이티브 앱입니다.

## 핵심 기능
- **8GB RAM 스마트 스왑 (`MemoryOrchestrator`)**: `os_proc_available_memory()`와 `MLX.Memory`를 실시간 감시하며, LLM과 이미지 모델이 동시에 올라가 Jetsam에 튕기지 않도록 자동 언로드·캐시 퍼지를 수행합니다.
- **원클릭 프롬프트 강화 → 사진 생성 파이프라인**: 한국어로 아이디어를 입력하면 4B LLM이 영문 프롬프트로 강화 → LLM 언로드 & GPU 캐시 비우기 → 4-bit 양자화 SDXL Turbo / SD 2.1로 사진 생성까지 자동으로 이어집니다.
- **내장 OpenAI 호환 API (`127.0.0.1:11434`)**: Apple `Network.framework`로 `/health`, `/v1/models`, `/v1/chat/completions`, `/v1/images/generations`를 제공해 아이패드 단축어(Shortcuts)나 로컬 툴에서 M4 GPU를 호출할 수 있습니다.

## Windows에서 Mac 없이 `.ipa` 빌드 & 아이패드 설치 방법

1. **GitHub 저장소에 푸시**
   ```powershell
   git init
   git add .
   git commit -m "Initial M4 Studio MVP"
   git branch -M main
   git remote add origin https://github.com/<본인아이디>/M4Studio.git
   git push -u origin main
   ```
2. **GitHub Actions에서 자동 빌드 확인**
   - GitHub 저장소 → **Actions** 탭 → **Build iPadOS IPA (M4 Studio)** 완료 대기 (첫 빌드는 MLX 컴파일 포함 약 10~15분 소요).
   - 완료 후 하단 **Artifacts**에서 **`M4Studio-iPadOS-IPA`**(`M4Studio.ipa`) 다운로드.
3. **아이패드 프로 M4에 사이드로딩**
   - Windows에서 **Sideloadly**, 또는 아이패드에서 **SideStore / AltStore**로 `M4Studio.ipa` 설치.
   - **JIT / StikDebug / 루프백 VPN 불필요** (100% Apple Metal 네이티브 실행).

## 프로젝트 구조
- `project.yml` — XcodeGen 프로젝트 정의 (MLX Swift `0.31.4` + `mlx-swift-lm 3.31.4` + `mlx-swift-examples` StableDiffusion)
- `M4Studio/Core/MemoryOrchestrator.swift` — 8GB 메모리 가드 및 LLM↔Diffusion 자동 스왑 파이프라인
- `M4Studio/Core/LocalAPIServer.swift` — 순정 `Network.framework` 기반 OpenAI 호환 HTTP 서버
- `M4Studio/Engines/LLMEngine.swift` — `MLXLLM` + `MLXHuggingFace` 스트리밍 추론 엔진
- `M4Studio/Engines/DiffusionEngine.swift` — `StableDiffusion` 4-bit 양자화 + `conserveMemory` 이미지 생성 엔진
- `M4Studio/UI/` — iPadOS `NavigationSplitView` 기반 4탭 워크스페이스
- `.github/workflows/build-ipa.yml` — 무료 macOS 러너 자동 `.ipa` 빌드 파이프라인
