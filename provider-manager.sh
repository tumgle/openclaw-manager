#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="${OPENCLAW_CONFIG_FILE:-$HOME/.openclaw/openclaw.json}"
BACKUP_DIR="${OPENCLAW_BACKUP_DIR:-$HOME/.openclaw/backups}"
SERVICE_NAME="${OPENCLAW_SERVICE_NAME:-openclaw-gateway}"
RESTART_CMD_DEFAULT="systemctl --user restart ${SERVICE_NAME}"
DAEMON_RELOAD_CMD_DEFAULT="systemctl --user daemon-reload"

mkdir -p "$BACKUP_DIR"

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "缺少命令: $1" >&2
    exit 1
  }
}

usage() {
  cat <<'EOF'
OpenClaw 供应商管理脚本

命令菜单：
  menu                                               打开交互式中文菜单
  list                                               列出所有供应商
  show --name 名称                                   查看某个供应商详情
  show-default                                       查看当前默认模型
  add --name 名称 --base-url 地址 --api-key 密钥 --model 模型
                                                     新增供应商（若同名则覆盖）
  add-model --name 名称 --model 模型 [其他参数]       给已有供应商追加模型
  rename-provider --old-name 旧名称 --new-name 新名称 重命名供应商
  remove-model --name 名称 --model 模型              删除某个供应商下的单个模型
  remove --name 名称                                 删除整个供应商
  test --base-url 地址 --api-key 密钥 --model 模型   直接测试接口
  test-provider --name 名称 [--model 模型]           按已存在供应商配置测试接口
  set-default --provider 名称 --model 模型           设置默认模型
  toggle-proxy --set 代理地址                        给 OpenClaw 设置代理
  toggle-proxy --unset                               清除 OpenClaw 代理
  backups                                            列出配置备份
  restore-last                                       恢复最近一次配置备份
  restore --file 备份文件路径                        从指定备份恢复配置
  export-provider --name 名称 --file 文件路径        导出单个供应商到 JSON 文件
  import-provider --file 文件路径                    从 JSON 文件导入供应商
  health-check                                       执行本地健康检查
  help                                               显示本帮助

常用示例：
  ./provider-manager.sh menu
  ./provider-manager.sh list
  ./provider-manager.sh show --name HDD

  ./provider-manager.sh add \
    --name DDD \
    --base-url https://www.codexapis.com/v1 \
    --api-key sk-xxx \
    --model gpt-5.4

  ./provider-manager.sh add-model \
    --name HDD \
    --model claude-sonnet-4 \
    --display-name "HDD / claude-sonnet-4"

  ./provider-manager.sh rename-provider --old-name HDD --new-name CPA
  ./provider-manager.sh remove --name DDD
  ./provider-manager.sh remove-model --name HDD --model claude-sonnet-4

  ./provider-manager.sh test \
    --base-url https://www.codexapis.com/v1 \
    --api-key sk-xxx \
    --model gpt-5.4

  ./provider-manager.sh test-provider --name HDD --model gpt-5.4
  ./provider-manager.sh show-default
  ./provider-manager.sh set-default --provider HDD --model gpt-5.4
  ./provider-manager.sh toggle-proxy --set http://127.0.0.1:3128
  ./provider-manager.sh toggle-proxy --unset
  ./provider-manager.sh backups
  ./provider-manager.sh restore-last
  ./provider-manager.sh restore --file ~/.openclaw/backups/openclaw.json.20260408-233000.bak
  ./provider-manager.sh export-provider --name HDD --file /root/hdd-provider.json
  ./provider-manager.sh import-provider --file /root/hdd-provider.json
  ./provider-manager.sh health-check
EOF
}

pause_wait() {
  read -r -p "按回车继续..." _ || true
}

confirm_action() {
  local prompt_text="$1"
  local answer
  read -r -p "$prompt_text [y/N]: " answer
  case "$answer" in
    y|Y|yes|YES) return 0 ;;
    *) echo "已取消。"; return 1 ;;
  esac
}

prompt_required() {
  local prompt_text="$1"
  local var_name="$2"
  local value
  while true; do
    read -r -p "$prompt_text" value
    if [[ -n "$value" ]]; then
      printf -v "$var_name" '%s' "$value"
      return 0
    fi
    echo "不能为空，请重新输入。"
  done
}

