# 03. 단계별 구현 로드맵 및 검증 기준

각 Phase는 이전 단계의 완료 및 검증을 전제로 진행합니다. 실제 가상 디스플레이 생성과 입력 주입은 **Android 14+ 실기기(Shizuku 실행 상태)**에서 최종 검증해야 합니다.

---

## Phase 1. Shizuku 연동 및 특권 IPC 기반 구축 (MVP Foundation)

**목표**: 앱에서 Shizuku 권한을 확인·요청하고, `PrivilegedDisplayService`와 `probe` 왕복 통신에 성공한다.

- [ ] **T1.1 Gradle 및 R8 설정**: `dev.rikka.shizuku:api:13.1.5`, `provider:13.1.5` 추가 및 `PrivilegedDisplayService` `@Keep` 보존 규칙 등록
- [ ] **T1.2 `IPrivilegedDisplay.kt` & `PrivilegedProtocol.kt` 구현**: 수동 `Binder` 인터페이스, `OP` 상수, 표준 에러 코드 정의
- [ ] **T1.3 `PrivilegedDisplayService.kt` 구현**: 호출자 UID 검증(`Binder.getCallingUid() == appUid`), 종료 트랜잭션(`16777115`) 처리, `probe` 응답 반환
- [ ] **T1.4 `ShizukuStarter.kt` 구현**: Shizuku/Sui 설치·실행·권한 상태 감지, 리스너 등록, `bindUserService` / `unbindUserService` 수명 관리

**인수 기준 (Acceptance Criteria)**
- 단위 테스트: 잘못된 UID 호출 시 `identityChanged` 또는 `SecurityException` 반환 확인
- 실기기 검증: Shizuku 실행 상태에서 `probe` 호출 시 `ok=true`, `uid=2000`(또는 `0`) 응답 수신 및 `unbind` 시 `vdisplay` 프로세스 종료 확인

---

## Phase 2. 가상 디스플레이, 앱 실행, 화면 읽기 및 입력 주입 (Core Engine)

**목표**: 사용자의 메인 화면 포커스를 방해하지 않고 가상 디스플레이에서 앱을 열고 UI 트리·스크린샷을 읽으며 탭·스크롤·입력할 수 있다.

- [ ] **T2.1 `PrivilegedDisplayHost.kt` 구현**: `OwnerScopes` 기반 소유자별 `PrivilegedDisplayCore` 격리(최대 3슬롯) 및 릴리스 영수증 검증
- [ ] **T2.2 가상 디스플레이 생성/해제 (`PrivilegedDisplayCore.kt`)**: `ImageReader` + `createVirtualDisplay`(6개 필수 플래그, `SECURE` 제외) + `setImePolicyHide` + `removeTask` 정리 로직
- [ ] **T2.3 앱 실행 (`OP_LAUNCH`)**: `ActivityOptions.launchDisplayId`로 대상 앱 실행 및 최상위 패키지 확인
- [ ] **T2.4 `PrivilegedTreeAccess.kt` 구현**: `FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES` 기반 단기 트랜잭션 `UiAutomation` 트리 조회 및 `finally` 즉시 해제
- [ ] **T2.5 스크린샷 캡처 및 입력 주입**: `ImageReader` JPEG 인코딩, `InputEvent.setDisplayId` + `InputManager.injectInputEvent` 기반 탭/롱프레스/스와이프/키/텍스트 입력 구현

**인수 기준 (Acceptance Criteria)**
- 실기기 검증 1: 메인 화면에서 다른 앱을 조작하는 동안 가상 디스플레이에서 계산기/메모 앱이 열리고 메인 화면 포커스와 키보드가 전혀 영향받지 않음
- 실기기 검증 2: 가상 디스플레이 내 버튼 탭 및 텍스트 입력이 정상 반영되고, `OP_RELEASE` 호출 후 `dumpsys display`에 `dsh-background`가 남지 않음
- 실기기 검증 3: `FLAG_SECURE` 화면 진입 시 `secureWindow` 에러를 반환하고 캡처하지 않음

---

## Phase 3. 화면 압축 포맷, 안전 게이트 및 AI 도구 연동 (Agent Layer)

**목표**: AI 모델이 압축된 화면 텍스트를 보고 고정 도구 세트를 호출하며, 위험 동작은 네이티브 `SafetyGate`가 차단·승인한다.

- [ ] **T3.1 `ScreenFormat.kt` 구현**: UI 트리 노드 병합, `[1]` 번호 부여, `+`(신규)/`⚠`(민감) 마커, 비밀번호·카드번호 마스킹, 3,000자 예산 절단, `POOR_TREE` 힌트 삽입
- [ ] **T3.2 `BackgroundPolicy.kt` & `SafetyGate.kt` 구현**: Android 14+ 체크, 차단 앱(`denyPackages`), 시스템 설정·비밀 필드·자체 앱 차단, 민감 키워드 감지
- [ ] **T3.3 네이티브 확인 카드 및 `handoff` UI**: `1회 허용` / `이번 턴 허용` / `취소` (30초 타임아웃) + `OP_HANDOFF_TO_MAIN` 지원
- [ ] **T3.4 `BackgroundDisplay.kt` & `PhoneToolCatalog.kt` 연동**: `b<n>` 화면 스냅샷 관리, 액션 전 요소 핑거프린트 재검증, AI 도구 호출 라우팅 및 시스템 프롬프트 주입

**인수 기준 (Acceptance Criteria)**
- 단위 테스트: `ScreenFormat`의 비밀번호 마스킹, `⚠` 표시, 3,000자 예산 절단, `SafetyGate`의 차단 앱/비밀 필드 거부 케이스 100% 통과
- 실기기 E2E 검증: AI에게 "백그라운드에서 [테스트 앱]을 열고 특정 항목을 검색해 결과를 요약해 줘" 요청 시 `open(background=true)` → `type` → `tap` → 결과 요약까지 메인 화면 방해 없이 완료

---

## Phase 4. 안정성 강화 및 선택 확장 (Polish & Optional)

**목표**: 실사용 중 발생하는 예외 상황(화면 꺼짐, Shizuku 중단, 비정형 UI)에 견고하게 대응한다.

- [ ] **T4.1 이상 종료 및 화면 꺼짐 복구**: 화면 꺼짐(`ACTION_SCREEN_OFF`) 또는 Shizuku 바인더 사망 시 진행 중인 작업 즉시 중단 및 상태 초기화
- [ ] **T4.2 `run` 로컬 배치 실행기**: 최대 30스텝 계획(`expect` 조건 검증 포함)을 기기 내부에서 연속 실행해 LLM 왕복 지연 최소화
- [ ] **T4.3 (선택) 온디바이스 OCR 폴백**: `POOR_TREE` 화면에서 ML Kit OCR로 텍스트 영역 추출 지원
- [ ] **T4.4 (선택) 실시간 백그라운드 미리보기 창**: 저우선순위 IPC로 `ImageReader` 프레임을 읽기 전용 플로팅 창에 표시
- [ ] **T4.5 (선택) Self-ADB(`app_process`) 전송 계층 추가**: Shizuku 없이 무선 디버깅만으로 동일한 `PrivilegedDisplayHost` 구동

**인수 기준 (Acceptance Criteria)**
- Shizuku 강제 종료 또는 화면 잠금 시 1초 이내에 활성 작업이 안전하게 중단되고 유령 가상 디스플레이가 남지 않음
- 불확실한 입력(타임아웃/연결 끊김) 발생 시 자동 재시도 없이 오류와 현재 상태만 AI에 보고함
