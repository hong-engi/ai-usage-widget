# AI 사용량 위젯

macOS 바탕화면 패널에서 ChatGPT/Codex 2개, Antigravity 4개, Claude 2개의 계정별 남은 한도를 확인하는 앱입니다. 계정 행을 펼치면 각 한도와 서비스에서 제공하는 초기화 시각을 볼 수 있습니다. 위젯이 실행되는 동안 5분마다 갱신합니다. Antigravity는 5시간과 주간 한도를 하나씩 표시하며, 기간별로 모델 그룹의 남은 한도가 가장 적은 값을 사용합니다. 주간 한도가 소진된 계정은 목록 맨 아래에 표시됩니다. 수치와 막대의 색상은 서비스 공통으로 남은 한도에 따라 바뀝니다.

## 빌드 및 실행

macOS 14 이상, Xcode 또는 Xcode Command Line Tools, Python 3가 필요합니다.

```sh
./build.sh
open 'build/AI 사용량 위젯.app'
```

각 행의 **열기** 아이콘은 해당 프로필의 창을 앞으로 가져오거나 새로 실행합니다. 실행 중인 프로필을 확인하면 같은 행의 **종료** 아이콘이 활성화됩니다. 종료를 확인하면 해당 프로필의 앱 프로세스만 종료합니다. 계정 행을 펼치면 `ChatGPT 2` 같은 프로필 이름을 볼 수 있습니다. 5시간 한도는 초기화까지 1시간 이하일 때 남은 시간을 표시합니다. 그 외 한도는 초기화까지 24시간 이하이거나 남은 한도가 15% 미만일 때 표시합니다.

앱이 계정 정보를 읽을 수 있으면 이름과 이메일을 표시합니다. 연필 버튼에서 표시 정보를 직접 수정할 수 있습니다. 위젯을 끄려면 메뉴 막대의 막대그래프 아이콘에서 **종료**를 선택합니다.

## 계정 연결

| 서비스 | 사용량 조회 | 앱 열기 |
| --- | --- | --- |
| ChatGPT 1·2 | 기본 Codex 홈과 두 번째 런처에 설정된 Codex 홈에서 기존 세션을 사용합니다. 두 번째 홈은 `/Applications/ChatGPT 2.app/Contents/MacOS/Codex2` 런처의 `CODEX_HOME` 설정에서 읽습니다. | `ChatGPT.app`, `ChatGPT 2.app` |
| Antigravity 1~4 | `~/.local/bin/agy` 1.5.28 이상을 사용합니다. 1번은 기본 홈을, 2~4번은 `~/AntigravityProfiles/2`~`4`를 사용합니다. 계정 행에서 로그인 명령을 복사할 수 있으며 자동 갱신 중에는 로그인 상태 확인을 먼저 실행합니다. | `anti1.app`~`anti4.app` |
| Claude 1·2 | `~/Library/Application Support/Claude`와 `~/Library/Application Support/Claude 2/Desktop`에 Claude Desktop이 기록한 한도를 읽습니다. 한도가 비어 있으면 해당 Claude 앱의 설정에서 사용량을 열어 주세요. | `Claude.app`, `Claude 2.app` |

앱과 런처는 `/Applications`에 있는 것을 기준으로 연결합니다. 경로가 다른 맥에서는 `Sources/usage.py`의 조회 경로와 `Sources/Widget.swift`의 런처 설정을 맞춰 주세요.

입력한 이름과 이메일은 macOS의 앱 설정에 저장됩니다. 공급자 로그인은 각 공식 도구에서 처리합니다.

ChatGPT는 Codex 계정 조회 결과, Antigravity는 데스크톱 런처 프로필의 마지막 로그인 정보, Claude는 사용량 기록의 조직과 일치하는 Claude Code 계정 정보를 표시합니다.