prompt_optional_with_default() {
  local prompt_text="$1"
  local default_value="$2"
  local var_name="$3"
  local value

  if [[ -n "$default_value" ]]; then
    read -r -p "$prompt_text [$default_value]: " value
    if [[ -z "$value" ]]; then
      value="$default_value"
    fi
  else
    read -r -p "$prompt_text: " value
  fi

  printf -v "$var_name" '%s' "$value"
}

provider_names() {
  jq -r '.models.providers | keys[]?' "$CONFIG_FILE"
}

show_provider_summary_for_menu() {
  echo
  echo "当前供应商："
  local names
  names="$(provider_names || true)"
  if [[ -z "$names" ]]; then
    echo "  （暂无供应商）"
  else
    while IFS= read -r line; do
      [[ -n "$line" ]] && echo "  - $line"
    done <<< "$names"
  fi
  echo
}

pick_provider_name() {
  local names index choice selected
  mapfile -t names < <(provider_names)

  if [[ ${#names[@]} -eq 0 ]]; then
    echo "当前没有任何供应商。" >&2
    return 1
  fi

  echo "请选择供应商："
  for index in "${!names[@]}"; do
    printf '  %d) %s\n' "$((index + 1))" "${names[$index]}"
  done
  echo "  0) 手动输入名称"

  read -r -p "请输入编号: " choice
  if [[ "$choice" == "0" ]]; then
    prompt_required "请输入供应商名称: " selected
  elif [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#names[@]} )); then
    selected="${names[$((choice - 1))]}"
  else
    echo "无效选择。" >&2
    return 1
  fi

  REPLY="$selected"
  return 0
}

interactive_menu() {
  while true; do
    clear || true
    echo "================ OpenClaw 供应商管理 ================"
    show_provider_summary_for_menu
    echo "1. 列出所有供应商"
    echo "2. 查看供应商详情"
    echo "3. 查看当前默认模型"
    echo "4. 新增供应商"
    echo "5. 给已有供应商追加模型"
    echo "6. 重命名供应商"
    echo "7. 删除单个模型"
    echo "8. 删除整个供应商"
    echo "9. 直接测试接口"
    echo "10. 按供应商测试接口"
    echo "11. 设置默认模型"
    echo "12. 设置代理"
    echo "13. 清除代理"
    echo "14. 查看配置备份"
    echo "15. 恢复最近一次备份"
    echo "16. 从备份列表中选择恢复"
    echo "17. 导出供应商到 JSON"
    echo "18. 从 JSON 导入供应商"
    echo "19. 执行健康检查"
    echo "0. 退出"
    echo "===================================================="

    local choice
    read -r -p "请选择操作编号: " choice

    case "$choice" in
      1)
        list_providers
        pause_wait
        ;;
      2)
        local name=""
        pick_provider_name || { pause_wait; continue; }
        name="$REPLY"
        show_provider --name "$name"
        pause_wait
        ;;
      3)
        show_default_model
        pause_wait
        ;;
      4)
        local name base_url api_key model display_name context_window max_tokens reasoning
        prompt_required "供应商名称: " name
        prompt_required "接口地址(base-url): " base_url
        prompt_required "API Key: " api_key
        prompt_required "模型名称: " model
        prompt_optional_with_default "显示名称" "$name / $model" display_name
        prompt_optional_with_default "上下文窗口(context-window)" "1048576" context_window
        prompt_optional_with_default "最大输出(max-tokens)" "128000" max_tokens
        prompt_optional_with_default "是否开启 reasoning(true/false)" "false" reasoning
        add_provider --name "$name" --base-url "$base_url" --api-key "$api_key" --model "$model" --display-name "$display_name" --context-window "$context_window" --max-tokens "$max_tokens" --reasoning "$reasoning"
        pause_wait
        ;;
      5)
        local name="" model="" display_name="" context_window="" max_tokens="" reasoning=""
        pick_provider_name || { pause_wait; continue; }
        name="$REPLY"
        prompt_required "模型名称: " model
        prompt_optional_with_default "显示名称" "$name / $model" display_name
        prompt_optional_with_default "上下文窗口(context-window)" "1048576" context_window
        prompt_optional_with_default "最大输出(max-tokens)" "128000" max_tokens
        prompt_optional_with_default "是否开启 reasoning(true/false)" "false" reasoning
        add_model_to_provider --name "$name" --model "$model" --display-name "$display_name" --context-window "$context_window" --max-tokens "$max_tokens" --reasoning "$reasoning"
        pause_wait
        ;;
      6)
        local old_name="" new_name=""
        pick_provider_name || { pause_wait; continue; }
        old_name="$REPLY"
        prompt_required "新供应商名称: " new_name
        if confirm_action "确认将供应商 [$old_name] 重命名为 [$new_name] 吗？"; then
          rename_provider --old-name "$old_name" --new-name "$new_name"
        fi
        pause_wait
        ;;
      7)
        local name="" model=""
        pick_provider_name || { pause_wait; continue; }
        name="$REPLY"
        prompt_required "要删除的模型名称: " model
        if confirm_action "确认删除供应商 [$name] 下的模型 [$model] 吗？"; then
          remove_model_from_provider --name "$name" --model "$model"
        fi
        pause_wait
        ;;
      8)
        local name=""
        pick_provider_name || { pause_wait; continue; }
        name="$REPLY"
        if confirm_action "确认删除整个供应商 [$name] 吗？"; then
          remove_provider --name "$name"
        fi
        pause_wait
        ;;
      9)
        local base_url api_key model message max_tokens proxy
        prompt_required "接口地址(base-url): " base_url
        prompt_required "API Key: " api_key
        prompt_required "模型名称: " model
        prompt_optional_with_default "测试消息" "请只回复：OK" message
        prompt_optional_with_default "最大输出(max-tokens)" "32" max_tokens
        prompt_optional_with_default "代理地址(留空则不使用代理)" "" proxy
        if [[ -n "$proxy" ]]; then
          test_provider --base-url "$base_url" --api-key "$api_key" --model "$model" --message "$message" --max-tokens "$max_tokens" --proxy "$proxy"
        else
          test_provider --base-url "$base_url" --api-key "$api_key" --model "$model" --message "$message" --max-tokens "$max_tokens"
        fi
        pause_wait
        ;;
      10)
        local name="" model="" message="" max_tokens="" proxy=""
        pick_provider_name || { pause_wait; continue; }
        name="$REPLY"
        prompt_optional_with_default "模型名称(留空则用该供应商第一个模型)" "" model
        prompt_optional_with_default "测试消息" "请只回复：OK" message
        prompt_optional_with_default "最大输出(max-tokens)" "32" max_tokens
        prompt_optional_with_default "代理地址(留空则不使用代理)" "" proxy
        if [[ -n "$model" && -n "$proxy" ]]; then
          test_existing_provider --name "$name" --model "$model" --message "$message" --max-tokens "$max_tokens" --proxy "$proxy"
        elif [[ -n "$model" ]]; then
          test_existing_provider --name "$name" --model "$model" --message "$message" --max-tokens "$max_tokens"
        elif [[ -n "$proxy" ]]; then
          test_existing_provider --name "$name" --message "$message" --max-tokens "$max_tokens" --proxy "$proxy"
        else
          test_existing_provider --name "$name" --message "$message" --max-tokens "$max_tokens"
        fi
        pause_wait
        ;;
      11)
        local provider="" model=""
        pick_provider_name || { pause_wait; continue; }
        provider="$REPLY"
        prompt_required "模型名称: " model
        if confirm_action "确认将默认模型设置为 [$provider/$model] 吗？"; then
          set_default_model --provider "$provider" --model "$model"
        fi
        pause_wait
        ;;
      12)
        local proxy_url
        prompt_required "代理地址: " proxy_url
        if confirm_action "确认设置 OpenClaw 代理为 [$proxy_url] 吗？"; then
          toggle_proxy --set "$proxy_url"
        fi
        pause_wait
        ;;
      13)
        if confirm_action "确认清除 OpenClaw 当前代理配置吗？"; then
          toggle_proxy --unset
        fi
        pause_wait
        ;;
      14)
        list_backups
        pause_wait
        ;;
      15)
        if confirm_action "确认恢复最近一次配置备份吗？这会覆盖当前配置。"; then
          restore_last_backup
        fi
        pause_wait
        ;;
      16)
        local backup_file
        pick_backup_file backup_file || { pause_wait; continue; }
        if confirm_action "确认恢复这个备份吗？这会覆盖当前配置。"; then
          restore_backup_file --file "$backup_file"
        fi
        pause_wait
        ;;
      17)
        local name="" output_file=""
        pick_provider_name || { pause_wait; continue; }
        name="$REPLY"
        prompt_required "导出文件路径: " output_file
        export_provider --name "$name" --file "$output_file"
        pause_wait
        ;;
      18)
        local input_file
        prompt_required "导入文件路径: " input_file
        if confirm_action "确认从该文件导入供应商吗？同名供应商会被覆盖。"; then
          import_provider --file "$input_file"
        fi
        pause_wait
        ;;
      19)
        health_check
        pause_wait
        ;;
      0)
        echo "已退出。"
        break
        ;;
      *)
        echo "无效选择，请重新输入。"
        pause_wait
        ;;
    esac
  done
}

