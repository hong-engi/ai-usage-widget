# macOS 앱과 프로필 관리

`~`는 현재 macOS 사용자 홈이다.

## 신규 프로필과 기존 프로필

새 프로필은 `~/Applications`에 서비스 이름과 번호가 붙은 실행 앱을 생성한다. 원본 서비스 앱은 `/Applications`에 있어야 한다. 기존 호환 번호를 예약하므로 첫 신규 번호는 ChatGPT 3, Antigravity 5, Claude 4 이상이 될 수 있다. Duet은 1~3번 중 미등록 창을 사용한다.

| 종류 | 저장 경로 |
| --- | --- |
| 전용 Chrome | `~/Library/Application Support/AI Usage Widget/Chrome/<서비스 ID><번호>` |
| 신규 ChatGPT | `~/Library/Application Support/AI Usage Widget/ChatGPT/N/Desktop`과 같은 상위 폴더의 `Codex` |
| Antigravity 추가 계정 | `~/AntigravityProfiles/N` 아래 `data`, `extensions`와 CLI 홈 |
| Claude 추가 계정 | `~/Library/Application Support/Claude N` 아래 `Desktop`, `Code` |

[프로필 앱 생성 코드](../Sources/ProfileApp.swift)는 번들에 포함된 실행 파일을 복사하고 로컬 서명한다. 위젯이 생성한 앱의 식별자와 소유 표시가 일치해야 휴지통으로 이동한다. 삭제 시 Chrome 데이터와 서비스별 저장소는 유지된다. 기존 기본 프로필은 삭제 후에도 자동 탐색 대상에 포함되며 위젯에서 결과를 숨긴다.

[사용량 수집기](../Sources/usage.py)는 기본 프로필과 등록된 추가 프로필을 조회한다. 출력에 이메일과 사용량이 포함될 수 있으므로 원문 로그를 공개하지 않는다. [로그인 도우미](../Sources/login.py)는 공급자 CLI가 발급한 로그인 주소를 전달한다. Antigravity 인증 코드는 입력 후 CLI에 전달한다. 데스크톱 앱이 직접 여는 로그인 창은 시스템 기본 브라우저를 사용할 수 있다.

## 앱과 위젯의 연결

| 서비스 | 실행되는 앱 | 위젯이 프로필을 구분하는 방법 |
| --- | --- | --- |
| ChatGPT/Codex | `/Applications/ChatGPT.app` | 기본 실행과 각 프로필의 `--user-data-dir` |
| Antigravity | `/Applications/Antigravity.app` | 기본 실행과 각 프로필의 `--user-data-dir` |
| Claude Desktop | `/Applications/Claude.app` | 기본 실행과 각 프로필의 `--user-data-dir` |
| Claude Duet | `/Applications/Claude Duet.app` | 위젯이나 런처가 전달한 `-DuetWidgetProfile 1`~`3` |

[AccountProcesses.swift](../Sources/AccountProcesses.swift)는 실제 앱의 번들 ID와 경로를 맞춘 뒤 프로세스의 시작 인자를 확인한다. 열기 버튼은 해당 프로필이 실행 중이면 그 프로세스를 활성화하고, 종료 버튼은 해당 프로세스에 정상 종료를 요청한다.

## ChatGPT/Codex

- 위젯에서 1번을 실행할 때 `CODEX_HOME=~/.codex`와 `CODEX_ELECTRON_USER_DATA_PATH=~/Library/Application Support/Codex`를 절대 경로로 지정한다. `--user-data-dir`에도 같은 앱 데이터 경로를 전달한다. 기존 기본 실행과 이 명시적 경로를 모두 1번으로 인식한다. 앱 데이터만 분리하고 같은 `CODEX_HOME`을 사용하면 두 창에서 대화 목록이 같아질 수 있다.
- 외부 런처가 설치된 경우 2번은 `/Applications/ChatGPT 2.app/Contents/MacOS/Codex2` 셸 런처로 실행한다. 이 파일 안의 `--user-data-dir`이 ChatGPT 앱 데이터 경로이고, `CODEX_HOME`이 Codex 데이터와 로그인 경로다. 경로를 옮긴 경우 설치된 런처 값이 기준이다.
- [usage.py](../Sources/usage.py)는 ChatGPT에 내장된 Codex CLI의 `app-server`에서 계정과 사용량을 조회한다. 두 번째 `CODEX_HOME`은 런처에서 읽는다.

## Antigravity

- 1번은 기본 홈과 `~/Library/Application Support/Antigravity`를 사용한다.
- `anti2.app`~`anti4.app`은 각각 `~/AntigravityProfiles/N/launch.sh`를 호출한다. 이 스크립트는 `open -n`으로 같은 Antigravity 앱의 새 인스턴스를 띄우고 `HOME=~/AntigravityProfiles/N`, `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1`, `--user-data-dir=…/N/data`, `--extensions-dir=…/N/extensions`를 전달한다. 프로필별 로그인과 앱 설정은 이 단계에서 분리된다.
- 위젯은 `~/.local/bin/agy`를 같은 프로필 홈에서 실행한다. Desktop의 마지막 로그인 이메일과 CLI의 이메일을 대조해, 기존 자동 탐색 계정은 번호가 달라도 이메일로 연결한다. 직접 등록한 계정은 해당 번호의 CLI를 사용하고 이메일이 다르면 사용량을 숨긴다.

