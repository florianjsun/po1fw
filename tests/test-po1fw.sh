#!/bin/sh
# po1fw POSIX Shell 自动化测试套件（零外部依赖）
set -eu

ROOT_DIR=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
SCRIPT="$ROOT_DIR/po1fw.sh"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM

PASS=0
FAIL=0

assert_ok() {
  name="$1"
  PASS=$((PASS + 1))
  printf '  [PASS] %s\n' "$name"
}

assert_fail() {
  name="$1"
  detail="$2"
  FAIL=$((FAIL + 1))
  printf '  [FAIL] %s: %s\n' "$name" "$detail" >&2
}

# 创建 mock curl
MOCK_CURL="$TMP_DIR/mock-curl"
CALL_LOG="$TMP_DIR/calls.log"
STATE_FILE="$TMP_DIR/attempt.count"

cat > "$MOCK_CURL" <<'EOF'
#!/bin/sh
url=""
for arg in "$@"; do
  url="$arg"
done
printf '%s\n' "$*" >> "$MOCK_CALL_LOG"

case "${MOCK_MODE:-ok}" in
  ok)
    printf '{"status":200,"msg":"当前公网 IP 已在白名单中，未新增或替换记录","data":{"cidr":"203.0.113.42\\/32","action":"exists","mode":"fifo","slot":null,"changed":0,"matched_cidr":"203.0.113.42\\/32","matched_slot":null,"removed_cidr":"","entry_policy":"single_ip","prefix_length":32}}\n200'
    exit 0
    ;;
  retry_once)
    n=0
    [ -f "$MOCK_STATE" ] && n=$(cat "$MOCK_STATE")
    n=$((n + 1))
    printf '%s' "$n" > "$MOCK_STATE"
    if [ "$n" -eq 1 ]; then
      printf 'Bad Gateway\n502'
      exit 0
    fi
    printf '{"status":200,"msg":"加白成功","data":{"cidr":"203.0.113.43\\/32","action":"added","mode":"fifo","slot":null,"changed":1,"removed_cidr":"198.51.100.1\\/32"}}\n200'
    exit 0
    ;;
  api_err)
    printf '{"status":401,"msg":"无效 token"}\n200'
    exit 0
    ;;
esac
EOF
chmod 755 "$MOCK_CURL"

echo "Running po1fw.sh tests..."

# 1. --help
out=$(/bin/sh "$SCRIPT" --help)
if printf '%s' "$out" | grep -q 'po1fw <tokens>'; then
  assert_ok "--help outputs usage"
else
  assert_fail "--help outputs usage" "$out"
fi

# 2. Single token GET + escaped \/32 parsing
: > "$CALL_LOG"
out=$(MOCK_CALL_LOG="$CALL_LOG" MOCK_MODE=ok PO1FW_CURL="$MOCK_CURL" PO1FW_RETRY_DELAY=0 /bin/sh "$SCRIPT" "ctecsfw_demo_token_001")
if printf '%s' "$out" | grep -q 'IP=203.0.113.42/32' && grep -q 'whitelist?token=ctecsfw_demo_token_001' "$CALL_LOG"; then
  assert_ok "single token GET & JSON unescape"
else
  assert_fail "single token GET & JSON unescape" "$out"
fi

# 3. Multi-token + optional @slot
: > "$CALL_LOG"
out=$(MOCK_CALL_LOG="$CALL_LOG" MOCK_MODE=ok PO1FW_CURL="$MOCK_CURL" PO1FW_RETRY_DELAY=0 /bin/sh "$SCRIPT" "ctecsfw_demo_A@0,ctecsfw_demo_B")
if grep -q 'token=ctecsfw_demo_A&slot=0' "$CALL_LOG" && grep -q 'token=ctecsfw_demo_B' "$CALL_LOG"; then
  assert_ok "multi-token & @slot query param"
else
  assert_fail "multi-token & @slot query param" "$(cat "$CALL_LOG")"
fi

# 4. Retry on transient 502
: > "$CALL_LOG"
rm -f "$STATE_FILE"
out=$(MOCK_CALL_LOG="$CALL_LOG" MOCK_STATE="$STATE_FILE" MOCK_MODE=retry_once PO1FW_CURL="$MOCK_CURL" PO1FW_RETRY_DELAY=0 /bin/sh "$SCRIPT" "ctecsfw_demo_retry")
if printf '%s' "$out" | grep -q 'IP=203.0.113.43/32' && printf '%s' "$out" | grep -q 'removed=198.51.100.1/32'; then
  assert_ok "retry recovers after transient 502"
else
  assert_fail "retry recovers after transient 502" "$out"
fi

# 5. Reject invalid token format
if MOCK_CALL_LOG="$CALL_LOG" MOCK_MODE=ok PO1FW_CURL="$MOCK_CURL" /bin/sh "$SCRIPT" "pgnfw_wrong_prefix" >/dev/null 2>&1; then
  assert_fail "reject non-ctecsfw token" "expected non-zero exit"
else
  assert_ok "reject non-ctecsfw token"
fi

# 6. Safe config parsing (must NOT execute embedded shell commands)
MARKER="$TMP_DIR/pwned"
CONF="$TMP_DIR/po1fw.conf"
cat > "$CONF" <<EOF
# comment
PO1FW_TOKENS="ctecsfw_from_conf"
\$(touch "$MARKER")
EOF
: > "$CALL_LOG"
out=$(MOCK_CALL_LOG="$CALL_LOG" MOCK_MODE=ok PO1FW_CURL="$MOCK_CURL" PO1FW_CONF="$CONF" PO1FW_TOKENS="" /bin/sh "$SCRIPT")
if [ ! -e "$MARKER" ] && grep -q 'token=ctecsfw_from_conf' "$CALL_LOG"; then
  assert_ok "safe config file parsing"
else
  assert_fail "safe config file parsing" "marker or token mismatch"
fi

# 7. API error returns non-zero without infinite retry
if MOCK_CALL_LOG="$CALL_LOG" MOCK_MODE=api_err PO1FW_CURL="$MOCK_CURL" PO1FW_RETRY_DELAY=0 /bin/sh "$SCRIPT" "ctecsfw_bad_tok" >/dev/null 2>&1; then
  assert_fail "API status!=200 exits non-zero" "expected non-zero exit"
else
  assert_ok "API status!=200 exits non-zero"
fi

# 8. Shell syntax check on all .sh files
for shfile in "$ROOT_DIR/po1fw.sh" "$ROOT_DIR/install-linux.sh" "$ROOT_DIR/openwrt/install-openwrt.sh"; do
  if /bin/sh -n "$shfile"; then
    assert_ok "sh -n $(basename "$shfile")"
  else
    assert_fail "sh -n $(basename "$shfile")" "syntax error"
  fi
done

printf 'Summary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