backup_config() {
  local ts
  ts="$(date +%Y%m%d-%H%M%S)"
  cp "$CONFIG_FILE" "$BACKUP_DIR/openclaw.json.$ts.bak"
}

restart_openclaw() {
  if command -v systemctl >/dev/null 2>&1; then
    bash -lc "$DAEMON_RELOAD_CMD_DEFAULT" || true
    bash -lc "$RESTART_CMD_DEFAULT"
    echo "已重启 ${SERVICE_NAME} 服务"
  else
    echo "未检测到 systemctl，请手动重启 OpenClaw" >&2
  fi
}

list_providers() {
  need_cmd jq
  jq -r '
    .models.providers
    | to_entries[]
    | [.key, .value.baseUrl, ((.value.models // []) | map(.id) | join(", "))]
    | @tsv
  ' "$CONFIG_FILE" | awk 'BEGIN{print "供应商\t接口地址\t模型列表"} {print}'
}

show_provider() {
  need_cmd jq

  local name=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$name" ]] || {
    echo "show 缺少 --name" >&2
    usage
    exit 1
  }

  jq --arg name "$name" '.models.providers[$name]' "$CONFIG_FILE"
}

show_default_model() {
  need_cmd jq
  jq -r '.agents.defaults.model.primary // "未设置默认模型"' "$CONFIG_FILE"
}

build_model_json() {
  local model="$1"
  local display_name="$2"
  local context_window="$3"
  local max_tokens="$4"
  local reasoning="$5"

  jq -nc \
    --arg model "$model" \
    --arg displayName "$display_name" \
    --argjson contextWindow "$context_window" \
    --argjson maxTokens "$max_tokens" \
    --argjson reasoning "$reasoning" \
    '{
      id: $model,
      name: $displayName,
      api: "openai-completions",
      reasoning: $reasoning,
      input: ["text", "image"],
      cost: {
        input: 0,
        output: 0,
        cacheRead: 0,
        cacheWrite: 0
      },
      contextWindow: $contextWindow,
      maxTokens: $maxTokens
    }'
}

add_provider() {
  need_cmd jq

  local name="" base_url="" api_key="" model="" display_name="" context_window="1048576" max_tokens="128000" reasoning="false"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      --base-url) base_url="$2"; shift 2 ;;
      --api-key) api_key="$2"; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      --display-name) display_name="$2"; shift 2 ;;
      --context-window) context_window="$2"; shift 2 ;;
      --max-tokens) max_tokens="$2"; shift 2 ;;
      --reasoning) reasoning="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$name" && -n "$base_url" && -n "$api_key" && -n "$model" ]] || {
    echo "add 缺少必要参数" >&2
    usage
    exit 1
  }

  if [[ -z "$display_name" ]]; then
    display_name="$name / $model"
  fi

  backup_config

  local tmp model_json
  tmp="$(mktemp)"
  model_json="$(build_model_json "$model" "$display_name" "$context_window" "$max_tokens" "$reasoning")"

  local provider_lc full_model
  provider_lc="$(echo "$name" | tr '[:upper:]' '[:lower:]')"
  full_model="${provider_lc}/${model}"

  jq \
    --arg name "$name" \
    --arg baseUrl "$base_url" \
    --arg apiKey "$api_key" \
    --arg fullModel "$full_model" \
    --argjson modelObj "$model_json" \
    '
      .models.providers[$name] = {
        baseUrl: $baseUrl,
        apiKey: $apiKey,
        api: "openai-completions",
        models: [$modelObj]
      }
      | .agents.defaults.models[$fullModel] = {}
    ' "$CONFIG_FILE" > "$tmp"

  mv "$tmp" "$CONFIG_FILE"
  restart_openclaw
  echo "已添加或覆盖供应商：$name"
}

