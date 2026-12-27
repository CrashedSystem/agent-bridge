# 01. 아키텍처 및 기술 스택 — Android AI 백그라운드 기기 제어 (Shizuku + VirtualDisplay)

## 문서 구성 (Document Map)

이 계획서 세트는 AI 코딩 에이전트가 기존 Android(또는 Flutter/React Native + Android 네이티브) 프로젝트에 **Shizuku 기반 백그라운드 가상 디스플레이 제어 및 AI 도구 연동 기능**을 안전하게 추가할 수 있도록 4개 문서로 구성됩니다.

| 파일명 | 역할 |
|---|---|
| `01-architecture-and-stack.md` | 시스템 개요, 계층 아키텍처, 기술 스택, 디렉터리 구조, 핵심 설계 결정 |
| `02-implementation-spec.md` | Binder/Bundle 프로토콜, 가상 디스플레이·UiAutomation·입력 주입 명세, 화면 압축 포맷, AI 도구 스키마, 안전 게이트 |
| `03-task-roadmap.md` | Phase 1~4 단계별 구현 로드맵, 의존성, 구체적 검증 및 인수 기준 |
| `04-ai-implementation-prompt.md` | AI 코딩 에이전트에게 바로 복사·전달하여 기능 구현을 지시하는 마스터 프롬프트 |

---

## 1. 프로젝트 목표 및 범위

### 핵심 목표
사용자가 스마트폰 메인 화면을 평소대로 사용하는 동안, AI 에이전트가 **Shizuku 특권 프로세스(`shell` UID 2000 / `root` UID 0)** 안에 생성한 **독립 가상 디스플레이** 위에서 앱을 실행·관찰·조작할 수 있는 기능을 구현합니다.

### 기본 전제 및 가정 (Assumptions)
대상 프로젝트의 세부 스택이 지정되지 않았으므로, 실무에서 가장 이식성이 높은 아래 기본값을 채택합니다. (기존 프로젝트 구조에 맞춰 경로만 매핑합니다.)

- **대상 플랫폼**: Android 14 (API 34) 이상 (가상 디스플레이 `OWN_FOCUS` 플래그 필수)
- **네이티브 언어**: Kotlin (JVM 17+, Android Gradle Plugin 8+)
- **특권 채널**: Shizuku API `13.1.5` (Sui 호환 포함); 추후 Self-ADB(`app_process`) 확장이 가능하도록 전송 계층과 실행 코어 분리
- **AI 연동 계층**: JSON 기반 도구 호출(MCP 또는 Function Calling) — 고정 스키마 노출로 프롬프트/KV 캐시 무효화 방지
- **보안 원칙**: 프롬프트 인젝션 방어는 프롬프트가 아닌 **네이티브 `SafetyGate`**에서 최종 강제

---

## 2. 시스템 아키텍처

```mermaid
flowchart TB
    AI["AI 에이전트 (메인 모델 / 고속 오퍼레이터)"]
    Catalog["고정 도구 카탈로그 (open / screen / tap / type / scroll / key / run / handoff)"]
    Gate["SafetyGate + 사용자 확인 카드 (오버레이 / 알림)"]
    Driver["BackgroundDisplay (PhoneDriver 구현체 · b1, b2 화면 ID)"]
    Starter["ShizukuStarter (UserService 바인딩 · 권한 관리)"]

    subgraph Priv["Shizuku 특권 프로세스 (UID 2000 shell / UID 0 root)"]
        Service["PrivilegedDisplayService (IPrivilegedDisplay Binder)"]
        Host["PrivilegedDisplayHost (OwnerScopes · 작업별 격리 · 최대 3슬롯)"]
        Core["PrivilegedDisplayCore (가상 디스플레이 · 입력 주입 · 캡처)"]
        Tree["PrivilegedTreeAccess (짧은 트랜잭션 UiAutomation)"]
    end

    subgraph OS["Android 14+ 시스템 서비스"]
        DM["DisplayManager (VirtualDisplay + ImageReader)"]
        ATM["ActivityTaskManager (launchDisplayId / removeTask)"]
        IM["InputManager (setDisplayId + injectInputEvent)"]
        AM["IAccessibilityManager (UiTestAutomationService)"]
    end

    AI --> Catalog
    Catalog --> Gate
    Gate --> Driver
    Driver --> Starter
    Starter -->|"Binder IPC (Bundle)"| Service
    Service --> Host
    Host --> Core
    Core --> Tree
    Core --> DM
    Core --> ATM
    Core --> IM
    Tree --> AM
```

### 계층별 책임 분리

| 계층 | 실행 프로세스 | 핵심 책임 |
|---|---|---|
| **AI 도구 인터페이스** | 앱 또는 로컬 에이전트 브리지 | 고정 도구 스키마 노출, `AGENTS.md` 행동 지침 제공, 압축 화면 텍스트 반환 |
| **안전 게이트 (`SafetyGate`)** | 앱 프로세스 | 차단 앱(은행/결제), 시스템 설정, 비밀번호·인증코드 입력 차단, 민감 동작 네이티브 승인 대기 |
| **드라이버 (`BackgroundDisplay`)** | 앱 프로세스 | `b<n>` 화면 스냅샷 관리, 요소 번호 매핑, 재검증, 작업 종료 시 해제 확인 |
| **전송 계층 (`ShizukuStarter`)** | 앱 프로세스 | Shizuku/Sui 설치·실행·권한 확인, `UserService` 바인딩 및 비정상 종료 시 재연결/회수 |
| **특권 호스트 (`PrivilegedDisplayHost`)** | Shizuku 프로세스 | 호출자 UID 검증, `owner` 토큰별 스코프 격리(최대 3개), 릴리스 영수증 발급 |
| **특권 코어 (`PrivilegedDisplayCore`)** | Shizuku 프로세스 | 가상 디스플레이 생성/해제, 앱 실행, `UiAutomation` 트리 조회, `ImageReader` 캡처, `InputEvent` 주입 |

