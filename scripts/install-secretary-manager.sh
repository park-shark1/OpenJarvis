#!/usr/bin/env bash
# install-secretary-manager.sh — 비서 겸 매니저(secretary-manager) 설정 일괄 설치
#
# 하는 일:
#   1. 필수 도구 확인·설치 (git, uv, Rust, Ollama)
#   2. 저장소 받기 (이미 저장소 안에서 실행하면 생략)
#   3. Python 환경 + 성능용 Rust 확장 빌드
#   4. 모델 다운로드
#   5. secretary-manager 설정 적용 (기존 config.toml 은 백업)
#   6. 페르소나 파일 복사 (이미 채운 USER.md / MEMORY.md 는 덮어쓰지 않음)
#   7. 호칭·날씨·뉴스 설정
#   8. Gmail 로그인 연결
#   9. 아침 브리핑 예약 + 예약 실행기 시작
#   (음성 대화: 한국어 음성 인식 + 무료 한국어 음성 출력 포함)
#
# 사용법:
#   bash scripts/install-secretary-manager.sh            # 질문에 답하며 설치
#   bash scripts/install-secretary-manager.sh --yes      # 기본값으로 자동 진행
#
# 옵션:
#   --yes             질문 없이 기본값 사용 (Gmail 로그인은 건너뜀)
#   --model NAME      Ollama 모델 (기본: qwen3.5:9b)
#   --dir PATH        저장소를 받을 위치 (기본: ~/OpenJarvis)
#   --skip-model      모델 다운로드 생략
#   --no-schedule     아침 브리핑 예약 생략
#   -h, --help        도움말

set -euo pipefail

REPO_URL="https://github.com/park-shark1/OpenJarvis.git"
MODEL="qwen3.5:9b"
TARGET_DIR="$HOME/OpenJarvis"
ASSUME_YES=0
SKIP_MODEL=0
NO_SCHEDULE=0
DIGEST_CRON="50 6 * * *"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --yes|-y) ASSUME_YES=1 ;;
        --model) MODEL="${2:?--model 뒤에 모델 이름이 필요합니다}"; shift ;;
        --dir) TARGET_DIR="${2:?--dir 뒤에 경로가 필요합니다}"; shift ;;
        --skip-model) SKIP_MODEL=1 ;;
        --no-schedule) NO_SCHEDULE=1 ;;
        -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "알 수 없는 옵션: $1 (--help 참고)" >&2; exit 2 ;;
    esac
    shift
done

# ── 출력 도우미 ─────────────────────────────────────────────
step() { printf '\n\033[1;36m[%s] %s\033[0m\n' "$1" "$2"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '  \033[33m주의: %s\033[0m\n' "$*"; }
fail() { printf '\n\033[31m실패: %s\033[0m\n' "$*" >&2; exit 1; }

# ask "질문" "기본값" → 답을 stdout 으로
ask() {
    local prompt="$1" default="${2:-}" reply=""
    if [[ $ASSUME_YES -eq 1 || ! -t 0 ]]; then
        printf '%s' "$default"
        return
    fi
    if [[ -n "$default" ]]; then
        read -r -p "  $prompt [$default]: " reply </dev/tty || true
    else
        read -r -p "  $prompt: " reply </dev/tty || true
    fi
    printf '%s' "${reply:-$default}"
}

# confirm "질문" → 0(예) / 1(아니오). --yes 면 기본 예.
confirm() {
    local reply
    if [[ $ASSUME_YES -eq 1 || ! -t 0 ]]; then return 0; fi
    read -r -p "  $1 [Y/n]: " reply </dev/tty || true
    [[ -z "$reply" || "$reply" =~ ^[Yy] ]]
}

OS="$(uname -s)"
CONFIG_DIR="${OPENJARVIS_HOME:-${XDG_DATA_HOME:+$XDG_DATA_HOME/openjarvis}}"
CONFIG_DIR="${CONFIG_DIR:-$HOME/.openjarvis}"

# ── 1. 필수 도구 ────────────────────────────────────────────
step 1/9 "필수 도구 확인"

command -v git >/dev/null 2>&1 || fail "git 이 없습니다. 먼저 설치하십시오 (macOS: xcode-select --install)."
command -v curl >/dev/null 2>&1 || fail "curl 이 없습니다. 먼저 설치하십시오."
info "git, curl 확인"