add_model_to_provider() {
  need_cmd jq

  local name="" model="" display_name="" context_window="1048576" max_tokens="128000" reasoning="false"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      --display-name) display_name="$2"; shift 2 ;;
      --context-window) context_window="$2"; shift 2 ;;
      --max-tokens) max_tokens="$2"; shift 2 ;;
      --reasoning) reasoning="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$name" && -n "$model" ]] || {
    echo "add-model 缺少必要参数" >&2
    usage
    exit 1
  }

  if [[ -z "$display_name" ]]; then
    display_name="$name / $model"
  fi

  local exists
  exists="$(jq -r --arg name "$name" '.models.providers[$name] != null' "$CONFIG_FILE")"
  [[ "$exists" == "true" ]] || {
    echo "供应商不存在：$name" >&2
    exit 1
  }

  backup_config

  local tmp model_json
  tmp="$(mktemp)"
  model_json="$(build_model_json "$model" "$display_name" "$context_window" "$max_tokens" "$reasoning")"

  local provider_lc full_model
  provider_lc="$(echo "$name" | tr '[:upper:]' '[:lower:]')"
  full_model="${provider_lc}/${model}"

  jq \
    --arg name "$name" \
    --arg model "$model" \
    --arg fullModel "$full_model" \
    --argjson modelObj "$model_json" \
    '
      .models.providers[$name].models = (
        ((.models.providers[$name].models // []) | map(select(.id != $model))) + [$modelObj]
      )
      | .agents.defaults.models[$fullModel] = {}
    ' "$CONFIG_FILE" > "$tmp"

  mv "$tmp" "$CONFIG_FILE"
  restart_openclaw
  echo "已给供应商 $name 添加或覆盖模型：$model"
}

rename_provider() {
  need_cmd jq

  local old_name="" new_name=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --old-name) old_name="$2"; shift 2 ;;
      --new-name) new_name="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$old_name" && -n "$new_name" ]] || {
    echo "rename-provider 缺少必要参数" >&2
    usage
    exit 1
  }

  local exists_old exists_new
  exists_old="$(jq -r --arg name "$old_name" '.models.providers[$name] != null' "$CONFIG_FILE")"
  exists_new="$(jq -r --arg name "$new_name" '.models.providers[$name] != null' "$CONFIG_FILE")"

  [[ "$exists_old" == "true" ]] || { echo "原供应商不存在：$old_name" >&2; exit 1; }
  [[ "$exists_new" == "false" ]] || { echo "目标供应商已存在：$new_name" >&2; exit 1; }

  backup_config

  local tmp old_lc new_lc
  tmp="$(mktemp)"
  old_lc="$(echo "$old_name" | tr '[:upper:]' '[:lower:]')"
  new_lc="$(echo "$new_name" | tr '[:upper:]' '[:lower:]')"

  jq \
    --arg oldName "$old_name" \
    --arg newName "$new_name" \
    --arg oldLc "$old_lc" \
    --arg newLc "$new_lc" \
    '
      .models.providers[$newName] = .models.providers[$oldName]
      | del(.models.providers[$oldName])
      | .agents.defaults.models = (
          .agents.defaults.models
          | with_entries(if .key | startswith($oldLc + "/") then .key = ((.key | sub("^" + $oldLc + "/"; $newLc + "/"))) else . end)
        )
      | if (.agents.defaults.model.primary | startswith($oldLc + "/")) then
          .agents.defaults.model.primary = (.agents.defaults.model.primary | sub("^" + $oldLc + "/"; $newLc + "/"))
        else . end
      | if .agents.defaults.model.fallbacks then
          .agents.defaults.model.fallbacks = (.agents.defaults.model.fallbacks | map(if startswith($oldLc + "/") then sub("^" + $oldLc + "/"; $newLc + "/") else . end))
        else . end
    ' "$CONFIG_FILE" > "$tmp"

  mv "$tmp" "$CONFIG_FILE"
  restart_openclaw
  echo "已将供应商从 $old_name 重命名为 $new_name"
}

