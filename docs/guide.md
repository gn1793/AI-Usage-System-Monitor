# 사용 가이드

[설치 방법으로 돌아가기](../README.md#설치)

## 메뉴바와 대시보드

- **고양이 아이콘**을 클릭하면 팝업이 열립니다. 아이콘이나 팝업 바깥을 클릭하거나 Esc를 누르면 닫힙니다. 계속 띄워 두려면 아이콘을 우클릭해 별도 대시보드를 여세요.
- **톱니바퀴**에서 주간 한도와 API 잔액 표시 여부, 처음 열 탭을 설정합니다.
- **1초 갱신**을 켜면 CPU·RAM·GPU 조회 간격이 10초에서 1초로 바뀝니다. AI 사용량과 Slurm 작업은 기존 주기로 갱신합니다.

## 계정 연결

| 항목 | 연결 방법 |
| --- | --- |
| Codex | 터미널에서 `codex login`으로 로그인합니다. |
| Claude Code | 앱 설치 후 Mac의 저장소 폴더에서 `./scripts/setup-claude.sh`를 한 번 실행하세요. |
| OpenAI API | **OpenAI API → 백그라운드 갱신 연결**에서 로그인하고 결제 페이지에서 조직을 선택합니다. 세션이 만료되면 **결제 계정 다시 연결**을 누르세요. |

Codex 사용량과 자동 연결한 API 잔액은 5분마다 갱신합니다. 앱에서 결제 계정에 로그인할 수 없으면 상세 설정에서 다음 방법 중 하나를 선택하세요.

- **Brave · Manual refresh**는 Brave의 Credit Grants 탭에서 잔액을 수동으로 읽습니다. Brave의 **보기 → 개발자 → Apple Events의 자바스크립트 허용**과 macOS의 Brave 제어 권한이 필요합니다.
- **Estimated (Costs API)**는 조직 비용으로 잔액을 추정합니다.

## Claude Code 사용량

Claude Code가 로그인과 토큰 갱신을 담당합니다. 모니터는 Claude 인증정보를 읽거나 사용량 API를 호출하지 않습니다. [공식 상태 표시줄](https://code.claude.com/docs/en/statusline)의 `rate_limits`에 포함된 5시간·주간 사용률과 초기화 시각, 마지막 변경 시각만 `~/Library/Application Support/AIUsageSystemMonitor/claude-quota.json`에 저장합니다.

- **대기**가 보이면 Claude Code 터미널 세션에서 첫 응답을 받은 뒤 확인하세요. 계정이나 사용 환경에 따라 한쪽 또는 양쪽 한도가 제공되지 않을 수 있습니다.
- **이전 값**은 마지막 변경 후 10분이 지났거나 한도 초기화 시각이 지난 경우입니다. 모니터를 새로고침하면 저장된 정보를 다시 읽습니다. Claude Code를 사용하지 않는 동안에는 다른 기기에서 쓴 양을 알 수 없습니다.
- 설정 스크립트는 Python 3로 `~/.claude/settings.json`의 `statusLine`을 연결합니다. `CLAUDE_CONFIG_DIR`을 설정했다면 그 경로를 사용합니다. 기존 상태 표시줄 명령에는 원본 입력을 그대로 전달합니다. 연결을 해제하고 이전 명령을 복원하려면 `./scripts/setup-claude.sh --remove`를 실행하세요.

## 설치 경로와 앱 서명

설치 스크립트는 `~/Applications/AIUsageSystemMonitor.app`을 실행합니다. `dist/`는 빌드 결과를 보관하는 폴더입니다.

고정 서명 인증서가 있으면 `CODE_SIGN_IDENTITY="인증서 이름 또는 지문" ./scripts/build.sh`로 지정하세요. 지정하지 않으면 임시 서명을 사용하므로 업데이트 후 macOS에서 권한을 다시 요청할 수 있습니다.

## SSH 연결 확인

Mac 터미널에서 `my-server`를 앱에 등록할 SSH 별칭이나 `user@host`로 바꿔 확인하세요. 처음 접속하는 서버라면 먼저 일반 SSH 접속으로 호스트 키를 확인하세요.

```bash
ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes my-server 'python3 --version'
```

| 보고 싶은 정보 | 서버에 필요한 항목 |
| --- | --- |
| CPU·RAM | Linux의 `/proc`과 Python 3 표준 라이브러리 |
| NVIDIA GPU | NVIDIA 드라이버의 NVML과 [nvidia-ml-py](../requirements.txt) |
| Slurm 작업 | SSH로 실행할 수 있는 `squeue` |

Mac의 저장소 폴더에서 `./scripts/install-gpu.sh my-server`를 실행하면 서버의 pip가 패키지를 `~/.local/share/ai-usage-system-monitor/python`에 설치하고 GPU 개수를 확인합니다. 앱은 이 폴더를 먼저 확인하고, 폴더에 패키지가 없으면 서버의 기본 Python 환경에서 찾습니다.

- 이미 연결한 서버라면 패키지 설치 후 **SSH Computers**에서 해당 서버의 체크를 해제했다가 다시 켜세요. 새 패키지로 즉시 다시 연결됩니다.
- 드라이버 오류가 나오면 서버에서 `nvidia-smi`가 동작하는지 확인하세요.

## Desktop

CPU·RAM 수치를 누르면 코어별 부하와 온도를 볼 수 있습니다. CPU와 GPU 사용률은 90%부터 빨간색으로 표시합니다.

Linux 서버에서 GPU 행을 펼치면 내 연산 프로세스가 보입니다. **종료 알림**을 켜면 팝업을 닫아도 감시가 이어지며 종료가 확인될 때 한 번 알려 줍니다. 앱을 종료하거나 장비를 비활성화·삭제하거나 Workstation으로 바꾸면 감시가 해제됩니다.

## Workstation

장비를 펼치면 30초마다 `squeue -a`로 조회할 수 있는 모든 사용자의 작업을 표시합니다. 실행 중인 작업에는 경과 시간, 대기 중인 작업에는 대기 사유가 표시됩니다. 전송 한도를 넘으면 **일부 표시**가 나타납니다.

- **MIG** 행은 인스턴스별 사용률, VRAM, 온도와 할당 상태를 보여 줍니다. 온도에 `GPU`가 붙으면 상위 물리 GPU의 센서 값입니다.
- **내 Slurm 계정**은 할당이 확인된 MIG의 **내 작업** 표시에만 쓰입니다. 비워 두면 SSH 계정을 사용합니다. 남은 VRAM만으로 할당 여부를 판단하지 않습니다.
- 일반 사용률을 읽지 못하면 지원 장비에서 [NVIDIA GPM](https://docs.nvidia.com/deploy/nvml-api/latest/api/group__nvmlGpmEnums.html)을 사용합니다. 물리 GPU의 `SM`은 연산 코어 사용률이며 MIG 사용률은 해당 인스턴스에서 연산·그래픽 작업이 활성 상태였던 시간의 비율입니다. 측정할 수 없는 값은 `—`로 표시합니다.
