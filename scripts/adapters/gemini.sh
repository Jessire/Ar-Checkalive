#!/usr/bin/env bash
# 第三路通过 Anyrouter 的 Gemini v1beta generateContent 接口探测。
set -euo pipefail

if [ "$#" -ne 3 ] || [ -z "${ANYROUTER_TOKEN:-}" ]; then
  printf 'Usage: %s BASE_URL MODEL PROMPT (token via ANYROUTER_TOKEN)\n' "$0" >&2
  exit 2
fi
token="$ANYROUTER_TOKEN"
base_url_arg="$1"
model="$2"
prompt="$3"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

base_url="$(normalize_gemini_base_url "$base_url_arg")"
start_epoch="$(date +%s)"
REQUEST_TIMEOUT_SEC="${REQUEST_TIMEOUT_SEC:-120}"
[[ "$REQUEST_TIMEOUT_SEC" =~ ^[1-9][0-9]*$ ]] || {
  printf 'status=invalid\nhttp_code=000\nelapsed_sec=0\ncli_exit_code=0\nmessage=invalid_timeout_setting\n'
  exit 0
}
model="${model#models/}"
[[ "$model" =~ ^[A-Za-z0-9._+-]{1,128}$ ]] || {
  printf 'status=invalid\nhttp_code=000\nelapsed_sec=0\ncli_exit_code=0\nmessage=invalid_request\n'
  exit 0
}

umask 077
work_dir="$(mktemp -d)"
payload_file="$work_dir/payload.json"
response_file="$work_dir/response.json"
curl_config="$work_dir/curl.conf"
curl_pid=''

trap 'rm -rf "$work_dir"' EXIT
trap 'trap - TERM INT; kill_tree "$curl_pid"; rm -rf "$work_dir"; exit 143' TERM INT

"$(py)" - "$prompt" "$payload_file" <<'PY'
import json, sys

prompt, destination = sys.argv[1], sys.argv[2]
payload = {
    "contents": [{"role": "user", "parts": [{"text": prompt}]}],
    "generationConfig": {"maxOutputTokens": 512},
}
with open(destination, "w", encoding="utf-8") as handle:
    json.dump(payload, handle, ensure_ascii=False)
PY
# key 只写进私有 curl 配置，不进入 argv 或响应文件。
printf 'header = "x-goog-api-key: %s"\nheader = "Content-Type: application/json"\n' \
  "$token" > "$curl_config"

curl_status=0
set +e
env -u GITHUB_TOKEN -u QQ_EMAIL -u QQ_SMTP_AUTH_CODE -u TG_BOT_TOKEN -u TG_CHAT_ID \
  -u ANYROUTER_TOKEN -u ANYROUTER_TOKENS \
  timeout --foreground --kill-after=5 "$REQUEST_TIMEOUT_SEC" \
  curl --silent --show-error --config "$curl_config" \
    --connect-timeout "$(( REQUEST_TIMEOUT_SEC < 15 ? REQUEST_TIMEOUT_SEC : 15 ))" \
    --max-time "$REQUEST_TIMEOUT_SEC" \
    --write-out '%{http_code}' --output "$response_file" \
    --data-binary "@$payload_file" \
    "$base_url/models/$model:generateContent" >"$work_dir/http_code" 2>/dev/null &
curl_pid=$!
wait "$curl_pid" || curl_status=$?
curl_pid=''
set -e

elapsed_sec="$(( $(date +%s) - start_epoch ))"
http_code="$(tr -cd '0-9' < "$work_dir/http_code" 2>/dev/null || true)"
[[ "$http_code" =~ ^[0-9]{3}$ ]] || http_code=000

if [ "$curl_status" -eq 124 ] || [ "$curl_status" -eq 28 ]; then
  printf 'status=retryable\nhttp_code=%s\nelapsed_sec=%s\ncli_exit_code=%s\nmessage=request_timeout\n' \
    "$http_code" "$elapsed_sec" "$curl_status"
  exit 0
fi
if [ "$curl_status" -ne 0 ]; then
  printf 'status=retryable\nhttp_code=%s\nelapsed_sec=%s\ncli_exit_code=%s\nmessage=transport_error\n' \
    "$http_code" "$elapsed_sec" "$curl_status"
  exit 0
fi

if [ "$http_code" = 200 ]; then
  if [ -s "$response_file" ] && "$(py)" - "$response_file" <<'PY'
import json, sys

try:
    payload = json.load(open(sys.argv[1], encoding="utf-8"))
except (OSError, ValueError):
    raise SystemExit(1)

if not isinstance(payload, dict) or payload.get("error"):
    raise SystemExit(1)
candidates = payload.get("candidates")
if not isinstance(candidates, list):
    raise SystemExit(1)
for candidate in candidates:
    content = candidate.get("content") if isinstance(candidate, dict) else None
    parts = content.get("parts") if isinstance(content, dict) else None
    if not isinstance(parts, list):
        continue
    for part in parts:
        if not isinstance(part, dict) or part.get("thought"):
            continue
        text = part.get("text")
        if isinstance(text, str) and text.strip():
            raise SystemExit(0)
raise SystemExit(1)
PY
  then
    printf 'status=success\nhttp_code=200\nelapsed_sec=%s\ncli_exit_code=0\nmessage=non_empty_response\n' "$elapsed_sec"
  else
    printf 'status=retryable\nhttp_code=200\nelapsed_sec=%s\ncli_exit_code=0\nmessage=empty_response\n' "$elapsed_sec"
  fi
  exit 0
fi

status=retryable
message=cli_or_upstream_error
case "$http_code" in
  429|529)
    status=rate_limited
    message=capacity_limited
    ;;
  401|403)
    status=invalid
    message=authentication_error
    ;;
  404|405|415|501)
    status=invalid
    message=model_or_protocol_error
    ;;
  400|422)
    status=invalid
    message=request_configuration_error
    ;;
  5??)
    message=upstream_error
    ;;
esac
if { [ "$status" = retryable ] || [ "$message" = request_configuration_error ]; } && grep -Eqi 'unknown[ _-]*model|model.*(not found|does not exist|unsupported|not supported)|unsupported.*(model|protocol)|not supported for generateContent' "$response_file" 2>/dev/null; then
  status=invalid
  message=model_or_protocol_error
fi
if [ "$status" = retryable ] && grep -Eqi 'rate[ _-]*limit|too many requests|capacity' "$response_file" 2>/dev/null; then
  status=rate_limited
  message=capacity_limited
fi

printf 'status=%s\nhttp_code=%s\nelapsed_sec=%s\ncli_exit_code=%s\nmessage=%s\n' \
  "$status" "$http_code" "$elapsed_sec" "$curl_status" "$message"
