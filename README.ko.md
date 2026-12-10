[English](README.md) | **한국어**

# claude-code-statusline

[Claude Code](https://code.claude.com) 에 두 줄짜리 상태줄을 붙이는 묶음입니다. macOS 와 Windows 를 지원하고, 코딩 에이전트에게 넘겨 설치하도록 만들었습니다.

[Releases](https://github.com/shyo21/claude-code-statusline/releases/latest) 에서 OS 에 맞는 zip 을 받아 풀고, 그 폴더를 코딩 에이전트에게 넘기면 됩니다. 폴더 안의 문서는 모두 에이전트가 읽도록 쓰였습니다. 에이전트가 묶음의 설치 스크립트를 돌리면, 스크립트가 그 컴퓨터에서 프로그램을 테스트하고 컴파일해 설치하고 확인합니다. 결과는 에이전트가 사람과 함께 봅니다.

```
user@host in repo/sub/dir on  main !?⇡1 +12 -3
Opus 5.5 high at █████    62% (124.2k) caching ↓120.0k ↑3.0k (29m) using █        12% (2h29m) ███▎     41% (2d23h4m)
```

## 빠른 시작

1. [최신 릴리스](https://github.com/shyo21/claude-code-statusline/releases/latest) 에서 OS 에 맞는 묶음을 받습니다.
   - macOS: `claude-code-statusline-macos.zip`
   - Windows: `claude-code-statusline-windows.zip`
2. 아무 곳에나 압축을 풉니다.
3. 에이전트에게 이렇게 말합니다.
   - 처음 설치: *"이 폴더의 `HANDOFF.md` 를 따라 상태줄을 설치해 줘."*
   - 업데이트: *"이 폴더의 `HANDOFF.md` 에서 'Updating an earlier install' 절을 따라 줘."*

설치 전에 에이전트가 사용량 부분이 어떻게 도는지(Claude Code 로그인 토큰을 읽어 `/usage` 가 쓰는 주소를 부름) 알리고 진행할지 묻습니다. 함께 든 Claude Code 테마를 쓸지도 묻습니다. 나머지는 설치 스크립트(macOS 는 `install.sh`, Windows 는 `install.ps1`)가 하고, 다른 사람이 정해 둔 설정을 바꿔야 할 때는 멈춰서 에이전트가 묻게 합니다.

2026-12-09 보다 새 묶음으로 설치했다면, 그다음 업데이트부터는 내려받을 필요가 없습니다. 에이전트에게 *"상태줄 업데이트해 줘."* 라고 하면 `claude-code-statusline-update` 스킬이 최신 릴리스를 확인하고, 설치된 것과 다를 때만 설치합니다.

## 표시 항목

| 줄 | 내용 |
|---|---|
| 1 | user@host, 디렉터리(저장소 이름과 그 안의 경로), git 브랜치와 상태 표시(스테이징 `+`, 수정 `!`, 추적 안 함 `?`, 삭제 `✘`), 앞서거나 뒤처진 커밋 수, 늘고 준 줄 수 |
| 2 | 모델과 effort, 컨텍스트 사용률과 토큰 수, 프롬프트 캐시 읽기·쓰기 토큰과 캐시 만료까지 남은 시간, 사용량(계정에 있으면 5시간 창, 그리고 7일 창, 각각 리셋까지 남은 시간) |

사용량은 Claude Code 가 상태줄에 넘겨주는 값을 씁니다. 작은 캐시로 세션끼리 값을 나눠 쓰므로, 활동 중인 세션 하나가 모든 세션의 표시를 최신으로 유지합니다. 5분 동안 더 새로운 값을 가져온 세션이 없거나 리셋 시각이 지나면, Claude Code 자신의 로그인 토큰으로 `GET /api/oauth/usage` 를 부릅니다. 이 주소는 Claude Code 의 `/usage` 화면이 쓰는 것으로, 공식 문서에 있는 API 가 아닙니다. 부르는 간격은 아무리 짧아도 5분이고, 실패하면 간격을 늘립니다.

## 만든 방식

두 OS 가 같은 줄을 그리되, 각 OS 에 맞는 네이티브 코드로 돌립니다. OS 나 `git` 에 이미 딸려 오는 도구 말고는 따로 설치할 프로그램이 없습니다.

| | macOS | Windows |
|---|---|---|
| 프로그램 | Swift 로 썼고, 설치 때 Command Line Tools 의 `swiftc` 로 컴파일합니다 | C# 으로 썼고, 설치 때 Windows 에 기본으로 있는 .NET Framework 의 `csc.exe` 로 컴파일합니다 |
| 쉬는 세션 한 번 그리기 | 약 4ms | 약 45ms (.NET 이 뜨는 데만 약 33ms) |
| git 작업 | 쉬는 세션은 최대 5분 동안 캐시를 쓰고 git 을 부르지 않습니다. 저장소 루트는 git 없이 찾습니다 | 같음 |
| 로그인 토큰 | macOS 키체인(`security`) | `%USERPROFILE%\.claude\.credentials.json` |

Apple Silicon Mac 과 Windows 11 데스크톱에서 잰 중앙값입니다.

## 요구 사항

- Claude Code. Windows 에서는 WSL 이 아닌 네이티브 판이어야 합니다.
- macOS: Command Line Tools(`xcode-select --install`). `git` 이 도는 Mac 이면 이미 있습니다.
- Windows: Windows 10 또는 11(.NET Framework 4.x 는 기본으로 들어 있고, Windows 11 에서 확인했습니다). git 부분과 테스트에는 Git for Windows 가 필요합니다.
- 브랜치 아이콘을 보려면 터미널에 [Nerd Font](https://www.nerdfonts.com) 가 있어야 합니다.

## 피드백과 기여

두 묶음 모두 `FEEDBACK.md` 를 담고 있습니다. 의견이나 버그는 [GitHub Issues](https://github.com/shyo21/claude-code-statusline/issues) 에 올려 주십시오. 두루 쓸 만한 수정이면 이슈에 연결한 PR 도 좋습니다. 에이전트가 글을 준비하면서 개인 정보를 지우고, 올리기 전에 허락을 받습니다.

## 저장소 구조

| 경로 | 내용 |
|---|---|
| `bundles/shared/` | `FEEDBACK.md`, 선택 사항인 Claude Code 테마 `dark-ansi-gray`, 업데이트 스킬 `claude-code-statusline-update` |
| `bundles/macos/` | `statusline.swift`, 그 테스트, 설치 스크립트(`install.sh`, `install.py`), 업데이트 스킬의 `fetch.py` 와 그 테스트, 에이전트용 설치 안내 |
| `bundles/windows/` | `statusline.cs`, 그 테스트, 설치 스크립트(`install.ps1`), 업데이트 스킬의 `fetch.ps1` 과 그 테스트, 에이전트용 설치 안내 |
| `build.py` | 두 zip 을 `dist/<date>/` 에 만들고, 업데이트 스킬이 설치된 판과 비교할 빌드 해시를 넣습니다. GitHub Releases 로 배포합니다 |

## 라이선스

[MIT](LICENSE)