if ! command -v uv >/dev/null 2>&1; then
    info "uv 설치 중..."
    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
    command -v uv >/dev/null 2>&1 || fail "uv 설치 후에도 찾을 수 없습니다. 터미널을 새로 열고 다시 실행하십시오."
fi
info "uv 확인"

if ! command -v cargo >/dev/null 2>&1; then
    info "Rust 설치 중..."
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain stable
    export PATH="$HOME/.cargo/bin:$PATH"
fi
command -v cargo >/dev/null 2>&1 && info "Rust 확인" || warn "Rust 를 찾지 못했습니다. 성능용 확장 빌드를 건너뜁니다."

if ! command -v ollama >/dev/null 2>&1; then
    if [[ "$OS" == "Linux" ]]; then
        info "Ollama 설치 중... (관리자 비밀번호를 물을 수 있습니다)"
        curl -fsSL https://ollama.com/install.sh | sh
    elif [[ "$OS" == "Darwin" ]] && command -v brew >/dev/null 2>&1; then
        info "Ollama 설치 중 (Homebrew)..."
        brew install ollama
    else
        fail "Ollama 가 없습니다. https://ollama.com/download 에서 설치한 뒤 다시 실행하십시오."
    fi
fi
info "Ollama 확인"

# 마이크 입력·소리 재생에 쓰는 PortAudio (Linux 는 별도 설치가 필요할 수 있음)
if [[ "$OS" == "Linux" ]] && ! ldconfig -p 2>/dev/null | grep -q libportaudio; then
    if [[ $ASSUME_YES -eq 0 ]] && command -v apt-get >/dev/null 2>&1 && confirm "음성 기능용 PortAudio 를 설치하시겠습니까? (sudo 필요)"; then
        sudo apt-get install -y libportaudio2 || warn "PortAudio 설치 실패. 음성 대화가 동작하지 않을 수 있습니다."
    else
        warn "PortAudio 가 없으면 음성 대화가 동작하지 않습니다 (예: sudo apt-get install libportaudio2)"
    fi
fi

# ── 2. 저장소 ───────────────────────────────────────────────
step 2/9 "저장소 준비"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/../configs/openjarvis/examples/secretary-manager.toml" ]]; then
    REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
    info "현재 저장소 사용: $REPO_DIR"
elif [[ -d "$TARGET_DIR/.git" ]]; then
    REPO_DIR="$TARGET_DIR"
    info "기존 저장소 갱신: $REPO_DIR"
    git -C "$REPO_DIR" pull --ff-only || warn "갱신하지 못했습니다. 기존 상태로 진행합니다."
else
    info "저장소 받는 중: $TARGET_DIR"
    git clone "$REPO_URL" "$TARGET_DIR"
    REPO_DIR="$TARGET_DIR"
fi
[[ -f "$REPO_DIR/configs/openjarvis/examples/secretary-manager.toml" ]] \
    || fail "secretary-manager 설정이 없는 저장소입니다: $REPO_DIR"
cd "$REPO_DIR"

# ── 3. Python 환경 ──────────────────────────────────────────
step 3/9 "Python 환경 설치 (몇 분 걸립니다)"

# 성능용 확장은 Python 3.11–3.13 에서만 빌드되므로 3.12 로 고정합니다.
export UV_PYTHON="${UV_PYTHON:-3.12}"
# speech: 음성 인식(faster-whisper) / speech-edge: 무료 한국어 음성
uv sync --extra speech --extra speech-edge
if command -v cargo >/dev/null 2>&1; then
    if uv run maturin develop -m rust/crates/openjarvis-python/Cargo.toml; then
        info "성능용 확장 빌드 완료"
    else
        warn "성능용 확장 빌드에 실패했습니다. 기본 기능은 그대로 쓸 수 있습니다."
    fi
fi
JARVIS=(uv run --directory "$REPO_DIR" jarvis)
"${JARVIS[@]}" --version >/dev/null || fail "jarvis 실행에 실패했습니다."
info "jarvis 실행 확인"

# ── 4. 모델 ─────────────────────────────────────────────────
step 4/9 "모델 준비: $MODEL"

