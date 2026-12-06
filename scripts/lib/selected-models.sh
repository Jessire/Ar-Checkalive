#!/usr/bin/env bash
# Each explicitly selected model gets its own existing pool worker and state file.

run_selected_models() (
  local state_dir pool_worker worker_iterations protocol model phase notified index=0
  local worker_pid worker_status=0 snapshot snapshot_status=0 payload
  local -a worker_pids=()
  umask 077
  state_dir="$(mktemp -d)"

  cleanup_selected_models() {
    local pid
    for pid in "${worker_pids[@]}"; do kill_tree "$pid"; done
    rm -rf "$state_dir"
  }
  trap cleanup_selected_models EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ "$mode" = start ]; then unset MODEL_STATES; fi
  env -u ANYROUTER_TOKENS -u ANYROUTER_TOKEN -u GITHUB_TOKEN \
    -u TG_BOT_TOKEN -u TG_CHAT_ID -u QQ_EMAIL -u QQ_SMTP_AUTH_CODE \
    "$(py)" "$SCRIPT_DIR/lib/model-config.py" plan "$state_dir"
  if [ ! -s "$state_dir/plan.tsv" ]; then
    printf '%s\n' '模型清单为空, 本次运行结束.'
    exit 0
  fi

  pool_worker="${POOL_WORKER_COMMAND:-$SCRIPT_DIR/pool-worker.sh}"
  worker_iterations="${MAX_ITERATIONS:-0}"
  if [ "$once" = true ] && [ "$worker_iterations" -eq 0 ]; then worker_iterations=1; fi
  while IFS=$'\t' read -r protocol model phase notified; do
    write_state_file "$state_dir/$index.state" "$phase" "$model" "$notified" "$chain_id" "$chain_started_epoch"
    case "$phase" in
      config_error|done) ;;
      *)
        printf '已选择协议=%s 模型=%s\n' "$protocol" "$model"
        env -u GITHUB_TOKEN -u ANYROUTER_TOKENS \
          ANYROUTER_TOKEN="$token" CHAIN_ID="$chain_id" CHAIN_STARTED_EPOCH="$chain_started_epoch" \
          MAX_DURATION_SEC="$max_duration" MAX_ITERATIONS="$worker_iterations" \
          ALLOW_MODEL_REDISCOVERY=false MODEL_OVERRIDE="$model" \
          bash "$pool_worker" "$protocol" "$base_url" "$model" "$state_dir/$index.state" &
        worker_pids+=("$!")
        ;;
    esac
    index=$((index + 1))
  done < "$state_dir/plan.tsv"

  for index in "${!worker_pids[@]}"; do
    worker_pid="${worker_pids[$index]}"
    wait "$worker_pid" || worker_status=1
    worker_pids[$index]=''
  done
  [ "$worker_status" -eq 0 ] || { printf '%s\n' '模型 worker 异常退出.' >&2; exit 1; }
  [ "$once" = false ] || exit 0

  snapshot="$(env -u ANYROUTER_TOKENS -u ANYROUTER_TOKEN -u TG_BOT_TOKEN \
    -u TG_CHAT_ID -u QQ_EMAIL -u QQ_SMTP_AUTH_CODE \
    "$(py)" "$SCRIPT_DIR/lib/model-config.py" snapshot "$state_dir")" || snapshot_status=$?
  if [ "$snapshot_status" -eq 3 ]; then
    printf '%s\n' '所选模型均已结束, 接力停止.'
    exit 0
  fi
  [ "$snapshot_status" -eq 0 ] || exit "$snapshot_status"
  payload="$(env -u ANYROUTER_TOKENS -u ANYROUTER_TOKEN -u TG_BOT_TOKEN \
    -u TG_CHAT_ID -u QQ_EMAIL -u QQ_SMTP_AUTH_CODE \
    "$(py)" - "$state_dir/models.json" "$snapshot" "$chain_id" "$chain_started_epoch" <<'PY'
import json, os, sys

config_path, states, chain_id, started = sys.argv[1:]
print(json.dumps({
    "ref": os.environ["GITHUB_REF_NAME"],
    "inputs": {
        "mode": "relay",
        "models": open(config_path, encoding="utf-8").read(),
        "model_states": states,
        "chain_id": chain_id,
        "chain_started_epoch": started,
    },
}, separators=(",", ":")))
PY
)"
  if ! github_curl -X POST -H 'Content-Type: application/json' \
    "$ACTIONS_API_URL/repos/$GITHUB_REPOSITORY/actions/workflows/$ACTIONS_WORKFLOW_ID/dispatches" \
    --data-binary "$payload" >/dev/null; then
    send_notify_safe 'Anyrouter relay 失败' \
      "下一轮模型探测未能启动. Actions ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-unknown}/actions/runs/${GITHUB_RUN_ID:-unknown}" || true
    printf '%s\n' '所选模型接力调度失败.' >&2
    exit 1
  fi
  printf '已为链 %s 调度所选模型的下一棒.\n' "$chain_id"
)