---

## 3. 선정 기술 스택

| 영역 | 기술 / 라이브러리 | 선정 이유 |
|---|---|---|
| **특권 실행 채널** | `dev.rikka.shizuku:api:13.1.5`, `dev.rikka.shizuku:provider:13.1.5` | 루팅 없이 무선 디버깅 기반 `shell` UID(2000) 프로세스 구동, Sui(루트) 자동 호환 |
| **IPC 직렬화** | 수동 `Binder` (`IPrivilegedDisplay.Stub`) + `android.os.Bundle` | AIDL 빌드 의존성 제거, Kotlin 단일 타입 체크, 추후 Self-ADB 프레임 소켓과 페이로드 100% 공유 |
| **화면 캡처** | `android.media.ImageReader` (`RGBA_8888`, maxImages=2) | `VirtualDisplay` 출력 Surface에 직접 연결해 별도 `MediaProjection` 승인 없이 오프스크린 캡처 |
| **UI 트리 조회** | `UiAutomation` + `IAccessibilityManager` (리플렉션) | 사용자의 기존 접근성 서비스를 중단하지 않고(`FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES`) 가상 디스플레이 노드만 단기 트랜잭션으로 조회 |
| **입력 주입** | `InputEvent.setDisplayId` + `InputManager.injectInputEvent` | 접근성 제스처 한계 없이 가상 디스플레이 ID로 정확한 터치·스와이프·키 이벤트 전달 |
| **선택적 OCR** | Google ML Kit Text Recognition (온디바이스) | 게임·Flutter·WebView 등 UI 트리가 빈약한 화면(`POOR_TREE`) 보조 |

---

## 4. 권장 디렉터리 구조

기존 Android 모듈(`app/src/main/kotlin/<your_package>/`) 아래에 독립 패키지로 격리합니다.

```text
phone/
├── PhoneToolCatalog.kt          # 고정 AI 도구 스키마 및 설명
├── PhoneAgentPrompt.kt          # AI 행동 지침(시스템 프롬프트 / AGENTS 섹션)
├── SafetyGate.kt                # 차단 앱, 민감 단어, 승인 정책, 프롬프트 인젝션 방어
├── ScreenFormat.kt              # UI 트리 압축 포맷터 ([1], +, ⚠, 마스킹)
└── background/
    ├── IPrivilegedDisplay.kt        # 수동 Binder 인터페이스 (Bundle in/out)
    ├── PrivilegedProtocol.kt        # OP 상수, 에러 코드, 프로토콜 버전
    ├── PrivilegedDisplayService.kt  # Shizuku UserService 진입점 (@Keep, UID 검증)
    ├── PrivilegedDisplayHost.kt     # OwnerScopes 기반 멀티 스코프 라우터
    ├── PrivilegedDisplayCore.kt     # 가상 디스플레이, 앱 실행, 입력 주입, 캡처
    ├── PrivilegedTreeAccess.kt      # 짧은 트랜잭션 UiAutomation 래퍼
    ├── BackgroundPolicy.kt          # Android 14+ 체크, 뷰포트, 민감 판정, 보안 창 인계
    ├── BackgroundControl.kt         # Shizuku 채널 수명 및 슬롯 관리
    ├── BackgroundDisplay.kt         # 앱 측 드라이버 (b<n> 화면 ID, 요소 매핑)
    └── ShizukuStarter.kt            # Shizuku/Sui 상태·권한·UserService 바인딩
```

---

## 5. 핵심 설계 결정 (Architecture Decision Records)

1. **포커스·키보드 완전 격리**: 가상 디스플레이 플래그에 `OWN_FOCUS`와 `STEAL_TOP_FOCUS_DISABLED`를 필수 포함하고, `setImePolicyHide(displayId)`로 가상 화면 키보드가 메인 화면에 노출되지 않게 합니다. 플래그 리플렉션이 하나라도 실패하면 구형 ROM에서 메인 화면 포커스를 뺏지 않도록 즉시 `displayUnsupported`로 중단합니다.
2. **`VIRTUAL_DISPLAY_FLAG_SECURE` 의도적 미요청**: 은행·결제·DRM 보호 화면을 우회 캡처하지 않도록 `SECURE` 플래그를 절대 추가하지 않습니다.
3. **권한 상태와 무관한 고정 도구 스키마**: AI 도구 목록은 Shizuku 연결 여부에 따라 동적으로 빼거나 바꾸지 않고 고정 유지합니다. 실행 불가 시 도구 응답으로 원인과 해결 안내를 반환해 LLM의 KV 캐시 효율을 유지합니다.
4. **불확실한 동작의 자동 재시도 금지**: `injectInputEvent` 타임아웃이나 연결 끊김 시 실제 입력이 이미 전달됐을 수 있으므로(결제·전송 중복 위험), 자동 재시도나 채널 전환 재전송을 금지하고 화면 재조회 후 판단하게 합니다.
5. **강제 회수 안전장치**: 작업 종료 시 `OP_RELEASE` 영수증을 받지 못하면 Shizuku UserService 연결을 끊어 프로세스를 종료시키고, Android OS가 해당 프로세스 소유의 모든 `VirtualDisplay`를 자동 회수하도록 보장합니다.