if ! ollama list >/dev/null 2>&1; then
    info "Ollama 서버 시작"
    mkdir -p "$CONFIG_DIR/logs"
    nohup ollama serve >"$CONFIG_DIR/logs/ollama.log" 2>&1 &
    for _ in $(seq 1 20); do ollama list >/dev/null 2>&1 && break; sleep 1; done
    ollama list >/dev/null 2>&1 || fail "Ollama 서버가 시작되지 않습니다. 로그: $CONFIG_DIR/logs/ollama.log"
fi
if [[ $SKIP_MODEL -eq 1 ]]; then
    info "모델 다운로드 생략 (--skip-model)"
elif ollama list | awk 'NR>1 {print $1}' | grep -qx "$MODEL"; then
    info "이미 받은 모델입니다"
else
    info "다운로드 중... (9b 모델 약 6GB)"
    ollama pull "$MODEL"
fi

# ── 5. 설정 적용 ────────────────────────────────────────────
step 5/9 "secretary-manager 설정 적용"

mkdir -p "$CONFIG_DIR"
CONFIG_FILE="$CONFIG_DIR/config.toml"
if [[ -f "$CONFIG_FILE" ]]; then
    BACKUP="$CONFIG_FILE.bak.$(date +%Y%m%d-%H%M%S)"
    cp "$CONFIG_FILE" "$BACKUP"
    info "기존 설정 백업: $BACKUP"
fi
# 외부 사용 통계 전송은 끕니다 (--no-analytics).
"${JARVIS[@]}" init --preset secretary-manager --force --no-analytics >/dev/null
[[ -f "$CONFIG_FILE" ]] || fail "설정 파일이 만들어지지 않았습니다: $CONFIG_FILE"
if [[ "$MODEL" != "qwen3.5:9b" ]]; then
    sed -i.tmp "s|^default_model = \"qwen3.5:9b\"|default_model = \"$MODEL\"|" "$CONFIG_FILE" && rm -f "$CONFIG_FILE.tmp"
fi
info "설정 적용: $CONFIG_FILE"

# ── 6. 페르소나 ─────────────────────────────────────────────
step 6/9 "페르소나 파일 복사"

PERSONA_DIR="$CONFIG_DIR/personas/manager"
mkdir -p "$PERSONA_DIR" "$CONFIG_DIR/prompts/personas" "$CONFIG_DIR/connectors"
# SOUL.md 와 브리핑 말투는 저장소 최신본으로 갱신합니다.
cp configs/openjarvis/personas/manager/SOUL.md "$PERSONA_DIR/SOUL.md"
cp configs/openjarvis/prompts/personas/manager.md "$CONFIG_DIR/prompts/personas/manager.md"
# 사용자가 채운 USER.md / MEMORY.md 는 보존합니다.
for f in USER.md MEMORY.md; do
    if [[ -f "$PERSONA_DIR/$f" ]]; then
        info "$f 는 이미 있어 그대로 둡니다"
    else
        cp "configs/openjarvis/personas/manager/$f" "$PERSONA_DIR/$f"
        info "$f 양식 복사"
    fi
done

# ── 7. 호칭·날씨·뉴스 ───────────────────────────────────────
step 7/9 "호칭과 부가 정보"

HONORIFIC="$(ask "브리핑에서 부를 호칭" "대표님")"
# 따옴표·역슬래시는 TOML 문자열을 깨뜨리므로 제거합니다.
HONORIFIC="${HONORIFIC//\"/}"; HONORIFIC="${HONORIFIC//\\/}"
sed -i.tmp "s|^honorific = .*|honorific = \"$HONORIFIC\"|" "$CONFIG_FILE" && rm -f "$CONFIG_FILE.tmp"
info "호칭: $HONORIFIC"

WEATHER_FILE="$CONFIG_DIR/connectors/weather.json"
if [[ -f "$WEATHER_FILE" ]]; then
    info "날씨 설정이 이미 있어 그대로 둡니다"
