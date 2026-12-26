# Agent Bridge — 경량 Termux + Flutter 에이전트 클라이언트

`CrashedSystem/fterm`의 단일 토큰 + `/sdcard/Download` keeper 패턴과 `dsh-Go`의 핵심 에이전트 기능·Mist Glass UI를 결합한 초경량 Android 에이전트 클라이언트입니다.

## 우선순위 지원 엔진 + 커스텀 ACP
1. **OpenCode** (`opencode acp` — ACP JSON-RPC 2.0 over stdio: 스트리밍, 추론, 도구 호출, Plan/Todo, Diff, 이미지 첨부, 양방향 승인, 모델 선택, 포크/컴팩트)
2. **Codex** (`codex app-server` — JSON-RPC 2.0 over stdio: `read-only`/`auto`/`full-access` 모드, 모델 선택, 이미지 첨부, 명령/파일 승인, Plan/Todo, Diff, 이름변경/포크/아카이브/컴팩트)
3. **DSH** (`dsh web` — `glibc-runner` + `dns.mjs` 자동 적용, 쿠키 교환 및 `/api/remote.mux` 실시간 번역)
4. **커스텀 ACP** — 앱 UI에서 `Claude Code (claude-agent-acp)`, `Antigravity (agy acp)`, `Pi (pi-acp)` 등 임의의 ACP 에이전트를 바로 추가·제거 (`~/.agent-bridge/custom-acp.json`)

## 주요 기능
- **Termux 1회 기동 → 앱 내 완전 제어**: `~/.bashrc` 자동 재무장 훅 + `agent-keeper` + 앱 내 엔진 시작/중지/재시작/로그 조회 + **빠른 Termux 터미널**(`/v1/terminal/exec`)
- **워크스페이스 탐색 & `@파일` 멘션**: 파일 트리 탐색, 코드 미리보기, 채팅 입력창에서 `@파일` 실시간 자동완성
- **이미지/파일 첨부**: 외부 플러그인 없는 Android 네이티브 `ACTION_OPEN_DOCUMENT` 피커 + Termux 프라이빗 스테이징
- **풍부한 채팅 UI**: Mist Glass(라이트/다크 + 5종 강조색 + 블러 토글), 테이블·인용문·코드 복사 마크다운, 접이식 추론/도구 카드, 컬러 Unified Diff 뷰어, 실시간 Plan/Todo 카드, 모델·토큰 사용량·도구 타임라인 시트, 세션 검색/이름변경/삭제/분기/압축
- **보안 & 백그라운드 안정성**: `127.0.0.1` 고정, `Authorization: Bearer` 상수 시간 검증, `Origin`/비루프백 `Host`/경로탈출 403 차단, Android Keystore AES-256-GCM, `network_security_config.xml`, `allowBackup="false"`, 활성 턴 중 `FOREGROUND_SERVICE_SPECIAL_USE`

## 빠른 시작

### 1. Termux 측 (최초 1회)
```bash
termux-setup-storage
curl -fsSL https://raw.githubusercontent.com/CrashedSystem/agent-bridge/main/termux/setup.sh | bash
```

### 2. 테스트 및 APK 빌드
```bash
# Termux 브로커·키퍼 통합 E2E 테스트
node termux/test/run-tests.mjs

# Flutter 정적 분석, 테스트, arm64-v8a 릴리스 APK 빌드
cd app && flutter analyze && flutter test
cd app && flutter build apk --release --target-platform android-arm64
```