remove_model_from_provider() {
  need_cmd jq

  local name="" model=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$name" && -n "$model" ]] || {
    echo "remove-model 缺少必要参数" >&2
    usage
    exit 1
  }

  backup_config

  local tmp provider_lc full_model
  tmp="$(mktemp)"
  provider_lc="$(echo "$name" | tr '[:upper:]' '[:lower:]')"
  full_model="${provider_lc}/${model}"

  jq \
    --arg name "$name" \
    --arg model "$model" \
    --arg fullModel "$full_model" \
    '
      .models.providers[$name].models = ((.models.providers[$name].models // []) | map(select(.id != $model)))
      | del(.agents.defaults.models[$fullModel])
    ' "$CONFIG_FILE" > "$tmp"

  mv "$tmp" "$CONFIG_FILE"
  restart_openclaw
  echo "已从供应商 $name 删除模型：$model"
}

remove_provider() {
  need_cmd jq

  local name=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$name" ]] || {
    echo "remove 缺少 --name" >&2
    usage
    exit 1
  }

  backup_config

  local tmp
  tmp="$(mktemp)"

  local provider_lc
  provider_lc="$(echo "$name" | tr '[:upper:]' '[:lower:]')"

  jq \
    --arg name "$name" \
    --arg providerLc "$provider_lc" \
    '
      del(.models.providers[$name])
      | .agents.defaults.models = (
          (.agents.defaults.models // {})
          | with_entries(select(.key | startswith($providerLc + "/") | not))
        )
    ' "$CONFIG_FILE" > "$tmp"
  mv "$tmp" "$CONFIG_FILE"
  restart_openclaw
  echo "已删除供应商：$name"
}

test_provider() {
  need_cmd curl
  need_cmd jq

  local base_url="" api_key="" model="" message="请只回复：OK" max_tokens="32" proxy=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --base-url) base_url="$2"; shift 2 ;;
      --api-key) api_key="$2"; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      --message) message="$2"; shift 2 ;;
      --max-tokens) max_tokens="$2"; shift 2 ;;
      --proxy) proxy="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$base_url" && -n "$api_key" && -n "$model" ]] || {
    echo "test 缺少必要参数" >&2
    usage
    exit 1
  }

  local payload curl_args
  payload="$(jq -nc --arg model "$model" --arg msg "$message" --argjson max_tokens "$max_tokens" '{model:$model,messages:[{role:"user",content:$msg}],max_tokens:$max_tokens,temperature:0}')"

  curl_args=(
    -sS
    "$base_url/chat/completions"
    -H "Content-Type: application/json"
    -H "Authorization: Bearer $api_key"
    -d "$payload"
  )

  if [[ -n "$proxy" ]]; then
    curl_args=(--proxy "$proxy" "${curl_args[@]}")
  fi

  curl "${curl_args[@]}"
  echo
}

