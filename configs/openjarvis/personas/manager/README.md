# manager 페르소나

개인 비서 겸 매니저 역할의 페르소나입니다. `secretary-manager` 프리셋과 함께 사용합니다.
Google 캘린더는 연동하지 않으며, Gmail·텔레그램·아침 브리핑을 사용합니다.

## 한 번에 설치

```bash
git clone https://github.com/park-shark1/OpenJarvis.git
bash OpenJarvis/scripts/install-secretary-manager.sh
```

도구 설치, 모델 다운로드, 설정·페르소나 적용, 브리핑 예약까지 진행합니다.
기존 `config.toml` 은 백업하고, 이미 채운 `USER.md` / `MEMORY.md` 는 덮어쓰지 않습니다.
옵션은 `--help` 로 확인하십시오.

## 수동 설치

```bash
jarvis init --preset secretary-manager --force
mkdir -p ~/.openjarvis/personas/manager ~/.openjarvis/prompts/personas
cp configs/openjarvis/personas/manager/{SOUL,USER,MEMORY}.md ~/.openjarvis/personas/manager/
cp configs/openjarvis/prompts/personas/manager.md ~/.openjarvis/prompts/personas/

jarvis connect gmail                       # Gmail 읽기
export TELEGRAM_BOT_TOKEN="..."            # 텔레그램 발송
jarvis digest --schedule "50 6 * * *"      # 아침 브리핑 예약
jarvis scheduler start                     # 예약 실행기
```

- `SOUL.md`: 말투, 업무 원칙, 메시지 발송 확인 규칙
- `USER.md`: 호칭, 활동 분야, 텔레그램 chat ID — 직접 채우십시오
- `MEMORY.md`: 일정 선호, 업무 기준, 거래처 정보 — 채울수록 판단이 정확해집니다
- `../../prompts/personas/manager.md`: 아침 브리핑 전용 말투