else
    WEATHER_KEY="$(ask "OpenWeatherMap API 키 (없으면 Enter 로 건너뜀)" "")"
    if [[ -n "$WEATHER_KEY" ]]; then
        WEATHER_LOC="$(ask "지역 (영문, 예: Seoul,KR)" "Seoul,KR")"
        WEATHER_KEY="$WEATHER_KEY" WEATHER_LOC="$WEATHER_LOC" WEATHER_FILE="$WEATHER_FILE" \
            uv run python -c 'import json, os; json.dump({"api_key": os.environ["WEATHER_KEY"], "location": os.environ["WEATHER_LOC"]}, open(os.environ["WEATHER_FILE"], "w"))'
        chmod 600 "$WEATHER_FILE"
        info "날씨 설정 저장 (키 활성화까지 최대 2시간 걸릴 수 있습니다)"
    else
        info "날씨 건너뜀"
    fi
fi

NEWS_FILE="$CONFIG_DIR/connectors/news_rss.json"
if [[ -f "$NEWS_FILE" ]]; then
    info "뉴스 설정이 이미 있어 그대로 둡니다"
else
    cat >"$NEWS_FILE" <<'EOF'
{"feeds": [
  {"name": "연합뉴스", "url": "https://www.yna.co.kr/rss/news.xml"}
]}
EOF
    info "뉴스 기본 피드 저장: $NEWS_FILE (원하는 RSS 로 바꾸셔도 됩니다)"
fi

# ── 8. Gmail ────────────────────────────────────────────────
step 8/9 "Gmail 연결"

if [[ $ASSUME_YES -eq 1 || ! -t 0 ]]; then
    info "자동 모드라 건너뜁니다. 나중에: ${JARVIS[*]} connect gmail"
else
    info "먼저 Google Cloud Console 에서 준비가 필요합니다:"
    info "  1) 프로젝트 생성 → Gmail API 사용 설정"
    info "  2) OAuth 클라이언트 만들기 (유형: 데스크톱 앱)"
    info "  3) 아래 입력란에  클라이언트ID:클라이언트시크릿  을 붙여 넣으면 브라우저가 열립니다"
    if confirm "지금 Gmail 을 연결하시겠습니까?"; then
        "${JARVIS[@]}" connect gmail </dev/tty || warn "Gmail 연결에 실패했습니다. 나중에 다시: ${JARVIS[*]} connect gmail"
    else
        info "건너뜀. 나중에: ${JARVIS[*]} connect gmail"
    fi
fi

# ── 9. 아침 브리핑 ──────────────────────────────────────────
step 9/9 "아침 브리핑 예약"

if [[ $NO_SCHEDULE -eq 1 ]]; then
    info "예약 생략 (--no-schedule)"
else
    "${JARVIS[@]}" digest --schedule "$DIGEST_CRON" || warn "브리핑 예약에 실패했습니다."
    if pgrep -f "jarvis scheduler start" >/dev/null 2>&1; then
        info "예약 실행기가 이미 실행 중입니다"
    elif confirm "예약 실행기를 지금 백그라운드로 시작하시겠습니까?"; then
        mkdir -p "$CONFIG_DIR/logs"
        nohup "${JARVIS[@]}" scheduler start >"$CONFIG_DIR/logs/scheduler.log" 2>&1 &
        info "시작됨 (로그: $CONFIG_DIR/logs/scheduler.log)"
        warn "컴퓨터를 재시작하면 다시 실행해야 합니다: ${JARVIS[*]} scheduler start"
    fi
fi

# ── 마무리 ──────────────────────────────────────────────────
printf '\n\033[1;32m설치가 끝났습니다.\033[0m\n'
cat <<EOF

남은 일:
  1. 본인 정보 채우기
       $PERSONA_DIR/USER.md     (호칭, 활동 분야, 거주 지역)
       $PERSONA_DIR/MEMORY.md   (일정 선호, 업무 기준, 거래처)
  2. 상태 점검:   cd "$REPO_DIR" && uv run jarvis doctor
  3. 써 보기:     uv run jarvis ask "안 읽은 메일 중 회신 필요한 것만 추려줘"
                  uv run jarvis                       (대화 모드)
                  uv run jarvis digest                (오늘 브리핑, 음성)
                  uv run jarvis chat --voice          (말로 대화)

음성: 듣기는 내 컴퓨터에서 처리하고, 말하기는 무료 Microsoft 한국어 음성을 씁니다.
      첫 음성 대화 때 인식 모델(약 500MB)을 한 번 내려받습니다.
EOF