test_existing_provider() {
  need_cmd jq

  local name="" model="" message="请只回复：OK" max_tokens="32" proxy=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      --message) message="$2"; shift 2 ;;
      --max-tokens) max_tokens="$2"; shift 2 ;;
      --proxy) proxy="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$name" ]] || {
    echo "test-provider 缺少 --name" >&2
    usage
    exit 1
  }

  local base_url api_key config_model
  base_url="$(jq -r --arg name "$name" '.models.providers[$name].baseUrl // empty' "$CONFIG_FILE")"
  api_key="$(jq -r --arg name "$name" '.models.providers[$name].apiKey // empty' "$CONFIG_FILE")"
  config_model="$(jq -r --arg name "$name" '.models.providers[$name].models[0].id // empty' "$CONFIG_FILE")"

  [[ -n "$base_url" && -n "$api_key" ]] || {
    echo "未找到供应商: $name" >&2
    exit 1
  }

  if [[ -z "$model" ]]; then
    model="$config_model"
  fi

  test_provider --base-url "$base_url" --api-key "$api_key" --model "$model" --message "$message" --max-tokens "$max_tokens" ${proxy:+--proxy "$proxy"}
}

set_default_model() {
  need_cmd jq

  local provider="" model=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --provider) provider="$2"; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$provider" && -n "$model" ]] || {
    echo "set-default 缺少必要参数" >&2
    usage
    exit 1
  }

  local provider_lc full_model tmp
  provider_lc="$(echo "$provider" | tr '[:upper:]' '[:lower:]')"
  full_model="${provider_lc}/${model}"

  backup_config
  tmp="$(mktemp)"

  jq \
    --arg fullModel "$full_model" \
    '.agents.defaults.models[$fullModel] = {} | .agents.defaults.model.primary = $fullModel' \
    "$CONFIG_FILE" > "$tmp"

  mv "$tmp" "$CONFIG_FILE"
  restart_openclaw
  echo "已设置默认模型：$full_model"
}

