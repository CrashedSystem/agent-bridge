# 04. AI 코딩 에이전트용 기능 추가 마스터 프롬프트

아래 프롬프트 블록을 그대로 복사해 Claude Code, Codex, Cursor, Gemini CLI 등 사용 중인 AI 코딩 에이전트에 전달하세요. 함께 생성된 `01-architecture-and-stack.md`, `02-implementation-spec.md`, `03-task-roadmap.md` 파일을 프로젝트의 `docs/plans/android-bg-control/` 등에 넣어 두고 경로를 맞추면 가장 정확하게 동작합니다.

---

```markdown
# 작업 지시: Android Shizuku 기반 백그라운드 가상 디스플레이 AI 제어 기능 추가

## 1. 목표
우리 프로젝트에 Android 14(API 34)+ 환경에서 Shizuku 특권 프로세스(`UserService`)와 독립 가상 디스플레이(`VirtualDisplay`)를 이용해, 사용자의 메인 화면을 방해하지 않고 AI 에이전트가 백그라운드에서 안드로이드 앱을 실행·관찰·조작할 수 있는 기능을 추가해 줘.

## 2. 필독 설계 문서
구현 전 아래 3개 문서를 먼저 읽고, 아키텍처·프로토콜·보안 규칙·로드맵을 그대로 준수해:
- `docs/plans/android-bg-control/01-architecture-and-stack.md`
- `docs/plans/android-bg-control/02-implementation-spec.md`
- `docs/plans/android-bg-control/03-task-roadmap.md`

## 3. 내 프로젝트 환경 (필요 시 값 수정)
- **프로젝트 구조**: [예: 순수 Android Kotlin 앱 / Flutter + Android 네이티브 플러그인 / React Native]
- **Android 패키지명**: `[com.example.yourapp]`
- **AI 도구 연동 방식**: [예: MCP 서버 / OpenAI·Gemini Function Calling / 자체 Agent Loop]
- **이번 작업 범위**: Phase 1 ~ Phase 3 완료 (Phase 4는 선택 사항으로 인터페이스만 열어둘 것)

## 4. 구현 시작 전 먼저 할 일 (탐색 및 매핑)
코드를 수정하기 전에 내 저장소를 먼저 탐색해서 다음 항목을 파악하고 짧은 구현 계획을 보고해 줘:
1. Android 모듈 경로 (`build.gradle.kts`, `AndroidManifest.xml`, `proguard-rules.pro`)
2. 기존 AI 도구 등록/호출 지점 및 시스템 프롬프트 주입 지점
3. 새 `phone/` 및 `phone/background/` 패키지를 배치할 정확한 경로

## 5. 절대 지켜야 할 구현 및 보안 제약 (Hard Rules)
1. **호출자 UID 검증 필수**: `PrivilegedDisplayService`의 모든 Binder 트랜잭션은 원본 Binder 스레드에서 `Binder.getCallingUid() == appUid`를 검증할 것.
2. **메인 화면 포커스/키보드 격리**: `VirtualDisplay`는 반드시 `PUBLIC | OWN_CONTENT_ONLY | SUPPORTS_TOUCH | TRUSTED | OWN_FOCUS | STEAL_TOP_FOCUS_DISABLED` 플래그를 모두 리플렉션 검증 후 생성하고, 하나라도 실패하면 `displayUnsupported`를 반환할 것. `setImePolicyHide(displayId)`를 적용할 것.
3. **`FLAG_SECURE` 우회 금지**: `VIRTUAL_DISPLAY_FLAG_SECURE`는 절대 요청하지 말 것. 보안 화면(`secureWindow`)이나 잠금 상태(`deviceLocked`)는 즉시 중단하고 `handoff`할 것.
4. **기존 접근성 서비스 보호**: `UiAutomation`은 짧은 트랜잭션 단위로만 열고 `FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES`를 반드시 지정하며, `finally`에서 즉시 해제할 것.
5. **네이티브 `SafetyGate` 강제**: 은행/결제 앱(`denyPackages`), 시스템 설정, 비밀번호·인증코드 입력란, 우리 앱 자체 화면(`OWN_PACKAGE`)은 프롬프트가 아니라 네이티브 코드에서 차단할 것.
6. **불확실한 동작 재시도 금지**: `injectInputEvent` 타임아웃이나 IPC 단절 시 절대 자동 재시도·중복 실행하지 말 것.
7. **고정 도구 스키마 유지**: AI에 노출되는 도구 목록(`apps`, `open`, `screen`, `tap`, `type`, `scroll`, `key`, `run`, `tap_xy`, `handoff`)은 권한 상태와 무관하게 고정 스키마로 유지할 것.
8. **리소스 누수 방지**: 작업 종료 시 가상 디스플레이 태스크 제거(`removeTask`)와 디스플레이·`ImageReader` 해제를 영수증으로 확인하고, 실패 시 UserService 연결을 끊어 OS가 강제 회수하게 할 것.

## 6. 작업 진행 방식
- `03-task-roadmap.md`의 **Phase 1 → Phase 2 → Phase 3** 순서대로 한 Phase씩 구현하고, 각 Phase가 끝날 때마다:
  1. 변경된 파일 목록과 핵심 구현 요약
  2. Gradle 빌드 및 단위 테스트 실행 결과 (`./gradlew testDebugUnitTest` 등)
  3. 실기기 검증이 필요한 항목은 "실기기 확인 필요"로 명시 (가짜 통과 금지)
  를 보고한 뒤 다음 Phase로 넘어가 줘.
```
