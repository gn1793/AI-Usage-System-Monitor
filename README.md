# AI Usage & System Monitor

macOS 메뉴바에서 Codex·Antigravity·Claude Code의 남은 한도, OpenAI API 잔액, SSH 서버의 CPU·RAM·GPU 상태를 한눈에 확인하세요.

## UI

| Desktop · GPU 프로세스와 종료 알림 | Workstation · Slurm 작업과 MIG |
| :---: | :---: |
| ![남은 한도와 초기화 시간, GPU별 프로세스와 종료 알림을 보여 주는 밝은 화면](docs/images/desktop-demo.png) | ![MIG별 사용률과 여유 메모리, Slurm 대기 사유를 보여 주는 어두운 화면](docs/images/workstation-demo.png) |

[Antigravity 연결 화면](docs/images/antigravity-demo.png)에는 **Codex → Antigravity → Claude** 순서로 세 링이 한 줄에 표시됩니다. **바깥 링은 주간**, **안쪽 링은 5시간** 잔여량입니다. 가운데 링을 누르면 Antigravity의 모델 그룹별 잔여량과 초기화 시간을 볼 수 있습니다.

<sub>위 표의 두 화면은 Antigravity를 연결하지 않은 예시입니다. 모든 예시의 장비, 사용자, 작업, 사용량과 잔액은 가상 데이터입니다.</sub>

## 설치

**macOS 26 이상**과 **Apple Command Line Tools**가 필요합니다. 개발 도구가 없다면 `xcode-select --install`로 먼저 설치하세요.

```bash
git clone https://github.com/gn1793/AI-Usage-System-Monitor.git
cd AI-Usage-System-Monitor
./scripts/build.sh && ./scripts/install.sh
```

설치가 끝나면 메뉴바의 **고양이 아이콘**을 클릭하세요. Codex는 Mac의 로그인 정보를 사용합니다.

**Claude Code**는 `./scripts/setup-claude.sh`를 한 번 실행해 연결하세요. 이후 Claude Code가 [상태 표시줄](https://code.claude.com/docs/en/statusline)로 전달한 사용량을 표시합니다.

**Antigravity**는 Mac에서 `agy login`으로 로그인한 뒤 모니터를 실행하세요. [Antigravity CLI 연동](docs/guide.md#antigravity-사용량)은 대화 활동을 감지하거나 대시보드가 열려 있을 때 자동으로 한도를 확인합니다.

### SSH 서버 연결 (선택)

서버에 Python 3가 필요합니다. 암호 입력 없이 SSH로 접속되는지 확인한 뒤 **오른쪽 위 슬라이더 아이콘 → 상세 설정 열기 → SSH Computers**에서 서버를 추가하세요.

**NVIDIA GPU**를 보려면 서버에 드라이버와 pip가 필요합니다. Mac에서 `my-server`를 SSH 별칭 또는 `user@host`로 바꿔 실행하면 [requirements.txt](requirements.txt)의 패키지를 해당 서버에 설치합니다.

```bash
./scripts/install-gpu.sh my-server
```

[계정 연결 및 사용 가이드](docs/guide.md) · [Lucide 아이콘 라이선스](Resources/LUCIDE-LICENSE.txt)