### 기존 환경의 선택 도구 anti-split과 anti-share

아래 도구와 스크립트는 별도 설치한 경우에만 해당한다. 이 저장소의 빌드에는 포함되지 않는다.

두 앱의 `Contents/Resources/Scripts/main.scpt`는 `~/AntigravityProfiles/anti-mode.sh`를 각각 `split`과 `share`로 호출한다. 스크립트는 프로필 2~4의 `N/.gemini/antigravity/` 아래 대화 파일과 폴더의 심볼릭 링크를 바꾼다. 열려 있는 프로필은 건너뛴다.

| 모드 | 대화 저장소 링크의 목적지 |
| --- | --- |
| `share` | `~/.gemini/antigravity/` |
| `split` | `~/AntigravityProfiles/N/split/` |

대상은 `conversations`, `brain`, `annotations`, `knowledge`, `conversation_summaries.db`, `agyhub_summaries_proto.pb`다. 스크립트는 기존 실제 항목을 옮길 때 분리 저장소와 충돌하면 해당 프로필에서 중단한다. 대화 목록 캐시인 `agyhub_summaries_proto.pb`는 모드를 바꿀 때 실제 파일이 있으면 휴지통으로 보낸다.

모드 조회는 아래 명령으로 한다.

```sh
~/AntigravityProfiles/anti-mode.sh status
```

## Claude Desktop과 Claude Code

| 프로필 | Desktop 데이터 | Claude Code 데이터 |
| --- | --- | --- |
| 1 | `~/Library/Application Support/Claude` | 기본 `~/.claude`, 계정 메타데이터 `~/.claude.json` |
| 2 이상 | `~/Library/Application Support/Claude N/Desktop` | `~/Library/Application Support/Claude N/Code` |

추가 프로필은 Desktop에 `--user-data-dir`을, Code에 `CLAUDE_CONFIG_DIR`을 전달한다. 이 저장소에는 [Claude 3 런처 소스](../Sources/Claude3Launcher.swift)가 있다. Claude 2는 설치된 `/Applications/Claude 2.app`을 사용한다.

위젯은 해당 Desktop 계정과 Claude Code 계정·조직이 일치할 때 `~/.local/bin/claude`의 `/usage`로 남은 한도와 초기화 시각을 조회한다. 대체 경로는 Desktop의 `plan-usage-history.json`에 저장된 활성 조직 기록이다. 계정 연결 화면에서 [로그인 도우미](../Sources/login.py)가 프로필별 Claude Code 로그인을 시작한다. 새로 연결한 프로필에 Desktop 계정이 없으면 Code에서 이메일과 조직을 확인한다.

## Claude Duet

- 현재 런처는 Anthropic의 서명된 `Claude Duet.app`을 세 인스턴스로 실행한다. [DuetProfiles.swift](../Sources/DuetProfiles.swift)가 새 프로세스를 열고 창 번호를 인자로 붙인다. `-DuetWidgetProfile`은 위젯이 실행과 종료 대상을 찾는 표식이다.
- 로그인 계정 목록과 새로 시작할 때 선택되는 마지막 계정은 공용이다. 실행 중의 계정 선택은 창마다 유지된다. 서명을 유지한 복사본으로 세 계정이 동시에 열리는 것과, 한 창을 재실행하면 마지막 공용 계정으로 시작하는 것을 각각 확인했다. 새로 연 창에서는 사이드바의 계정 메뉴에서 해당 위젯 행의 계정을 선택한다.
- Duet 크레딧은 위젯의 `duetCredits` 설정에 저장한다. 입력값은 사용한 달러이며, 화면에는 계정당 총 $500에서 계산한 남은 비율을 표시한다. 사용액 $500 또는 수동 소진 버튼으로 **소진됨**에 넣는다. 한국 시간 기준으로 1번은 수요일 오후 4시, 2번은 화요일 오전 4시, 3번은 월요일 오후 9시에 초기화된다.
- 이전 Chrome 런처의 프로필 데이터 경로는 `~/Library/Application Support/Claude Duet Profiles/1`~`3`이다. 현재 런처의 실행 대상은 `/Applications/Claude Duet.app`이다.

네이티브 창 번호와 PID를 확인하려면 아래 명령을 사용한다.

```sh
ps -ww -axo pid=,command= | rg '[A]ibo -DuetWidgetProfile [123]'
```

## 빌드와 설치

- [build.sh](../build.sh)는 `build/AI 사용량 위젯.app`, `build/Claude 3.app`, `build/Claude Duet 1.app`~`3.app`을 빌드하고 서명을 검증한다.
- 설치본을 갱신할 때는 위젯을 종료하고 새 번들을 `/Applications`의 같은 이름으로 교체한 뒤 다시 연다. Duet 실행 방식이나 프로필 번호 인자가 바뀌었다면 세 Finder 런처도 함께 교체한다.
- 일반 앱의 계정 표시 이름과 Duet의 수동 사용량은 위젯 번들 ID `local.desktop.ai-usage-widget`의 사용자 설정에 저장된다. 빌드에서 생성되는 앱 번들과 이 사용자 설정은 별도다.
