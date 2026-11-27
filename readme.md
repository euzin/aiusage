# macos 에서 메뉴막대상에 표시 되는 ai 사용량 표시 유틸리티의 개발 
- 목표 
   - macos 에서 메뉴막대에 상태창을 보여 준다. 
   - 설정에서  선택한 ai provider 별로 usage 를 간단하게 보여준다. 


## 빌드와 실행

```bash
swift test                 # Core(파서·집계·단가) 단위 테스트
./scripts/build-app.sh     # dist/AIUsage.app 생성 (ad-hoc 서명)
open dist/AIUsage.app
dist/AIUsage.app/Contents/MacOS/AIUsage --print   # UI 없이 집계값만 출력
```

- 데이터 출처: `~/.claude/projects/**/*.jsonl` (Claude Code 로컬 세션 로그). 네트워크 호출 없음.
- 추정 비용: Anthropic API 정가 환산. 단가표는 `Sources/AIUsageCore/Pricing.swift`.
- provider 추가: `UsageProvider` 프로토콜을 구현하고 `AIUsageApp.swift`의 `UsageStore(providers:)`에 넣는다.