toggle_proxy() {
  local mode="" proxy_url=""
  local dropin_dir service_file
  dropin_dir="$HOME/.config/systemd/user/${SERVICE_NAME}.service.d"
  service_file="$dropin_dir/proxy.conf"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --set) mode="set"; proxy_url="$2"; shift 2 ;;
      --unset) mode="unset"; shift ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$mode" ]] || {
    echo "toggle-proxy 需要 --set 或 --unset" >&2
    usage
    exit 1
  }

  mkdir -p "$dropin_dir"

  if [[ "$mode" == "set" ]]; then
    [[ -n "$proxy_url" ]] || { echo "--set 需要 PROXY_URL" >&2; exit 1; }
    cat > "$service_file" <<EOF
[Service]
Environment="HTTP_PROXY=${proxy_url}"
Environment="HTTPS_PROXY=${proxy_url}"
Environment="ALL_PROXY=${proxy_url}"
EOF
    echo "已写入代理配置：$proxy_url"
  else
    rm -f "$service_file"
    echo "已删除代理配置"
  fi

  restart_openclaw
}

list_backups() {
  mkdir -p "$BACKUP_DIR"
  local files=()
  mapfile -t files < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'openclaw.json.*.bak' | sort -r)

  if [[ ${#files[@]} -eq 0 ]]; then
    echo "暂无配置备份。"
    return 0
  fi

  local i=1
  echo "配置备份列表："
  for file in "${files[@]}"; do
    printf '  %d) %s\n' "$i" "$file"
    i=$((i + 1))
  done
}

restore_backup_file() {
  local backup_file=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file) backup_file="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$backup_file" ]] || {
    echo "restore 缺少 --file" >&2
    usage
    exit 1
  }
  [[ -f "$backup_file" ]] || {
    echo "备份文件不存在：$backup_file" >&2
    exit 1
  }

  cp "$backup_file" "$CONFIG_FILE"
  restart_openclaw
  echo "已恢复配置备份：$backup_file"
}

restore_last_backup() {
  mkdir -p "$BACKUP_DIR"
  local last_file
  last_file="$(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'openclaw.json.*.bak' | sort -r | head -n 1)"

  [[ -n "$last_file" ]] || {
    echo "暂无可恢复的备份。" >&2
    exit 1
  }

  restore_backup_file --file "$last_file"
}

export_provider() {
  need_cmd jq

  local name="" output_file=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      --file) output_file="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$name" && -n "$output_file" ]] || {
    echo "export-provider 缺少必要参数" >&2
    usage
    exit 1
  }

  local exists
  exists="$(jq -r --arg name "$name" '.models.providers[$name] != null' "$CONFIG_FILE")"
  [[ "$exists" == "true" ]] || {
    echo "供应商不存在：$name" >&2
    exit 1
  }

  mkdir -p "$(dirname "$output_file")"

  jq \
    --arg name "$name" \
    '{name: $name, provider: .models.providers[$name]}' \
    "$CONFIG_FILE" > "$output_file"

  echo "已导出供应商到：$output_file"
}

