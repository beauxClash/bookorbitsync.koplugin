#!/bin/sh
# Tests the sync plugin against a real, throwaway BookOrbit server. Needs Docker only.
#   1. its client and sync logic, headless, with KOReader's own LuaJIT and libraries;
#   2. the whole plugin in KOReader's desktop emulator, driven through
#      test/emulator/bookorbitsynctest.koplugin, with screenshots in test/emulator/out/.
# KEEP=1 leaves the server running afterwards (http://127.0.0.1:3998).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
WORK="$HERE/out"
SHOTS="$HERE/emulator/out"
KOREADER=v2026.07.1
PROJECT=bookorbitsync-test
NET=${PROJECT}_default
export BOOKORBIT_PORT=3998

rm -rf "$WORK" "$SHOTS"
mkdir -p "$WORK/books" "$SHOTS/state/plugins" "$SHOTS/books"
python3 "$HERE/make_books.py" "$WORK/books"

# Fresh secrets every run; nothing here is reused.
cat > "$WORK/.env" <<EOF
POSTGRES_PASSWORD=$(openssl rand -hex 12)
JWT_SECRET=$(openssl rand -hex 32)
SETUP_BOOTSTRAP_TOKEN=$(openssl rand -hex 16)
BOOK_REQUEST_ENCRYPTION_KEY=$(openssl rand -hex 32)
BOOKS_DIR=$WORK/books
EOF
. "$WORK/.env"
compose() { docker compose -p "$PROJECT" -f "$HERE/compose.yml" --env-file "$WORK/.env" "$@"; }
cleanup() { [ "${KEEP:-0}" = 1 ] || compose down -v >/dev/null 2>&1; }
trap cleanup EXIT

echo "Starting BookOrbit…"
compose down -v >/dev/null 2>&1 || true # a kept server from an earlier run
compose up -d --quiet-pull >/dev/null 2>&1
API=http://127.0.0.1:$BOOKORBIT_PORT/api/v1
i=0
until curl -fs "$API/health" >/dev/null 2>&1; do
    i=$((i+1)); [ "$i" -ge 120 ] && { echo "BookOrbit did not start"; compose logs bookorbit | tail -20; exit 1; }
    sleep 1
done

json() { curl -fsS -H 'content-type: application/json' "$@"; }
json -X POST "$API/auth/setup" -H "x-setup-token: $SETUP_BOOTSTRAP_TOKEN" \
    -d '{"username":"reader","name":"Reader","email":"reader@example.com","password":"Testpass123"}' >/dev/null
TOKEN=$(json -X POST "$API/auth/login" -d '{"username":"reader","password":"Testpass123","clientKind":"native"}' \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["accessToken"])')
json -X POST "$API/koreader/credentials" -H "authorization: Bearer $TOKEN" -d '{"username":"kobo","password":"kopass"}' >/dev/null
json -X POST "$API/libraries" -H "authorization: Bearer $TOKEN" \
    -d '{"name":"Books","icon":"book","folders":["/books"]}' >/dev/null
i=0
KOKEY=$(python3 -c 'import hashlib; print(hashlib.md5(b"kopass").hexdigest())')
until curl -fs -H "x-auth-user: kobo" -H "x-auth-key: $KOKEY" "$API/koreader/plugin/catalog/books" | grep -q '"total":10'; do
    i=$((i+1)); [ "$i" -ge 60 ] && { echo "The library scan found nothing"; exit 1; }
    sleep 1
done

docker build -q -t bookorbitsync-emu --build-arg KOREADER="$KOREADER" "$HERE/emulator" >/dev/null

status=0
echo "== sync client against BookOrbit"
docker run --rm --network "$NET" -v "$REPO:/plugin:ro" -v "$HERE:/test:ro" \
    -v "$WORK/books:/books:ro" \
    -e BO_URL=http://bookorbit:3000 -e BO_KO_USER=kobo -e BO_KO_PASS=kopass -e BOOKS=/books \
    -e SDL_VIDEODRIVER=dummy -e XDG_RUNTIME_DIR=/tmp -w /opt/lib/koreader \
    bookorbitsync-emu ./luajit /test/client_test.lua >"$WORK/client.log" 2>&1 || status=1
grep -E '^(PASS|FAIL|ALL|[0-9]+ FAILED)' "$WORK/client.log" || { tail -20 "$WORK/client.log"; status=1; }

echo "== sync plugin in the KOReader emulator"
cp -R "$WORK/books/Mara Lind" "$SHOTS/books/"
ln -s /plugin "$SHOTS/state/plugins/bookorbitsync.koplugin"
ln -s /driver "$SHOTS/state/plugins/bookorbitsynctest.koplugin"
docker run --rm --network "$NET" \
    -v "$REPO:/plugin:ro" -v "$HERE/emulator/bookorbitsynctest.koplugin:/driver:ro" \
    -v "$SHOTS:/out" -e BOSYNC_EMU_OUT=/out -e BOSYNC_EMU_SERVER=http://bookorbit:3000 \
    -e KO_HOME=/out/state -e SDL_AUDIODRIVER=dummy -e XDG_RUNTIME_DIR=/tmp \
    -e EMULATE_READER_W=1072 -e EMULATE_READER_H=1448 -e EMULATE_READER_DPI=300 -e EMULATE_BW_SCREEN=1 \
    -w /opt/lib/koreader bookorbitsync-emu \
    sh -c 'Xvfb :9 -screen 0 1600x2000x24 -nolisten tcp >/dev/null 2>&1 & sleep 1; DISPLAY=:9 timeout 300 ./reader.lua -d /out/books' \
    >"$SHOTS/emulator.log" 2>&1 || true
cat "$SHOTS/results.txt" 2>/dev/null || { echo "No results, see $SHOTS/emulator.log"; status=1; }
grep -q '^ALL PASSED' "$SHOTS/results.txt" 2>/dev/null || status=1
echo "Screenshots and logs: $SHOTS"
exit $status
