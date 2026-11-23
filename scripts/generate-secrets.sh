#!/bin/sh
# .env의 Spotify 설정으로 아이폰 앱용 Secrets.swift를 만든다.
# Secrets.swift는 .gitignore에 들어 있어 커밋되지 않는다. 값은 화면에 출력하지 않는다.
#
#   sh scripts/generate-secrets.sh
#
# .env를 바꾼 뒤에는 다시 실행하고 Xcode에서 다시 빌드한다.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="$ROOT/.env"
OUT="$ROOT/BpmRun/BpmRun/Secrets.swift"

if [ ! -f "$ENV_FILE" ]; then
  echo "오류: $ENV_FILE 이 없습니다. .env.example을 복사해 값을 채우세요." >&2
  exit 1
fi

read_value() {
  grep -E "^$1=" "$ENV_FILE" | tail -n 1 | cut -d= -f2- | tr -d ' "\r'
}

CLIENT_ID="$(read_value SPOTIFY_CLIENT_ID)"
REDIRECT_URI="$(read_value SPOTIFY_REDIRECT_URI)"

if [ -z "$CLIENT_ID" ] || [ -z "$REDIRECT_URI" ]; then
  echo "오류: .env에 SPOTIFY_CLIENT_ID와 SPOTIFY_REDIRECT_URI가 모두 있어야 합니다." >&2
  exit 1
fi

cat > "$OUT" <<EOF
// 자동 생성 파일 — scripts/generate-secrets.sh 가 .env로 만든다. 직접 고치지 말 것. 커밋 금지.
enum Secrets {
    static let spotifyClientID = "$CLIENT_ID"
    static let spotifyRedirectURI = "$REDIRECT_URI"
}
EOF

echo "Secrets.swift 생성 완료 (Client ID ${#CLIENT_ID}자)"
