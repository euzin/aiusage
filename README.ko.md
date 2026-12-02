# AIUsage

로컬 AI 코딩 도구가 쓴 토큰 수와, 그 사용량을 API 정가로 환산한 비용을 macOS 메뉴 막대에 표시하는 앱입니다.

[English README](README.md)

- 각 도구가 Mac에 이미 남기는 로그 파일을 읽습니다. 계정이나 API key가 필요 없습니다.
- 기본 상태에서는 네트워크 요청을 보내지 않습니다. 사용자가 직접 켜는 하루 1회 새 버전 확인만 예외입니다.
- 인증 파일(`auth.json`, OAuth token, `.env`)은 읽지 않습니다.

## 표시 내용

- **메뉴 막대:** 오늘 비용·토큰, 이번 주 비용, 이번 달 비용 중 하나.
- **주간 비교:** 이번 주와 전주의 합계, 요일별 값.
- **30일 추이:** 최근 30일 일별 합계.
- **provider별:** 오늘, 이번 주, 전주, 이번 달 값과 토큰 내역, 모델별·프로젝트별 상세.
- **플랜 한도:** Codex의 5시간·주간 사용률(로그에 기록된 경우).
- **예산:** 일·주 예산의 80%, 100%를 넘으면 알림.

## 지원 도구

사용 기록이 Mac에 있는 도구만 화면에 나옵니다.

| 도구 | 읽는 위치 | 반영하는 환경 변수 |
|---|---|---|
| Claude Code | `~/.claude/projects/**/*.jsonl` | `CLAUDE_CONFIG_DIR` |
| Codex CLI | `~/.codex/sessions/**/*.jsonl`, `~/.codex/archived_sessions/*.jsonl` | `CODEX_HOME` |
| opencode | `~/.local/share/opencode/opencode.db` (읽기 전용으로 열기) | `XDG_DATA_HOME` |
| pi | `~/.pi/agent/sessions/**/*.jsonl` | — |

Finder에서 실행한 앱은 셸의 환경 변수를 받지 못합니다. 도구가 데이터를 다른 위치에 저장한다면 **설정 → Provider → 폴더 지정…** 에서 데이터 폴더를 직접 고르세요.

## 설치

macOS 14 이상이 필요합니다.

### Homebrew

```bash
brew tap euzin/aiusage
brew trust --cask euzin/aiusage/aiusage
brew install --cask euzin/aiusage/aiusage
xattr -d com.apple.quarantine /Applications/AIUsage.app
```

`euzin/homebrew-aiusage` tap에서 설치합니다. 최근 Homebrew는 `brew trust`를 실행하기 전에는 third-party tap의 cask를 읽지 않습니다. `brew trust` 명령이 없는 구버전에서는 그 줄을 건너뜁니다. 릴리스 빌드는 ad-hoc 서명이고 공증되지 않아, quarantine 속성을 지우지 않으면 macOS가 실행을 막습니다. `xattr` 줄이 그 속성을 지웁니다.

### 직접 다운로드

Releases 페이지에서 `AIUsage.zip`을 받아 압축을 풀고 `AIUsage.app`을 `/Applications`로 옮긴 뒤 실행합니다.

```bash
xattr -d com.apple.quarantine /Applications/AIUsage.app
```

### 소스에서 빌드

```bash
swift test                 # Core(파서·집계·단가) 단위 테스트
./scripts/build-app.sh     # dist/AIUsage.app 생성 (ad-hoc 서명)
open dist/AIUsage.app
```

`scripts/build-app.sh`가 읽는 환경 변수는 스크립트 상단 주석에 있습니다(버전, bundle id, universal 빌드, 서명 identity).

## 비용 값에 대해

비용은 토큰 수에 모델별 API 정가를 곱한 추정값입니다. 구독 플랜 사용자는 이 금액을 실제로 내지 않습니다.

- 기본 단가표는 `Sources/AIUsageCore/Pricing.swift`에 있습니다.
- 단가가 없는 모델은 비용 0으로 계산하고 popover에 모델 ID를 표시합니다.
- 재빌드 없이 모델을 추가하거나 단가를 바꾸려면 **설정 → 단가 → 열기…** 로 `~/Library/Application Support/AIUsage/pricing.json`을 열어 고친 뒤 **다시 읽기**를 누릅니다.

```json
{ "models": [ { "prefix": "my-local-model", "input": 0, "output": 0, "cacheRead": 0 } ] }
```

단위는 USD / 100만 토큰입니다. `prefix`는 모델 ID의 앞부분과 비교하고, 가장 길게 일치하는 항목을 씁니다.

## 명령줄

```bash
AIUsage.app/Contents/MacOS/AIUsage --print                 # 텍스트
AIUsage.app/Contents/MacOS/AIUsage --print --json          # JSON
AIUsage.app/Contents/MacOS/AIUsage --export csv --from 2026-12-01 --to 2026-12-07
```

CSV는 최근 30일 범위에서 날짜·provider별 한 줄씩 출력합니다.

popover 화면을 창 없이 PNG로 저장할 수도 있습니다. `MAX_HEIGHT`를 주면 작은 화면에서의 스크롤 동작을 확인할 수 있습니다.

```bash
AIUSAGE_RENDER=/tmp/popover.png AIUSAGE_RENDER_MAX_HEIGHT=500 dist/AIUsage.app/Contents/MacOS/AIUsage -AppleLanguages '(ko)'
```

## 문제 해결

- **도구가 안 나온다:** 설정에 "사용 기록 없음"으로 표시됩니다. 데이터 폴더를 직접 지정하세요.
- **값이 너무 작다:** 설정의 provider 항목에 읽은 파일 수와 해석 실패 줄 수가 나옵니다. 해석 실패 줄 수가 0이 아니면 도구의 로그 형식이 바뀐 것이니 issue를 올려 주세요.
- **캐시:** 파싱 결과는 `~/Library/Caches/AIUsage`에 저장됩니다. 이 폴더를 지우면 로그를 처음부터 다시 읽습니다.

## 기여

provider 추가 방법은 [CONTRIBUTING.md](CONTRIBUTING.md)를 참고하세요.

## 라이선스

MIT. [LICENSE](LICENSE) 참고.