import_provider() {
  need_cmd jq

  local input_file=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file) input_file="$2"; shift 2 ;;
      *) echo "未知参数: $1" >&2; exit 1 ;;
    esac
  done

  [[ -n "$input_file" ]] || {
    echo "import-provider 缺少 --file" >&2
    usage
    exit 1
  }
  [[ -f "$input_file" ]] || {
    echo "导入文件不存在：$input_file" >&2
    exit 1
  }

  local provider_name
  provider_name="$(jq -r '.name // empty' "$input_file")"
  [[ -n "$provider_name" ]] || {
    echo "导入文件格式不正确：缺少 name 字段" >&2
    exit 1
  }

  backup_config

  local tmp
  tmp="$(mktemp)"

  jq \
    --slurpfile importFile "$input_file" \
    '.models.providers[$importFile[0].name] = $importFile[0].provider' \
    "$CONFIG_FILE" > "$tmp"

  mv "$tmp" "$CONFIG_FILE"
  restart_openclaw
  echo "已导入供应商：$provider_name"
}

health_check() {
  need_cmd jq

  echo "========== OpenClaw 本地健康检查 =========="
  echo "配置文件：$CONFIG_FILE"
  if [[ -f "$CONFIG_FILE" ]]; then
    echo "配置文件状态：存在"
  else
    echo "配置文件状态：不存在"
    return 1
  fi

  local provider_count default_model proxy_file proxy_status
  provider_count="$(jq '.models.providers | length' "$CONFIG_FILE")"
  default_model="$(jq -r '.agents.defaults.model.primary // "未设置"' "$CONFIG_FILE")"
  proxy_file="$HOME/.config/systemd/user/${SERVICE_NAME}.service.d/proxy.conf"

  echo "供应商数量：$provider_count"
  echo "当前默认模型：$default_model"

  if [[ -f "$proxy_file" ]]; then
    proxy_status="已开启"
    echo "代理状态：$proxy_status"
    echo "代理配置文件：$proxy_file"
    sed 's/^/  /' "$proxy_file"
  else
    proxy_status="未开启"
    echo "代理状态：$proxy_status"
  fi

  echo "服务状态："
  if command -v systemctl >/dev/null 2>&1; then
    systemctl --user is-active "$SERVICE_NAME" >/dev/null 2>&1 && echo "  ${SERVICE_NAME}: 运行中" || echo "  ${SERVICE_NAME}: 未运行"
    systemctl --user is-enabled "$SERVICE_NAME" >/dev/null 2>&1 && echo "  ${SERVICE_NAME}: 已启用" || echo "  ${SERVICE_NAME}: 未启用"
  else
    echo "  systemctl 不可用，无法检查服务状态"
  fi

  echo "供应商列表："
  list_providers || true
  echo "=========================================="
}

pick_backup_file() {
  local var_name="$1"
  local files=() choice selected
  mapfile -t files < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'openclaw.json.*.bak' | sort -r)

  if [[ ${#files[@]} -eq 0 ]]; then
    echo "暂无配置备份。" >&2
    return 1
  fi

  echo "请选择备份文件："
  local index
  for index in "${!files[@]}"; do
    printf '  %d) %s\n' "$((index + 1))" "${files[$index]}"
  done

  read -r -p "请输入编号: " choice
  if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#files[@]} )); then
    selected="${files[$((choice - 1))]}"
  else
    echo "无效选择。" >&2
    return 1
  fi

  printf -v "$var_name" '%s' "$selected"
}

main() {
  [[ -f "$CONFIG_FILE" ]] || { echo "配置文件不存在: $CONFIG_FILE" >&2; exit 1; }

  local cmd="${1:-menu}"
  if [[ $# -gt 0 ]]; then
    shift || true
  fi

  case "$cmd" in
    menu) interactive_menu ;;
    list) list_providers ;;
    show) show_provider "$@" ;;
    show-default) show_default_model ;;
    add) add_provider "$@" ;;
    add-model) add_model_to_provider "$@" ;;
    rename-provider) rename_provider "$@" ;;
    remove-model) remove_model_from_provider "$@" ;;
    remove) remove_provider "$@" ;;
    test) test_provider "$@" ;;
    test-provider) test_existing_provider "$@" ;;
    set-default) set_default_model "$@" ;;
    toggle-proxy) toggle_proxy "$@" ;;
    backups) list_backups ;;
    restore-last) restore_last_backup ;;
    restore) restore_backup_file "$@" ;;
    export-provider) export_provider "$@" ;;
    import-provider) import_provider "$@" ;;
    health-check) health_check ;;
    -h|--help|help) usage ;;
    *) echo "未知命令: $cmd" >&2; usage; exit 1 ;;
  esac
}

main "$@"
