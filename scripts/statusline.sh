#!/bin/bash
# Fast (<75ms) TrueColor statusLine renderer for Antigravity CLI (`agy`).
# Design incorporates Lumidarin/agy-capsule visual hierarchy & live telemetry:
#   - Styles: capsule (subtle dark glass pill) | powerline (Material 800 solid) | pill (accent bar) | minimal (plain)
#   - Indicators: ring (○◔◑◕●) | bar (6-cell ■□)
#   - Color modes: row (uniform accent/color per row) | semantic (status/threshold colored)
#   - Live telemetry from active transcript.jsonl tail (<2ms): Prompt Cache hit + 3m/4m TTL + live Token speed (t/s)

[ "${FAIZ_STATUSLINE_SILENT:-0}" = "1" ] && exit 0

CACHE_DIR="$HOME/.agents/cache"
USAGE_CACHE="$CACHE_DIR/usage_snapshot.json"
CLOUD_CACHE="$CACHE_DIR/cloud_snapshot.json"
SPEED_CACHE=""
CONFIG_FILE="${FAIZ_STATUSLINE_CONFIG:-$HOME/.agents/statusline_config.json}"
DASH_BIN="${FAIZ_DASH_BIN:-$HOME/.local/bin/faiz-dash}"
JQ_BIN="/usr/bin/jq"
[ -x "$JQ_BIN" ] || JQ_BIN="$(command -v jq 2>/dev/null || true)"
if [ -z "$JQ_BIN" ] || [ ! -x "$JQ_BIN" ]; then
    for _jq_cand in /opt/homebrew/bin/jq /usr/local/bin/jq; do
        if [ -x "$_jq_cand" ]; then
            JQ_BIN="$_jq_cand"
            break
        fi
    done
fi
[ -n "$JQ_BIN" ] && [ -x "$JQ_BIN" ] || exit 0

case "${OSTYPE:-}" in
    darwin*)
        _file_mtime() {
            local f="$1"
            [ -e "$f" ] || { echo 0; return; }
            stat -f %m "$f" 2>/dev/null || stat -c %Y "$f" 2>/dev/null || echo 0
        }
        ;;
    *)
        _file_mtime() {
            local f="$1"
            [ -e "$f" ] || { echo 0; return; }
            stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0
        }
        ;;
esac

_sniff_term_width() {
    if [ -n "${FAIZ_TERM_WIDTH:-}" ] && [ "${FAIZ_TERM_WIDTH}" -gt 0 ] 2>/dev/null; then
        term_cols="$FAIZ_TERM_WIDTH"
        return
    fi
    if [[ "$stdin_payload" =~ \"terminal_width\"[[:space:]]*:[[:space:]]*([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -gt 0 ] 2>/dev/null; then
        term_cols="${BASH_REMATCH[1]}"
        return
    fi
    if [ -n "${COLUMNS:-}" ] && [ "${COLUMNS}" -gt 0 ] 2>/dev/null; then
        term_cols="$COLUMNS"
        return
    fi
    local rex_blk="${REX_BLOCK_ID:-${REX_BLOCK:-}}"
    if [ -n "$rex_blk" ] && command -v rex >/dev/null 2>&1; then
        local r_cols
        r_cols=$(rex --timeout 1s do -b "$rex_blk" com.superlogical.terminal.size 2>/dev/null | "$JQ_BIN" -r '.columns // empty' 2>/dev/null || true)
        if [ -n "$r_cols" ] && [ "$r_cols" -gt 0 ] 2>/dev/null; then
            term_cols="$r_cols"
            return
        fi
    fi
    if [ -r /dev/tty ]; then
        local tty_sz tty_cols
        tty_sz=$(stty size </dev/tty 2>/dev/null || true)
        tty_cols="${tty_sz##* }"
        if [ -n "$tty_cols" ] && [ "$tty_cols" -gt 0 ] 2>/dev/null && [ "$tty_sz" != "24 80" ]; then
            term_cols="$tty_cols"
            return
        fi
    fi
    term_cols=90
}

_detect_truecolor() {
    local ct="${COLORTERM:-}"
    local tm="${TERM:-}"
    local tp="${TERM_PROGRAM:-}"
    case "$ct" in
        *truecolor*|*24bit*) has_tc="true"; return ;;
    esac
    case "$tm" in
        *kitty*|*ghostty*|*direct*) has_tc="true"; return ;;
    esac
    case "$tp" in
        rex|ghostty|iTerm.app|WezTerm|kitty) has_tc="true"; return ;;
        Apple_Terminal) has_tc="false"; return ;;
    esac
    case "$tm" in
        *256color*) has_tc="true"; return ;;
    esac
    has_tc="false"
}

stdin_payload="{}"
if [ ! -t 0 ]; then
    IFS= read -r -d '' stdin_raw || true
    [ -n "$stdin_raw" ] && stdin_payload="$stdin_raw"
fi

_sniff_term_width
_detect_truecolor

# Resolve live transcript tail (FAIZ_TRANSCRIPT_PATH -> corrected stdin path -> conversation_id/session_id -> guarded fallback)
t_path="${FAIZ_TRANSCRIPT_PATH:-}"
if [ -z "$t_path" ] && [ -z "${FAIZ_TRANSCRIPT_PATH+x}" ]; then
    has_session_ref=0
    if [[ "$stdin_payload" =~ \"transcript_path\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
        t_in="${BASH_REMATCH[1]}"
        [[ "$t_in" =~ /brain/[^/.][^/]*/ ]] && has_session_ref=1
        if [ -s "$t_in" ]; then
            t_path="$t_in"
        else
            t_fix="${t_in/\/.gemini\/antigravity\//\/.gemini\/antigravity-cli\/}"
            [ -s "$t_fix" ] && t_path="$t_fix"
        fi
    fi
    if [ -z "$t_path" ] && [[ "$stdin_payload" =~ \"(conversation_id|session_id)\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
        t_cid="${BASH_REMATCH[2]}"
        if [ -n "$t_cid" ]; then
            has_session_ref=1
            t_cand="$HOME/.gemini/antigravity-cli/brain/$t_cid/.system_generated/logs/transcript.jsonl"
            [ -s "$t_cand" ] && t_path="$t_cand"
        fi
    fi
    if [ -z "$t_path" ] && [ "$has_session_ref" -eq 0 ] && [ -d "$HOME/.gemini/antigravity-cli/brain" ]; then
        allow_latest_fb=0
        if [[ "$stdin_payload" =~ \"total_input_tokens\"[[:space:]]*:[[:space:]]*([1-9][0-9]*) ]]; then
            allow_latest_fb=1
        elif ! [[ "$stdin_payload" =~ \"total_input_tokens\"[[:space:]]*:[[:space:]]*0(\.0+)?([^0-9]|$) ]] \
            && [[ "$stdin_payload" =~ \"used_percentage\"[[:space:]]*:[[:space:]]*([1-9][0-9]*(\.[0-9]+)?) ]]; then
            allow_latest_fb=1
        fi
        if [ "$allow_latest_fb" -eq 1 ]; then
            t_latest=$(ls -1t "$HOME"/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl 2>/dev/null | head -n 1 || true)
            [ -n "$t_latest" ] && [ -s "$t_latest" ] && t_path="$t_latest"
        fi
    fi
fi

t_key=""
BURN_CACHE=""
if [ -n "$t_path" ]; then
    if [[ "$t_path" =~ /brain/([^/.][^/]*)/ ]]; then
        t_key="${BASH_REMATCH[1]//[^a-zA-Z0-9._-]/_}"
    elif [ "${#t_path}" -le 180 ]; then
        t_key="${t_path//[^a-zA-Z0-9._-]/_}"
    else
        read -r _ck1 _ck2 _ <<< "$(printf '%s' "$t_path" | cksum)"
        t_key="${_ck1}_${_ck2}"
    fi
    SPEED_CACHE="$CACHE_DIR/.speed_${t_key}.json"
    BURN_CACHE="$CACHE_DIR/.session_burn_${t_key}"
fi

# Single stat pass across cache, transcript & bg stamps
now_ts=$(date +%s 2>/dev/null || echo 0)
u_mt=0; c_mt=0; t_mtime=0; t_sz=0; s_mtime=0; p_mt=0; l_mt=0; c_st_mt=0
pty_stamp="$CACHE_DIR/.bg_pty_ts"
local_stamp="$CACHE_DIR/.bg_local_ts"
cloud_stamp="$CACHE_DIR/.bg_cloud_ts"
backoff_file="$CACHE_DIR/cloud_backoff.json"
stat_files=()
[ -s "$USAGE_CACHE" ] && stat_files+=("$USAGE_CACHE")
[ -s "$CLOUD_CACHE" ] && stat_files+=("$CLOUD_CACHE")
[ -n "$t_path" ] && [ -s "$t_path" ] && stat_files+=("$t_path")
if [ "${FAIZ_STATUSLINE_NO_BG:-0}" != "1" ]; then
    [ -n "$SPEED_CACHE" ] && [ -s "$SPEED_CACHE" ] && stat_files+=("$SPEED_CACHE")
    [ -e "$pty_stamp" ] && stat_files+=("$pty_stamp")
    [ -e "$local_stamp" ] && stat_files+=("$local_stamp")
    [ -e "$cloud_stamp" ] && stat_files+=("$cloud_stamp")
fi
if [ "${#stat_files[@]}" -gt 0 ]; then
    case "${OSTYPE:-}" in
        darwin*)
            stat_out=$(stat -f $'%m\t%z\t%N' "${stat_files[@]}" 2>/dev/null || stat -c $'%Y\t%s\t%n' "${stat_files[@]}" 2>/dev/null || true)
            ;;
        *)
            stat_out=$(stat -c $'%Y\t%s\t%n' "${stat_files[@]}" 2>/dev/null || stat -f $'%m\t%z\t%N' "${stat_files[@]}" 2>/dev/null || true)
            ;;
    esac
    while IFS=$'\t' read -r sm sz sn; do
        [ -n "$sn" ] || continue
        [[ "$sm" =~ ^[0-9]+$ ]] || continue
        case "$sn" in
            "$USAGE_CACHE") u_mt="$sm" ;;
            "$CLOUD_CACHE") c_mt="$sm" ;;
            "$SPEED_CACHE") s_mtime="$sm" ;;
            "$pty_stamp") p_mt="$sm" ;;
            "$local_stamp") l_mt="$sm" ;;
            "$cloud_stamp") c_st_mt="$sm" ;;
            *)
                if [ -n "$t_path" ] && [ "$sn" = "$t_path" ]; then
                    t_mtime="$sm"
                    [[ "$sz" =~ ^[0-9]+$ ]] && t_sz="$sz"
                fi
                ;;
        esac
    done <<< "$stat_out"
fi

# Self-sync ch_map channel watermark if hooks missed or file grew
if [ -n "$t_key" ] && [ "$t_sz" -gt 0 ] 2>/dev/null; then
    _cur_ch="sub"
    [ "${AGY_ADC_AUTH:-0}" = "1" ] && _cur_ch="gcp"
    _ch_dir="$CACHE_DIR/ch_map"
    _ch_log="${_ch_dir}/${t_key}.log"
    _last_ch_off=-1
    _last_ch_nm=""
    if [ -s "$_ch_log" ]; then
        _last_ch_line=""
        while IFS= read -r _cl; do
            [ -n "$_cl" ] && _last_ch_line="$_cl"
        done < "$_ch_log"
        IFS=$'\t' read -r _last_ch_off _ _last_ch_nm <<< "$_last_ch_line"
    fi
    if [ "$_last_ch_nm" != "$_cur_ch" ] || ! [[ "${_last_ch_off:-}" =~ ^[0-9]+$ ]] || [ "$t_sz" -gt "$_last_ch_off" ]; then
        mkdir -p "$_ch_dir" 2>/dev/null || true
        printf '%s\t%s\t%s\n' "$t_sz" "$now_ts" "$_cur_ch" >> "$_ch_log" 2>/dev/null || true
    fi
fi

# In GCP mode, sync current active session's 90s gcp_win/<cid>.tsv (if stale) and aggregate all active sessions
gcp_win_tpm=0; gcp_win_rpm=0; gcp_win_cids=0
if [ "${AGY_ADC_AUTH:-0}" = "1" ]; then
    _gcp_win_dir="$CACHE_DIR/gcp_win"
    if [ -n "$t_key" ] && [ -n "$t_path" ] && [ -s "$t_path" ] && [ "$t_mtime" -ge "$((now_ts - 90))" ] 2>/dev/null; then
        _tsv_file="${_gcp_win_dir}/${t_key}.tsv"
        _tsv_hdr=""
        [ -f "$_tsv_file" ] && IFS= read -r _tsv_hdr < "$_tsv_file" 2>/dev/null || true
        _tsv_sz="${_tsv_hdr#\# sz=}"
        if [ ! -f "$_tsv_file" ] || [ "$_tsv_sz" != "$t_sz" ]; then
            mkdir -p "$_gcp_win_dir" 2>/dev/null || true
            _tsv_cut=$((now_ts - 90))
            if [ "$t_sz" -gt 0 ] 2>/dev/null && [ "$t_sz" -le 32768 ] 2>/dev/null; then
                _tsv_rows=$("$JQ_BIN" -Rrn --argjson cut "$_tsv_cut" '
                  def iso_ep:
                    if type != "string" then null
                    else
                      (try capture("^(?<base>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.[0-9]+)?(?<tz>Z|[+-][0-9]{2}:[0-9]{2})?$") catch null) as $m |
                      if $m == null then null
                      else
                        (($m.base + "Z") | fromdateiso8601? // null) as $b |
                        if $b == null then null
                        elif ($m.tz == null or $m.tz == "" or $m.tz == "Z") then $b
                        else
                          ($m.tz[0:1]) as $s |
                          ((($m.tz[1:2] | tonumber) * 10) + ($m.tz[2:3] | tonumber)) as $h |
                          ((($m.tz[4:5] | tonumber) * 10) + ($m.tz[5:6] | tonumber)) as $mi |
                          (($h * 3600) + ($mi * 60)) as $o |
                          if $s == "+" then ($b - $o) else ($b + $o) end
                        end
                      end
                    end;
                  [ inputs | select(length > 0) | try fromjson catch empty |
                    select(type == "object" and .type == "PLANNER_RESPONSE") |
                    (.created_at | iso_ep) as $ts |
                    select($ts != null and $ts >= $cut) |
                    {idx: (.step_index // null), ts: $ts, g: ((.input_tokens // 0) + (.cache_read_tokens // 0) + (.output_tokens // 0))}
                  ] |
                  reduce .[] as $r ({seen:{}, items:[]};
                    if $r.idx != null then
                      ($r.idx | tostring) as $k |
                      if .seen[$k] != null then .items[.seen[$k]] = $r
                      else .seen[$k] = (.items | length) | .items += [$r] end
                    else .items += [$r] end
                  ) |
                  .items[] | "\(.idx // "")\t\(.ts)\t\(.g)"
                ' < "$t_path" 2>/dev/null || true)
            else
                _tsv_rows=$(tail -n 120 "$t_path" 2>/dev/null | tail -c 131072 | "$JQ_BIN" -Rrn --argjson cut "$_tsv_cut" '
                  def iso_ep:
                    if type != "string" then null
                    else
                      (try capture("^(?<base>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.[0-9]+)?(?<tz>Z|[+-][0-9]{2}:[0-9]{2})?$") catch null) as $m |
                      if $m == null then null
                      else
                        (($m.base + "Z") | fromdateiso8601? // null) as $b |
                        if $b == null then null
                        elif ($m.tz == null or $m.tz == "" or $m.tz == "Z") then $b
                        else
                          ($m.tz[0:1]) as $s |
                          ((($m.tz[1:2] | tonumber) * 10) + ($m.tz[2:3] | tonumber)) as $h |
                          ((($m.tz[4:5] | tonumber) * 10) + ($m.tz[5:6] | tonumber)) as $mi |
                          (($h * 3600) + ($mi * 60)) as $o |
                          if $s == "+" then ($b - $o) else ($b + $o) end
                        end
                      end
                    end;
                  [ inputs | select(length > 0) | try fromjson catch empty |
                    select(type == "object" and .type == "PLANNER_RESPONSE") |
                    (.created_at | iso_ep) as $ts |
                    select($ts != null and $ts >= $cut) |
                    {idx: (.step_index // null), ts: $ts, g: ((.input_tokens // 0) + (.cache_read_tokens // 0) + (.output_tokens // 0))}
                  ] |
                  reduce .[] as $r ({seen:{}, items:[]};
                    if $r.idx != null then
                      ($r.idx | tostring) as $k |
                      if .seen[$k] != null then .items[.seen[$k]] = $r
                      else .seen[$k] = (.items | length) | .items += [$r] end
                    else .items += [$r] end
                  ) |
                  .items[] | "\(.idx // "")\t\(.ts)\t\(.g)"
                ' 2>/dev/null || true)
            fi
            {
                printf '# sz=%s\n' "$t_sz"
                [ -n "$_tsv_rows" ] && printf '%s\n' "$_tsv_rows"
            } > "${_tsv_file}.tmp.$$" 2>/dev/null && mv -f "${_tsv_file}.tmp.$$" "$_tsv_file" 2>/dev/null || true
        fi
    fi
    if [ -d "$_gcp_win_dir" ]; then
        _has_tsv=0
        for _tf in "$_gcp_win_dir"/*.tsv; do
            if [ -e "$_tf" ]; then
                _has_tsv=1
                break
            fi
        done
        if [ "$_has_tsv" -eq 1 ]; then
            _awk_res=$(/usr/bin/awk -F'\t' -v cut="$((now_ts - 60))" -v ceil="$((now_ts + 10))" '
              /^#/ || NF < 3 { next }
              {
                ts = $2 + 0; tok = $3 + 0;
                if (ts >= cut && ts <= ceil) {
                  tpm += tok;
                  rpm += 1;
                  cids[FILENAME] = 1;
                }
              }
              END {
                ac = 0;
                for (k in cids) ac++;
                printf "%d\t%d\t%d\n", tpm, rpm, ac;
              }
            ' "$_gcp_win_dir"/*.tsv 2>/dev/null || true)
            IFS=$'\t' read -r _wt _wr _wc <<< "$_awk_res"
            [[ "${_wt:-}" =~ ^[0-9]+$ ]] && gcp_win_tpm="$_wt"
            [[ "${_wr:-}" =~ ^[0-9]+$ ]] && gcp_win_rpm="$_wr"
            [[ "${_wc:-}" =~ ^[0-9]+$ ]] && gcp_win_cids="$_wc"
        fi
    fi
fi

if [ -n "$t_path" ] && [ -s "$t_path" ] && [ "${FAIZ_STATUSLINE_NO_BG:-0}" != "1" ] && [ "$t_mtime" -gt "$s_mtime" ]; then
    (
        latest_done=$(tail -n 1 "$t_path" 2>/dev/null | "$JQ_BIN" -c --argjson tmt "$t_mtime" --arg tp "$t_path" '
          def iso_epoch:
            if type != "string" then null
            else
              (try capture("^(?<base>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.[0-9]+)?(?<tz>Z|[+-][0-9]{2}:[0-9]{2})?$") catch null) as $m |
              if $m == null then null
              else
                (($m.base + "Z") | fromdateiso8601? // null) as $base_ep |
                if $base_ep == null then null
                elif ($m.tz == null or $m.tz == "" or $m.tz == "Z") then $base_ep
                else
                  ($m.tz[0:1]) as $sgn |
                  ((($m.tz[1:2] | tonumber) * 10) + ($m.tz[2:3] | tonumber)) as $hh |
                  ((($m.tz[4:5] | tonumber) * 10) + ($m.tz[5:6] | tonumber)) as $mm |
                  (($hh * 3600) + ($mm * 60)) as $off |
                  if $sgn == "+" then ($base_ep - $off) else ($base_ep + $off) end
                end
              end
            end;
          select(.type == "PLANNER_RESPONSE" and .status == "DONE" and (.output_tokens // 0) > 0) |
          (.created_at | iso_epoch) as $ts |
          select($ts != null) | ($tmt - $ts) as $dt |
          select($dt >= 1 and $dt <= 180) |
          {t_path: $tp, step_index: (.step_index // 0), tps: ((.output_tokens / $dt) | round)}
        ' 2>/dev/null || true)
        if [ -n "$latest_done" ]; then
            mkdir -p "$CACHE_DIR" 2>/dev/null || true
            printf '%s\n' "$latest_done" > "$SPEED_CACHE.tmp.$$" 2>/dev/null && mv -f "$SPEED_CACHE.tmp.$$" "$SPEED_CACHE" 2>/dev/null || true
        fi
    ) </dev/null >/dev/null 2>&1 &
fi

cfg_raw=""
[ -s "$CONFIG_FILE" ] && cfg_raw=$(< "$CONFIG_FILE")

# Debounced non-blocking background refresh (never blocks jq rendering)
if [ "${FAIZ_STATUSLINE_NO_BG:-0}" != "1" ] && [ -x "$DASH_BIN" ]; then
    p_last=$([ "$p_mt" -gt 0 ] && echo $((now_ts - p_mt)) || echo 999999)
    l_last=$([ "$l_mt" -gt 0 ] && echo $((now_ts - l_mt)) || echo 999999)
    u_age=$([ "$u_mt" -gt 0 ] && echo $((now_ts - u_mt)) || echo 999999)
    c_age=$([ "$c_mt" -gt 0 ] && echo $((now_ts - c_mt)) || echo 999999)
    c_last=$([ "$c_st_mt" -gt 0 ] && echo $((now_ts - c_st_mt)) || echo 999999)
    need_pty=0
    need_local=0
    need_cloud=0
    has_stdin_quota=0
    if [ "${AGY_ADC_AUTH:-0}" = "1" ]; then
        local_cooldown=60
        if [ "$t_mtime" -gt 0 ] && [ $((now_ts - t_mtime)) -lt 120 ]; then
            local_cooldown=20
        fi
        if [ "$u_mt" -eq 0 ] || { [ "$u_age" -gt "$local_cooldown" ] && [ "$l_last" -gt "$local_cooldown" ]; }; then
            need_local=1
        fi
    else
        if [[ "$stdin_payload" == *'"quota"'* ]] && [[ "$stdin_payload" =~ \"quota\"[[:space:]]*:[[:space:]]*\{ ]] && [[ "$stdin_payload" =~ \"remaining_fraction\"[[:space:]]*: ]]; then
            has_stdin_quota=1
        fi
        if [ "$has_stdin_quota" -eq 1 ]; then
            pty_cooldown=600
            if [ "$p_last" -gt "$pty_cooldown" ]; then
                need_pty=1
            fi
        else
            pty_cooldown=180
            if [ "$t_mtime" -gt 0 ] && [ $((now_ts - t_mtime)) -lt 120 ]; then
                pty_cooldown=20
            fi
            if [ "$u_mt" -eq 0 ] || [ "$p_last" -gt "$pty_cooldown" ]; then
                need_pty=1
            fi
        fi
    fi
    cloud_cooldown=300
    if [ -s "$CLOUD_CACHE" ]; then
        c_raw=$(< "$CLOUD_CACHE")
        _re_gce='"gce_running_count"[[:space:]]*:[[:space:]]*[1-9]'
        _re_clb='"colab_state"[[:space:]]*:[[:space:]]*"ONLINE"'
        _re_mt='"mailbox_tasks_count"[[:space:]]*:[[:space:]]*[1-9]'
        _re_deg='"colab_state"[[:space:]]*:[[:space:]]*"DEGRADED"'
        _re_rl='"cloud_error_kind"[[:space:]]*:[[:space:]]*"rate_limit"'
        if [[ "$c_raw" =~ $_re_gce ]] || [[ "$c_raw" =~ $_re_clb ]] || [[ "$c_raw" =~ $_re_mt ]]; then
            cloud_cooldown=30
        elif [[ "$c_raw" =~ $_re_deg ]] && ! [[ "$c_raw" =~ $_re_rl ]]; then
            cloud_cooldown=90
        fi
    else
        cloud_cooldown=30
    fi
    [ "$c_age" -gt "$cloud_cooldown" ] && [ "$c_last" -gt "$cloud_cooldown" ] && need_cloud=1
    if [ "$need_cloud" -eq 1 ] && [ "${FAIZ_ENABLE_CLOUD:-0}" != "1" ] && [ -n "$cfg_raw" ]; then
        if [[ "$cfg_raw" =~ \"colab\"[[:space:]]*:[[:space:]]*false ]] \
            && [[ "$cfg_raw" =~ \"gce\"[[:space:]]*:[[:space:]]*false ]] \
            && [[ "$cfg_raw" =~ \"mailbox\"[[:space:]]*:[[:space:]]*false ]]; then
            need_cloud=0
        fi
    fi
    _has_gcp_adc=0
    if [ "${AGY_ADC_AUTH:-0}" = "1" ] \
        || [ -s "${GOOGLE_APPLICATION_CREDENTIALS:-$HOME/.config/gcloud/application_default_credentials.json}" ]; then
        _has_gcp_adc=1
    fi
    if [ "$need_cloud" -eq 1 ] \
        && [ "$_has_gcp_adc" -eq 0 ] \
        && [ ! -d "$HOME/.config/colab-cli" ] \
        && [ ! -e "$HOME/.gemini/antigravity-cli/bin/gdrive" ] \
        && [ ! -s "${RCLONE_CONFIG:-$HOME/.config/rclone/rclone.conf}" ] \
        && [ "${FAIZ_ENABLE_CLOUD:-0}" != "1" ]; then
        need_cloud=0
    fi
    if [ "$need_cloud" -eq 1 ] && [ "$_has_gcp_adc" -eq 0 ] && [ ! -d "$HOME/.config/colab-cli" ] && [ -s "$backoff_file" ]; then
        b_raw=$(< "$backoff_file")
        if [[ "$b_raw" =~ \"next_allowed_epoch\"[[:space:]]*:[[:space:]]*([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -gt "$now_ts" ] 2>/dev/null; then
            need_cloud=0
        fi
    fi

    if [ "$need_pty" -eq 1 ] || [ "$need_local" -eq 1 ] || [ "$need_cloud" -eq 1 ]; then
        mkdir -p "$CACHE_DIR" 2>/dev/null || true
        lock_d="$CACHE_DIR/bg_refresh.lock.d"
        if [ -d "$lock_d" ]; then
            lk_mt=$(_file_mtime "$lock_d")
            [ "$lk_mt" -gt 0 ] && [ $((now_ts - lk_mt)) -gt 45 ] && rmdir "$lock_d" 2>/dev/null || true
        fi
        if mkdir "$lock_d" 2>/dev/null; then
            if [ "${AGY_ADC_AUTH:-0}" = "1" ]; then
                if [ "$need_cloud" -eq 1 ]; then
                    touch "$cloud_stamp" "$local_stamp" 2>/dev/null || true
                    ( FAIZ_NO_DASH=1 "$DASH_BIN" --once-json --no-pty >/dev/null 2>&1; rmdir "$lock_d" 2>/dev/null || true ) </dev/null >/dev/null 2>&1 &
                elif [ "$need_local" -eq 1 ]; then
                    touch "$local_stamp" 2>/dev/null || true
                    ( FAIZ_NO_DASH=1 "$DASH_BIN" --once-json --quota-only --no-pty >/dev/null 2>&1; rmdir "$lock_d" 2>/dev/null || true ) </dev/null >/dev/null 2>&1 &
                else
                    rmdir "$lock_d" 2>/dev/null || true
                fi
            elif [ "$need_pty" -eq 1 ] && [ "$need_cloud" -eq 1 ]; then
                touch "$pty_stamp" "$cloud_stamp" 2>/dev/null || true
                ( FAIZ_NO_DASH=1 "$DASH_BIN" --once-json >/dev/null 2>&1; rmdir "$lock_d" 2>/dev/null || true ) </dev/null >/dev/null 2>&1 &
            elif [ "$need_pty" -eq 1 ]; then
                touch "$pty_stamp" 2>/dev/null || true
                ( FAIZ_NO_DASH=1 "$DASH_BIN" --once-json --quota-only >/dev/null 2>&1; rmdir "$lock_d" 2>/dev/null || true ) </dev/null >/dev/null 2>&1 &
            elif [ "$need_cloud" -eq 1 ]; then
                touch "$cloud_stamp" 2>/dev/null || true
                ( FAIZ_NO_DASH=1 "$DASH_BIN" --once-json --no-pty >/dev/null 2>&1; rmdir "$lock_d" 2>/dev/null || true ) </dev/null >/dev/null 2>&1 &
            else
                rmdir "$lock_d" 2>/dev/null || true
            fi
        fi
    fi
fi

# Incremental single-session total tokens (input + output) from active transcript.jsonl
sess_tok="null"
if [ -n "$t_path" ] && [ -s "$t_path" ] && [ "$t_sz" -gt 0 ] 2>/dev/null; then
    sb_path=""; sb_off=0; sb_tok=0
    if [ -s "$BURN_CACHE" ]; then
        IFS=$'\t' read -r sb_path sb_off sb_tok < "$BURN_CACHE" 2>/dev/null || true
    fi
    if [ "$sb_path" != "$t_path" ] || [ "$t_sz" -lt "${sb_off:-0}" ] 2>/dev/null; then
        sb_off=0
        sb_tok=0
    fi
    sb_off="${sb_off:-0}"
    sb_tok="${sb_tok:-0}"
    if [ "$t_sz" -gt "$sb_off" ]; then
        delta_res=$(tail -c +"$((sb_off + 1))" "$t_path" 2>/dev/null | head -c "$((t_sz - sb_off))" | "$JQ_BIN" -Rrs '
          endswith("\n") as $full
          | (if $full then . else ((rindex("\n")) as $idx | if $idx == null then "" else .[0:($idx + 1)] end) end) as $body
          | ($body | split("\n") | map(select(length > 0) | (try (fromjson | select(.type == "PLANNER_RESPONSE") | ((.input_tokens // 0) + (.output_tokens // 0))) catch 0)) | add // 0) as $add
          | "\($add)\t\(if $full then 1 else 0 end)"
        ' 2>/dev/null || true)
        IFS=$'\t' read -r add_tok is_full <<< "$delta_res"
        if [ -n "$add_tok" ]; then
            case "$add_tok:$is_full" in
                *[!0-9:]*|:*) ;;
                *:0|*:1)
                    sb_tok=$((sb_tok + add_tok))
                    if [ "$is_full" = "1" ]; then
                        mkdir -p "$CACHE_DIR" 2>/dev/null || true
                        printf '%s\t%s\t%s\n' "$t_path" "$t_sz" "$sb_tok" > "$BURN_CACHE.tmp.$$" 2>/dev/null && mv -f "$BURN_CACHE.tmp.$$" "$BURN_CACHE" 2>/dev/null || true
                    fi
                    ;;
            esac
        fi
    fi
    sess_tok="$sb_tok"
fi

jq_args=(-rn --arg in_raw "$stdin_payload" --argjson u_mt "$u_mt" --argjson c_mt "$c_mt" --argjson term_cols "$term_cols" --argjson has_tc "$has_tc" --argjson t_mtime "$t_mtime" --argjson sess_tok "$sess_tok" --arg t_path "$t_path")
is_gcp_mode="false"
_v_tpm_w=null; _v_tpm_a=null; _v_rpm_w=null; _v_rpm_a=null
if [ "${AGY_ADC_AUTH:-0}" = "1" ]; then
    is_gcp_mode="true"
    [[ "${FAIZ_GCP_TPM_WARN:-}" =~ ^[1-9][0-9]*$ ]] && _v_tpm_w="$FAIZ_GCP_TPM_WARN"
    [[ "${FAIZ_GCP_TPM_ALERT:-}" =~ ^[1-9][0-9]*$ ]] && _v_tpm_a="$FAIZ_GCP_TPM_ALERT"
    [[ "${FAIZ_GCP_RPM_WARN:-}" =~ ^[1-9][0-9]*$ ]] && _v_rpm_w="$FAIZ_GCP_RPM_WARN"
    [[ "${FAIZ_GCP_RPM_ALERT:-}" =~ ^[1-9][0-9]*$ ]] && _v_rpm_a="$FAIZ_GCP_RPM_ALERT"
fi
jq_args+=(--argjson is_gcp_mode "$is_gcp_mode" --arg gcp_env_proj "${FAIZ_GCP_PROJECT:-${GOOGLE_CLOUD_PROJECT:-${CLOUDSDK_CORE_PROJECT:-${ANTHROPIC_VERTEX_PROJECT_ID:-}}}}")
adc_quota_proj=""
if [ "$is_gcp_mode" = "true" ]; then
    _adc_file="${GOOGLE_APPLICATION_CREDENTIALS:-$HOME/.config/gcloud/application_default_credentials.json}"
    if [ -s "$_adc_file" ]; then
        _adc_txt=$(< "$_adc_file")
        if [[ "$_adc_txt" =~ \"quota_project_id\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]]; then
            adc_quota_proj="${BASH_REMATCH[1]}"
        fi
    fi
fi
jq_args+=(--arg adc_quota_proj "$adc_quota_proj")
jq_args+=(--argjson gcp_tpm_warn_env "$_v_tpm_w" --argjson gcp_tpm_alert_env "$_v_tpm_a" --argjson gcp_rpm_warn_env "$_v_rpm_w" --argjson gcp_rpm_alert_env "$_v_rpm_a")
jq_args+=(--argjson gcp_win_tpm "$gcp_win_tpm" --argjson gcp_win_rpm "$gcp_win_rpm" --argjson gcp_win_cids "$gcp_win_cids")
if [ -s "$USAGE_CACHE" ]; then
    jq_args+=(--rawfile u_raw "$USAGE_CACHE")
else
    jq_args+=(--arg u_raw "")
fi
if [ -s "$CLOUD_CACHE" ]; then
    jq_args+=(--rawfile c_raw "$CLOUD_CACHE")
else
    jq_args+=(--arg c_raw "")
fi
if [ -n "$SPEED_CACHE" ] && [ -s "$SPEED_CACHE" ]; then
    jq_args+=(--rawfile spd_raw "$SPEED_CACHE")
else
    jq_args+=(--arg spd_raw "")
fi
if [ -s "$CONFIG_FILE" ]; then
    jq_args+=(--rawfile cfg_raw "$CONFIG_FILE")
else
    jq_args+=(--arg cfg_raw "")
fi

cfg_theme=""
_re_theme='"theme"[[:space:]]*:[[:space:]]*"([^"]*)"'
if [[ "$cfg_raw" =~ $_re_theme ]]; then
    cfg_theme="${BASH_REMATCH[1]}"
fi
case "$cfg_theme" in
    nord)
        p_tbl='{"glass_bg":"46;52;64","glass_lbl":"152;163;184","glass_val":"236;239;244","base_bg":"59;66;82","base_fg":"229;233;240","base_acc":"136;192;208","ctx_bg":"46;64;87","ctx_fg":"236;239;244","ctx_acc":"136;192;208","ok_bg":"46;74;60","ok_fg":"236;239;244","ok_acc":"163;190;140","warn_bg":"78;62;38","warn_fg":"242;212;152","warn_acc":"235;203;139","alert_bg":"84;42;52","alert_fg":"248;220;224","alert_acc":"191;97;106","muted_bg":"49;55;68","muted_fg":"165;175;194","muted_acc":"140;152;174"}' ;;
    tokyo_night)
        p_tbl='{"glass_bg":"36;40;59","glass_lbl":"136;148;186","glass_val":"205;214;248","base_bg":"41;46;66","base_fg":"205;214;248","base_acc":"122;162;247","ctx_bg":"38;61;92","ctx_fg":"205;214;248","ctx_acc":"125;207;255","ok_bg":"36;66;55","ok_fg":"205;214;248","ok_acc":"158;206;106","warn_bg":"74;58;32","warn_fg":"236;188;118","warn_acc":"224;175;104","alert_bg":"82;38;52","alert_fg":"255;212;222","alert_acc":"247;118;142","muted_bg":"38;43;61","muted_fg":"146;158;194","muted_acc":"110;122;158"}' ;;
    catppuccin)
        p_tbl='{"glass_bg":"49;50;68","glass_lbl":"166;173;200","glass_val":"205;214;244","base_bg":"62;64;86","base_fg":"217;226;252","base_acc":"137;180;250","ctx_bg":"42;68;86","ctx_fg":"217;226;252","ctx_acc":"137;220;235","ok_bg":"42;74;56","ok_fg":"217;226;252","ok_acc":"166;227;161","warn_bg":"80;66;38","warn_fg":"252;232;186","warn_acc":"249;226;175","alert_bg":"86;40;56","alert_fg":"252;220;230","alert_acc":"243;139;168","muted_bg":"50;52;70","muted_fg":"166;173;200","muted_acc":"147;153;178"}' ;;
    custom)
        p_tbl='null' ;;
    *)
        p_tbl='{"glass_bg":"48;51;58","glass_lbl":"172;180;194","glass_val":"238;240;244","ghost_brd":"107;114;128","base_bg":"60;64;67","base_fg":"232;234;237","base_acc":"138;180;248","base_gbg":"48;51;58","base_glbl":"172;180;194","base_gval":"238;240;244","ctx_bg":"23;78;166","ctx_fg":"248;249;250","ctx_acc":"138;180;248","ctx_gbg":"35;45;64","ctx_glbl":"156;172;198","ctx_gval":"238;243;252","ok_bg":"13;101;45","ok_fg":"248;249;250","ok_acc":"129;201;149","ok_gbg":"27;52;38","ok_glbl":"162;204;178","ok_gval":"234;248;239","warn_bg":"251;188;4","warn_fg":"32;33;36","warn_acc":"250;204;107","warn_gbg":"60;50;26","warn_glbl":"214;196;150","warn_gval":"252;218;140","alert_bg":"165;14;14","alert_fg":"248;249;250","alert_acc":"242;139;130","alert_gbg":"64;30;31","alert_glbl":"218;174;174","alert_gval":"250;228;226","muted_bg":"52;56;62","muted_fg":"189;193;198","muted_acc":"154;160;166","muted_gbg":"42;45;52","muted_glbl":"158;164;174","muted_gval":"218;222;228"}' ;;
esac
jq_args+=(--argjson p_tbl "$p_tbl")

_re_lang_zh='"language"[[:space:]]*:[[:space:]]*"zh"'
if [[ "$cfg_raw" =~ $_re_lang_zh ]]; then
    JQ_DISP_LEN='def disp_len: if (test("[\u2e80-\u9fff\uac00-\ud7af\uf900-\uffff]") | not) then length else explode | reduce .[] as $cp (0; . + (if ($cp >= 11904 and $cp <= 40959) or ($cp >= 4352 and $cp <= 4447) or ($cp >= 44032 and $cp <= 55203) or ($cp >= 63744 and $cp <= 65500) then 2 else 1 end)) end;'
    lang_tbl='{"ctx":"上下文 ","c":"缓","sync":"配额同步中","context":"上下文 ","cold":" 冷却","cache":"缓存 ","live_tag":" · 实时","speed":"速率 ","warn_sub_c":" (Sub低)","warn_sub_2":" (Sub低)","warn_sub":" (Sub低)","session":"本话 ","burn":"消耗 ","full":"满额","soon":"重刷中","reset":"重置 ","sess":"会话 ","online":"在线","mleft_p":" · 余","mleft_s":"分","on":"在线","idle":"停机","stale":"失联!","lim_rate":"限流 · Rate","lim":"限流","to_net":"超时 · Net","to":"超时","gce_s":"台","queue":"队列 ","run":"运行","fail":"失败","r_s":"运","f_s":"败","q_idle":"空闲","done":"完成","m_unit":"分","unv":"未核","q_tag":"待·","f_tag":"败","nocache":"无缓存","rclimit":"rc限流","degraded":"云降级","live":"实时","ago":"前"}'
else
    JQ_DISP_LEN='def disp_len: length;'
    lang_tbl='{"ctx":"Ctx ","c":"C","sync":"Quota syncing","context":"Context ","cold":" cold","cache":"Cache ","live_tag":" · Live","speed":"Speed ","warn_sub_c":"!","warn_sub_2":" Sub!","warn_sub":" (Sub!)","session":"Session ","burn":"Burn ","full":"Full","soon":"Soon","reset":"Reset ","sess":"Sess ","online":"ONLINE","mleft_p":" · ","mleft_s":"m left","on":"ON","idle":"IDLE","stale":"STALE!","lim_rate":"LIMIT · Rate","lim":"LIMIT","to_net":"TIMEOUT · Net","to":"TIMEOUT","gce_s":"","queue":"Queue ","run":" Run","fail":" Fail","r_s":"R","f_s":"F","q_idle":"Idle","done":" Done","m_unit":"m","unv":"UNV","q_tag":"Q·","f_tag":"F","nocache":"no-cache","rclimit":"rc-limit","degraded":"degraded","live":"live","ago":" ago"}'
fi
jq_args+=(--argjson L "$lang_tbl")

cfg_style=""
_re_style='"style"[[:space:]]*:[[:space:]]*"([^"]*)"'
if [[ "$cfg_raw" =~ $_re_style ]]; then
    cfg_style="${BASH_REMATCH[1]}"
fi
cfg_narrow_style=""
_re_nstyle='"narrow_style"[[:space:]]*:[[:space:]]*"([^"]*)"'
if [[ "$cfg_raw" =~ $_re_nstyle ]]; then
    cfg_narrow_style="${BASH_REMATCH[1]}"
fi

if [ "$has_tc" = "false" ] || [ "$cfg_theme" = "custom" ] || [ "$cfg_style" = "minimal" ] || [ "$cfg_narrow_style" = "minimal" ]; then
    JQ_COL_HELPERS='
  def ansi16($name):
    ({
      "cyan": "\u001b[36m", "green": "\u001b[32m", "yellow": "\u001b[33m",
      "red": "\u001b[31m", "blue": "\u001b[34m", "magenta": "\u001b[35m",
      "white": "\u001b[37m", "gray": "\u001b[90m",
      "bright_cyan": "\u001b[96m", "bright_green": "\u001b[92m",
      "bright_yellow": "\u001b[93m", "bright_red": "\u001b[91m",
      "bright_blue": "\u001b[94m", "bright_magenta": "\u001b[95m"
    }[$name] // "");
  def slot_rgb($name):
    ({
      "cyan": "136;192;208", "green": "163;190;140", "yellow": "235;203;139",
      "red": "191;97;106", "blue": "129;161;193", "magenta": "180;142;173",
      "white": "229;233;240", "gray": "140;149;166",
      "bright_cyan": "143;188;187", "bright_green": "166;227;161",
      "bright_yellow": "249;226;175", "bright_red": "243;139;168",
      "bright_blue": "137;180;250", "bright_magenta": "203;166;247"
    }[$name] // "216;222;233");
  def theme_palette($t; $custom_cols):
    if $p_tbl != null then $p_tbl
    else {
      glass_bg: "42;45;51", glass_lbl: "154;160;166", glass_val: "232;234;237",
      base_bg: "59;66;82", base_fg: "229;233;240", base_acc: "136;192;208",
      ctx_bg: "46;64;87", ctx_fg: slot_rgb($custom_cols.context // "cyan"), ctx_acc: slot_rgb($custom_cols.context // "cyan"),
      ok_bg: "46;74;60", ok_fg: slot_rgb($custom_cols.ok // "green"), ok_acc: slot_rgb($custom_cols.ok // "green"),
      warn_bg: "78;62;38", warn_fg: slot_rgb($custom_cols.warn // "yellow"), warn_acc: slot_rgb($custom_cols.warn // "yellow"),
      alert_bg: "84;42;52", alert_fg: slot_rgb($custom_cols.alert // "red"), alert_acc: slot_rgb($custom_cols.alert // "red"),
      muted_bg: "49;55;68", muted_fg: slot_rgb($custom_cols.muted // "gray"), muted_acc: slot_rgb($custom_cols.muted // "gray")
    } end;'
else
    JQ_COL_HELPERS='
  def ansi16($name): "";
  def theme_palette($t; $custom_cols): $p_tbl;'
fi

if [ "$has_tc" = "true" ] && [ "$cfg_style" != "ghost" ] && [ "$cfg_style" != "powerline" ] && [ "$cfg_style" != "pill" ] && [ "$cfg_style" != "minimal" ] && [ "$cfg_narrow_style" != "ghost" ] && [ "$cfg_narrow_style" != "powerline" ] && [ "$cfg_narrow_style" != "pill" ] && [ "$cfg_narrow_style" != "minimal" ]; then
    JQ_RENDER_CAP='
  def render_capsule($it; $sp; $acc_sp; $pal; $style; $tc; $tint_val):
    repeat_str(" "; ($it.pad // 0)) as $pad_str |
    ($sp[5]) as $glbl |
    (if $tint_val then $acc_sp[2] else $sp[6] end) as $vcol |
    ($it.parts | map("\u001b[38;2;\(if .r == "lbl" then $glbl elif .r == "acc" then $acc_sp[2] else $vcol end)m\(.t)") | join("")) as $body |
    (if $it.icon != "" then "\u001b[38;2;\($acc_sp[2])m\($it.icon) " else "" end) as $ipfx |
    if $style == "outline" then
      "\u001b[38;2;\($sp[7])m[ \($ipfx)\($body)\($pad_str)\u001b[38;2;\($sp[7])m ]\(rst)"
    else
      ($sp[4]) as $gbg |
      "\u001b[38;2;\($gbg)m\ue0b6\u001b[48;2;\($gbg)m \($ipfx)\($body)\($pad_str) \u001b[0;38;2;\($gbg)m\ue0b4\(rst)"
    end;'
else
    JQ_RENDER_CAP='
  def render_capsule($it; $sp; $acc_sp; $pal; $style; $tc; $tint_val):
    item_plain($it) as $plain |
    repeat_str(" "; ($it.pad // 0)) as $pad_str |
    if ($style == "minimal") or ($tc | not) then
      (if $sp[3] != "" then "\($sp[3])\($plain)\(rst)" else $plain end) + $pad_str
    elif $style == "outline" then
      ($sp[5]) as $glbl |
      (if $tint_val then $acc_sp[2] else $sp[6] end) as $vcol |
      ($it.parts | map("\u001b[38;2;\(if .r == "lbl" then $glbl elif .r == "acc" then $acc_sp[2] else $vcol end)m\(.t)") | join("")) as $body |
      (if $it.icon != "" then "\u001b[38;2;\($acc_sp[2])m\($it.icon) " else "" end) as $ipfx |
      "\u001b[38;2;\($sp[7])m[ \($ipfx)\($body)\($pad_str)\u001b[38;2;\($sp[7])m ]\(rst)"
    elif $style == "ghost" then
      ($pal.ghost_brd // "107;114;128") as $brd |
      (if $tint_val then $acc_sp[2] else $pal.glass_val end) as $vcol |
      (
        ($it.parts | map(
          "\u001b[38;2;\(if .r == "lbl" then $pal.glass_lbl elif .r == "acc" then $acc_sp[2] else $vcol end)m\(.t)"
        ) | join(""))
      ) as $body |
      (if $it.icon != "" then "\u001b[38;2;\($acc_sp[2])m\($it.icon) " else "" end) as $ipfx |
      "\u001b[38;2;\($brd)m[\($ipfx)\($body)\($pad_str)\u001b[38;2;\($brd)m]\(rst)"
    elif $style == "capsule" then
      ($sp[4]) as $gbg |
      ($sp[5]) as $glbl |
      (if $tint_val then $acc_sp[2] else $sp[6] end) as $vcol |
      (
        ($it.parts | map(
          "\u001b[38;2;\(if .r == "lbl" then $glbl elif .r == "acc" then $acc_sp[2] else $vcol end)m\(.t)"
        ) | join(""))
      ) as $body |
      (if $it.icon != "" then "\u001b[38;2;\($acc_sp[2])m\($it.icon) " else "" end) as $ipfx |
      "\u001b[38;2;\($gbg)m\ue0b6\u001b[48;2;\($gbg)m \($ipfx)\($body)\($pad_str) \u001b[0;38;2;\($gbg)m\ue0b4\(rst)"
    elif $style == "powerline" then
      "\u001b[38;2;\($sp[0])m\ue0b6\u001b[48;2;\($sp[0]);38;2;\($sp[1])m \($plain)\($pad_str) \u001b[0;38;2;\($sp[0])m\ue0b4\(rst)"
    else
      "\u001b[48;2;\($sp[0]);38;2;\($sp[2])m▎\u001b[38;2;\($sp[1])m \($plain)\($pad_str) \(rst)"
    end;'
fi

_re_maxw='"max_width"[[:space:]]*:[[:space:]]*[1-9]'
if [ "${term_cols:-90}" -lt 190 ] 2>/dev/null || [[ "$cfg_raw" =~ $_re_maxw ]]; then
    JQ_MATRIX_PACK='
  def pair_quota_col4($items):
    if ($items | length) == 8 and ($items[3].cap_id == "gemini") and ($items[4].cap_id == "claude" or $items[4].cap_id == "gcp") then
      [$items[0], $items[1], $items[2], $items[3], $items[5], $items[6], $items[7], $items[4]]
    elif ($items | length) == 6 and ($items[3].cap_id == "gcp") and ($items[4].cap_id == "sessions") and ($items[5].cap_id == "gcp_burn") then
      [$items[0], $items[1], $items[2], $items[3], $items[5], $items[4]]
    else $items end;

  def cap_4x2_rank($id):
    ({
      "context": 0,
      "gemini": 1, "gcp": 1,
      "speed": 2,
      "claude": 3, "gcp_burn": 3,
      "cache": 4,
      "colab": 5,
      "sessions": 6,
      "gce": 7,
      "mailbox": 8,
      "freshness": 9
    }[$id] // 99);

  def pair_4x2_items($items):
    ($items | sort_by(cap_4x2_rank(.cap_id)));

  def compact_2x4_items($items; $lvl):
    [
      $items[] |
      if .cap_id == "context" then
        if $lvl >= 2 then
          .parts |= [
            .[] |
            select((.r == "acc") | not) |
            if .r == "lbl" and ((.t == "Context ") or (.t == "上下文 ")) then .t = $L.ctx
            elif .r == "val" then (.t |= sub(" $"; ""))
            else . end
          ]
        else . end
      elif .cap_id == "cache" then
        .parts |= (
          [
            .[] |
            select((($lvl >= 1) and (.r == "lbl") and (.t == $L.live_tag)) | not) |
            if ($lvl >= 2) and (.r == "lbl") then .t = $L.c else . end
          ]
        )
      elif .cap_id == "speed" then
        if $lvl >= 2 and ((.parts | length) > 1) then
          .parts |= [{t: (.[1].t | sub(" tok/s$"; "t/s")), r: .[1].r}]
        elif ((.parts | length) > 1) and (.parts[1].t | endswith(" tok/s")) then
          .parts[1].t |= sub(" tok/s$"; "t/s")
        else . end
      elif .cap_id == "gemini" then
        .parts |= (
          [
            range(0; length) as $pi |
            .[$pi] |
            if ($lvl >= 3) and ($pi == 0) and (.r == "lbl") and (.t == "Gemini ") then
              .t = "Gem "
            elif (.r == "lbl") and (.t | test("^\\(↻.*\\)$")) then
              empty
            elif ($lvl >= 2) and (.r == "acc") and (.t | test("[■□]")) then
              empty
            elif ($lvl >= 2) and (.r == "lbl") and (.t == " · Wk:") then
              .t = "·"
            elif .r == "val" then
              .t |= (
                (if $lvl >= 2 then sub("^5h:"; "") else . end) |
                (if ($lvl >= 4) and test("^[0-9]+\\.[0-9]+%$") then
                  ((.[0:-1] | tonumber | round | tostring) + "%")
                else . end)
              )
            else . end
          ]
        )
      elif .cap_id == "claude" then
        .parts |= (
          [
            range(0; length) as $pi |
            .[$pi] |
            if ($lvl >= 3) and ($pi == 0) and (.r == "lbl") and (.t == "Claude ") then
              .t = "Cla "
            elif ($lvl >= 2) and (.r == "acc") and (.t | test("[■□]")) then
              empty
            elif ($lvl >= 2) and (.r == "lbl") and (.t == " · Wk:") then
              .t = "·"
            elif (.r == "acc") and ((.t == " Sub!") or (.t == " 可改Sub!") or (.t == $L.warn_sub_2) or (.t == $L.warn_sub) or (.t == $L.warn_sub_c)) then
              .t = (if $lvl >= 2 and $L.warn_sub_c != "!" then "!" else $L.warn_sub_c end)
            elif .r == "val" then
              .t |= (
                (if $lvl >= 2 then sub("^5h:"; "") else . end) |
                (if ($lvl >= 4) and test("^[0-9]+\\.[0-9]+%$") then
                  ((.[0:-1] | tonumber | round | tostring) + "%")
                else . end)
              )
            else . end
          ]
        )
      elif .cap_id == "gcp" then
        .parts |= (
          [
            range(0; length) as $pi |
            .[$pi] |
            if ($lvl >= 3) and ($pi == 0) and (.r == "lbl") and (.t == "GCP ") then
              .t = "G "
            else . end
          ]
        )
      elif .cap_id == "gcp_burn" then
        .parts |= (
          [
            range(0; length) as $pi |
            .[$pi] |
            if ($lvl >= 2) and ($pi == 0) and (.r == "acc") and (.t == "!proj ") then
              .t = (if $lvl >= 3 then "!" else "! " end)
            elif ($lvl >= 2) and ($pi == 0) and (.r == "lbl") then
              .t = "Σ "
            else . end
          ]
        )
      elif .cap_id == "sessions" then
        if $lvl >= 2 then
          if ((.parts | length) > 1) and (.parts[0].r == "lbl") then .parts |= [.[1]] else . end
        else
          .parts |= (if ((length) >= 3) and ((.[2].t // "") | startswith(" · 1h:")) then .[0:2] else . end)
        end
      elif .cap_id == "colab" then
        .parts |= [
          .[] |
          if $lvl >= 3 and (.r == "lbl") and (.t == "Colab ") then
            .t = "Clb "
          elif (.r == "val") then
            .t |= (
              sub("m left"; "m") |
              sub(" · 余(?<m>[0-9]+分)"; " · \(.m)") |
              sub(" · CU:[0-9.]+$"; "") |
              (if $lvl >= 2 then
                (sub("^ONLINE · "; "ON(") | sub("^在线 · "; "在线(") | if (startswith("ON(") or startswith("在线(")) and (endswith(")") | not) then . + ")" else . end)
               else . end)
            )
          else . end
        ]
      elif .cap_id == "gce" then
        .parts |= [
          .[] |
          if ($lvl >= 3) and (.r == "lbl") and (.t == "GCE ") then
            .t = "G "
          elif (.r == "acc") then
            .t |= (
              (if $lvl >= 2 then
                (sub("·Spot"; "·S") | sub("(?<h>[0-9]+h)[0-9]+m"; "\(.h)"))
               else . end) |
              (if $lvl >= 3 then sub("\\([^)]*\\)$"; "") else . end)
            )
          else . end
        ]
      elif .cap_id == "mailbox" then
        .parts |= [
          .[] |
          select(((.r == "lbl") and ((.t | endswith($L.done)) or (($lvl >= 2) and (.t | test("^ · [0-9]+"))))) | not) |
          if $lvl >= 3 and (.r == "lbl") then .t = "Q" else . end
        ]
      else . end
    ];

  def fmt_tok_tight($n):
    if $n >= 1000000000 then "\(($n / 1000000000) | fmt1)B"
    elif $n >= 10000000 then "\(($n / 1000000) | round)M"
    elif $n >= 1000000 then "\(($n / 1000000) | fmt1)M"
    elif $n >= 1000 then "\(($n / 1000) | round)K"
    else "\($n)" end;
  def compact_4x2_items($items; $lvl; $keep_acc):
    [
      $items[] |
      if .cap_id == "context" then
        if $lvl >= 3 then
          .parts |= (
            [ .[] | select(.r == "val" and (.t | test("%$"))) ] as $vp |
            if ($vp | length) > 0 then [{t: ($vp[0].t | gsub(" "; "")), r: "val"}] else . end
          )
        elif ((.parts | length) >= 3) then
          .parts |= .[0:2] |
          if (.parts[1].r == "val") then (.parts[1].t |= gsub(" "; "")) else . end
        else . end
      elif .cap_id == "cache" then
        .parts |= (
          [
            .[] |
            select((($lvl >= 1) and (.r == "lbl") and (.t == $L.live_tag)) | not) |
            if (.r == "lbl") and ($lvl >= 2) then
              .t = $L.c
            elif ($lvl >= 2) and (.r == "val") and (.t | test("^[0-9]+\\.[0-9]+%$")) then
              .t |= ((.[0:-1] | tonumber | round | tostring) + "%")
            elif (.r == "acc") and ((.t | contains("cold")) or (.t | contains("3m")) or (.t | contains("冷却"))) then
              .t = "!"
            else . end
          ]
        )
      elif .cap_id == "speed" then
        if $lvl >= 3 then
          .parts |= (
            [ .[] | select(.r == "val") ] as $vp |
            if ($vp | length) > 0 then [{t: ($vp[0].t | gsub(" ?tok/s$"; "") | sub("t/s$"; "")), r: "val"}]
            else [{t: "--", r: "lbl"}] end
          )
        elif $lvl >= 1 then
          .parts |= (
            [ .[] | select(.r == "val") ] as $vp |
            if ($vp | length) > 0 then [{t: ($vp[0].t | gsub(" ?tok/s$"; "t/s")), r: "val"}]
            else [{t: "--", r: "lbl"}] end
          )
        else . end
      elif .cap_id == "gemini" then
        .parts |= (
          (if $lvl >= 3 then "G " else "Gem " end) as $gl |
          [ .[] | select(.r == "val") | (.t | sub("^5h:"; "")) ] as $vals |
          if ($vals | length) >= 2 then
            ($vals[0] | sub("%$"; "")) as $v1 |
            ($vals[1]) as $v2 |
            ("\($gl)\($v1)·\($v2)") as $cand |
            (if $lvl >= 2 and (($cand | disp_len) > 10) then ($v2 | sub("%$"; "")) else $v2 end) as $v2_eff |
            [{t: $gl, r: "lbl"}, {t: "\($v1)·\($v2_eff)", r: "val"}]
          else
            [
              .[] |
              select((((.r == "lbl") and (.t | test("^\\(↻.*\\)$"))) or ((.r == "acc") and (.t | test("[■□]")))) | not) |
              if (.r == "lbl") and ((.t == "Gemini ") or (.t == "Gem ")) then .t = $gl
              elif (.r == "lbl") and (.t == " · Wk:") then .t = "·"
              elif (.r == "val") then (.t |= sub("^5h:"; ""))
              else . end
            ]
          end
        )
      elif .cap_id == "claude" then
        .parts |= (
          [
            .[] |
            select(.r == "acc" and ((.t | test("[■□]")) | not)) |
            if (.t == " Sub!") or (.t == " 可改Sub!") or (.t == $L.warn_sub_2) or (.t == $L.warn_sub) or (.t == $L.warn_sub_c) then
              .t = (if $lvl >= 3 or $L.warn_sub_c == "!" then "!" else $L.warn_sub_c end)
            else . end
          ] as $accs |
          [ .[] | select(.r == "val") | (.t | sub("^5h:"; "")) ] as $vals |
          if ($vals | length) >= 2 then
            ($vals[0] | sub("%$"; "")) as $v1 |
            ($vals[1]) as $v2 |
            (if $lvl >= 3 then "Cl "
             elif $lvl == 2 and (("Cla \($v1)·\($v2)" | disp_len) > 10) then "Cl "
             else "Cla " end) as $cl |
            ("\($cl)\($v1)·\($v2)") as $cand |
            (if ($cand | disp_len) <= (if $lvl >= 2 then 10 else 11 end) then $v2 else ($v2 | sub("%$"; "")) end) as $v2_eff |
            ([{t: $cl, r: "lbl"}, {t: "\($v1)·\($v2_eff)", r: "val"}] + (if $keep_acc then $accs else [] end))
          else
            (if $lvl >= 3 then "Cl " else "Cla " end) as $cl |
            [
              .[] |
              select((((.r == "lbl") and (.t | test("^\\(↻.*\\)$"))) or ((.r == "acc") and (.t | test("[■□]")))) | not) |
              if (.r == "lbl") and ((.t == "Claude ") or (.t == "Cla ")) then .t = $cl
              elif (.r == "lbl") and (.t == " · Wk:") then .t = "·"
              elif (.r == "val") then (.t |= sub("^5h:"; ""))
              elif (.r == "acc") and ((.t == " Sub!") or (.t == " 可改Sub!") or (.t == $L.warn_sub_2) or (.t == $L.warn_sub) or (.t == $L.warn_sub_c)) then
                .t = (if $lvl >= 3 or $L.warn_sub_c == "!" then "!" else $L.warn_sub_c end)
              else . end
            ]
          end
        )
      elif .cap_id == "gcp" then
        .parts |= (
          (if $lvl >= 3 then "G " else "GCP " end) as $gp |
          [
            range(0; length) as $pi |
            .[$pi] |
            if ($pi == 0) and (.r == "lbl") and ((.t == "GCP ") or (.t == "G ")) then
              .t = $gp
            elif (.r == "val" or .r == "acc") and ($lvl >= 3) and (.t | startswith("Idle")) then
              .t = "Idle"
            elif (.r == "val" or .r == "acc") then
              .t |= (
                if test("^[0-9]+\\.[0-9]M·") then
                  capture("^(?<m>[0-9]+\\.[0-9])M(?<rest>.*)$") as $m |
                  if (($m.m | tonumber) >= 10) or ((("\($gp)\($m.m)M\($m.rest)") | disp_len) > 12) then
                    "\($m.m | tonumber | round)M\($m.rest)"
                  else . end
                else . end
              )
            else . end
          ]
        ) |
        if ((item_plain(.) | disp_len) - (if .icon != "" then 2 else 0 end)) > 12 and (.parts | length) > 0 and (.parts[0].r == "lbl") then
          .parts[0].t = "G "
        else . end
      elif .cap_id == "gcp_burn" then
        .parts |= (
          [
            range(0; length) as $pi |
            .[$pi] |
            if ($pi == 0) and (.r == "acc") and ((.t == "!proj ") or (.t == "! ")) then
              .t = (if $lvl >= 3 then "!" else "! " end)
            elif ($pi == 0) and (.r == "lbl") then
              .t = (if $lvl >= 3 then "" else "Σ " end)
            elif (.r == "val") and (.t | test("^[0-9].*/[0-9]")) then
              (.t | capture("^(?<a>[0-9]+(?:\\.[0-9]+)?)(?<au>[KM]?)/(?<b>[0-9]+(?:\\.[0-9]+)?)(?<bu>[KM]?)$")) as $m |
              (if $m.au == "M" and (($m.a | tonumber) >= 10) then "\($m.a | tonumber | round)M" else "\($m.a)\($m.au)" end) as $na |
              (if $m.bu == "M" and (($m.b | tonumber) >= 10) then "\($m.b | tonumber | round)M" else "\($m.b)\($m.bu)" end) as $nb |
              .t = "\($na)/\($nb)"
            else . end
          ]
        )
      elif .cap_id == "sessions" then
        if $lvl >= 3 then
          .parts |= (
            [ .[] | select(.r == "val") ] as $vp |
            if ($vp | length) > 0 then
              [
                $vp[] |
                if (.t | test("^[0-9]+\\.[0-9]+[KM]$")) then
                  (.t | capture("^(?<v>[0-9]+\\.[0-9]+)(?<u>[KM])$")) as $m |
                  (if ($m.v | tonumber) >= 100 then "\($m.v | tonumber | round)\($m.u)"
                   elif $m.u == "M" and (($m.v | tonumber) >= 10) then "\($m.v | tonumber | round)M"
                   else "\((($m.v | tonumber) * 10 | round) / 10)\($m.u)" end) as $nv |
                  .t = $nv
                else . end
              ]
            else . end
          )
        else
          .parts |= (
            (if ((length) >= 3) and ((.[2].t // "") | startswith(" · 1h:")) then
              [{t: $L.burn, r: "lbl"}, .[1]]
            else . end) |
            [
              .[] |
              if (.r == "val") and (.t | test("^[0-9]+\\.[0-9]+[KM]$")) then
                (.t | capture("^(?<v>[0-9]+\\.[0-9]+)(?<u>[KM])$")) as $m |
                (if ($m.v | tonumber) >= 100 then "\($m.v | tonumber | round)\($m.u)"
                 elif $m.u == "M" and (($m.v | tonumber) >= 10) then "\($m.v | tonumber | round)M"
                 else "\((($m.v | tonumber) * 10 | round) / 10)\($m.u)" end) as $nv |
                .t = $nv
              else . end
            ]
          )
        end
      elif .cap_id == "colab" then
        ([ .parts[] | .t ] | join("")) as $cfull |
        (
          if ($cfull | test("^Colab ON\\(([0-9]+m)\\)")) then
            ($cfull | capture("^Colab ON\\((?<im>[0-9]+m)\\)").im) as $im |
            [{t: (if $lvl >= 3 then "Clb " else "Colab " end), r: "lbl"}, {t: $im, r: "val"}]
          elif ($cfull | test("^Colab (ONLINE|在线) · ")) then
            (if ($cfull | test("([0-9]+m|[0-9]+分)")) then ($cfull | capture("(?<im>[0-9]+m|[0-9]+分)").im) else $L.on end) as $im |
            [{t: (if $lvl >= 3 then "Clb " else "Colab " end), r: "lbl"}, {t: $im, r: "val"}]
          elif ($cfull | startswith("Colab ")) then
            ($cfull[6:] | sub(" · Rate$"; "") | sub(" · Net$"; "")) as $rest |
            (if $rest == "STALE!" then "STALE"
             elif $rest == "TIMEOUT" then "T/O"
             elif $rest == "IDLE" and ($lvl >= 3) then "OFF"
             else $rest end) as $r2 |
            [{t: (if $lvl >= 3 then "Clb " else "Colab " end), r: "lbl"}, {t: $r2, r: (.parts[-1].r // "val")}]
          else .parts end
        ) as $np |
        .parts = $np
      elif .cap_id == "gce" then
        .parts |= [
          .[] |
          if (.r == "acc") then
            .t |= (
              sub("·Spot"; "·S") |
              (if $lvl >= 3 then sub("\\([^)]*\\)$"; "")
               else sub("(?<h>[0-9]+h)[0-9]+m"; "\(.h)") end)
            )
          elif (.r == "lbl") and ($lvl >= 3) and (.t == "GCE ") then
            .t = (if $keep_acc then "GCE " else "G " end)
          else . end
        ]
      elif .cap_id == "mailbox" then
        .parts |= (
          [
            .[] |
            select((.r == "lbl" and ((.t | endswith($L.done)) or (.t | test("^ · [0-9]+")))) | not) |
            if (.r == "lbl") and ((.t == "Queue ") or (.t == "队列 ")) then
              .t = (if $lvl >= 3 then "Q" else "Q " end)
            elif (.r == "acc" or .r == "val") then
              .t |= (gsub(" · "; "·") | if ($lvl >= 3) then gsub(" Fail$"; "F") | gsub(" Run$"; "R") | gsub("失败$"; "F") | gsub("运行$"; "R") else . end)
            else . end
          ]
        )
      else . end
    ];

  def clamp_item_to_budget($it; $budget; $style):
    (if $style == "minimal" then 0 elif $style == "ghost" then 2 else 4 end) as $chrome |
    (if $it.icon != "" then 2 else 0 end) as $ipx |
    ($budget - $chrome - $ipx) as $txt_max |
    if $txt_max <= 1 then
      $it | .parts = [{t: "…", r: "val"}]
    elif ([$it.parts[] | .t | disp_len] | add // 0) <= $txt_max then
      $it
    else
      $it | .parts |= (
        reduce .[] as $p (
          {rem: $txt_max, out: []};
          if .rem <= 0 then .
          else
            ($p.t | disp_len) as $pl |
            if $pl <= .rem then
              .out += [$p] | .rem -= $pl
            elif .rem >= 2 then
              .out += [$p + {t: (($p.t[0:(.rem - 1)]) + "…")}] | .rem = 0
            else
              .out += [$p + {t: "…"}] | .rem = 0
            end
          end
        ) | .out
      )
    end;

  def clamp_4x2_items($items; $max_w; $sep_w; $style):
    (($max_w - $sep_w) / 2 | floor) as $c0_b |
    ($max_w - $sep_w - $c0_b) as $c1_b |
    [
      range(0; ($items | length)) as $i |
      clamp_item_to_budget($items[$i]; (if ($i % 2) == 0 then $c0_b else $c1_b end); $style)
    ];

  def fit_cell_to_budget($it; $style):
    (if $style == "minimal" then 0 elif $style == "ghost" then 2 else 4 end) as $chrome |
    (if $it.icon != "" then 2 else 0 end) as $ipx |
    (cap_width($it; $style)) as $box_w |
    ($box_w - $chrome - $ipx) as $budget |
    ($L.speed == "速率 ") as $is_zh |
    (
      if $it.cap_id == "context" then
        ([ $it.parts[] | select(.r == "acc") ] | length) as $has_bar |
        ([ $it.parts[] | select(.r == "val") ] | .[0].t // "") as $val |
        if ($has_bar == 0) and ($val | test("%$")) then
          if (("\($L.context)\($val)" | disp_len) <= $budget) then [{t: $L.context, r: "lbl"}, {t: $val, r: "val"}]
          elif (("\($L.ctx)\($val)" | disp_len) <= $budget) then [{t: $L.ctx, r: "lbl"}, {t: $val, r: "val"}]
          else $it.parts end
        else $it.parts end
      elif $it.cap_id == "speed" then
        ([ $it.parts[] | select(.r == "val") ] | .[0].t // "") as $raw_v |
        if ($raw_v | contains("tok/s")) then
          $it.parts
        elif $raw_v != "" then
          ($raw_v | gsub(" ?tok/s$"; "") | sub("t/s$"; "")) as $num |
          if (("\($L.speed)\($num)t/s" | disp_len) <= $budget) then [{t: $L.speed, r: "lbl"}, {t: "\($num)t/s", r: "val"}]
          elif ($is_zh | not) and (("Spd \($num)t/s" | disp_len) <= $budget) then [{t: "Spd ", r: "lbl"}, {t: "\($num)t/s", r: "val"}]
          elif ($is_zh | not) and (("Sp \($num)t/s" | disp_len) <= $budget) then [{t: "Sp ", r: "lbl"}, {t: "\($num)t/s", r: "val"}]
          elif ($is_zh | not) and (("Spd \($num)" | disp_len) <= $budget) then [{t: "Spd ", r: "lbl"}, {t: $num, r: "val"}]
          elif $is_zh and (("速 \($num)t/s" | disp_len) <= $budget) then [{t: "速 ", r: "lbl"}, {t: "\($num)t/s", r: "val"}]
          elif $is_zh and (("速 \($num)" | disp_len) <= $budget) then [{t: "速 ", r: "lbl"}, {t: $num, r: "val"}]
          else $it.parts end
        else
          if (("\($L.speed)--" | disp_len) <= $budget) then [{t: $L.speed, r: "lbl"}, {t: "--", r: "lbl"}]
          elif ($is_zh | not) and (("Spd --" | disp_len) <= $budget) then [{t: "Spd ", r: "lbl"}, {t: "--", r: "lbl"}]
          else $it.parts end
        end
      elif $it.cap_id == "cache" then
        ([ $it.parts[] | select(.r == "lbl" and .t == $L.live_tag) ] | length) as $has_live |
        ([ $it.parts[] | select(.r == "val") ] | .[0].t // "") as $val |
        ([ $it.parts[] | select(.r == "acc") ]) as $accs |
        ([$accs[] | .t] | join("")) as $acc_t |
        if $has_live > 0 then
          $it.parts
        elif $val != "" then
          if (("\($L.cache)\($val)\($acc_t)" | disp_len) <= $budget) then ([{t: $L.cache, r: "lbl"}, {t: $val, r: "val"}] + $accs)
          elif ($is_zh | not) and (("Cch \($val)\($acc_t)" | disp_len) <= $budget) then ([{t: "Cch ", r: "lbl"}, {t: $val, r: "val"}] + $accs)
          elif $is_zh and (("缓 \($val)\($acc_t)" | disp_len) <= $budget) then ([{t: "缓 ", r: "lbl"}, {t: $val, r: "val"}] + $accs)
          else $it.parts end
        else
          if (("\($L.cache)--" | disp_len) <= $budget) then [{t: $L.cache, r: "lbl"}, {t: "--", r: "lbl"}]
          elif ($is_zh | not) and (("Cch --" | disp_len) <= $budget) then [{t: "Cch ", r: "lbl"}, {t: "--", r: "lbl"}]
          else $it.parts end
        end
      elif $it.cap_id == "sessions" and $it.icon == "◆" and (($it.parts | length) <= 2) and (($it.parts[0].t // "") != $L.session) then
        ([ $it.parts[] | select(.r == "val") ] | .[0].t // "") as $val |
        if ($val != "") and (("\($L.burn)\($val)" | disp_len) <= $budget) then
          [{t: $L.burn, r: "lbl"}, {t: $val, r: "val"}]
        else $it.parts end
      elif $it.cap_id == "gemini" and (($it.parts | length) >= 2) and ($it.parts[0].r == "lbl") and (($it.parts[0].t == "G ") or ($it.parts[0].t == "Gem ")) then
        ([$it.parts[1:][] | .t] | join("")) as $rest |
        if (("Gemini \($rest)" | disp_len) <= $budget) then ([{t: "Gemini ", r: "lbl"}] + $it.parts[1:])
        elif (("Gem \($rest)" | disp_len) <= $budget) then ([{t: "Gem ", r: "lbl"}] + $it.parts[1:])
        else $it.parts end
      elif $it.cap_id == "claude" and (($it.parts | length) >= 2) and ($it.parts[0].r == "lbl") and (($it.parts[0].t == "Cl ") or ($it.parts[0].t == "Cla ")) then
        ([$it.parts[1:][] | .t] | join("")) as $rest |
        if (("Claude \($rest)" | disp_len) <= $budget) then ([{t: "Claude ", r: "lbl"}] + $it.parts[1:])
        elif (("Cla \($rest)" | disp_len) <= $budget) then ([{t: "Cla ", r: "lbl"}] + $it.parts[1:])
        else $it.parts end
      elif $it.cap_id == "gcp" and (($it.parts | length) >= 2) and ($it.parts[0].r == "lbl") and ($it.parts[0].t == "G ") then
        ([$it.parts[1:][] | .t] | join("")) as $rest |
        if (("GCP \($rest)" | disp_len) <= $budget) then ([{t: "GCP ", r: "lbl"}] + $it.parts[1:])
        else $it.parts end
      elif $it.cap_id == "gcp_burn" and (($it.parts | length) >= 1) and ($it.parts[0].r == "lbl") and (($it.parts[0].t == "") or ($it.parts[0].t == "Σ ")) then
        ([$it.parts[1:][] | .t] | join("")) as $rest |
        if $it.parts[0].t == "" then
          if (("GCPΣ \($rest)" | disp_len) <= $budget) then ([{t: "GCPΣ ", r: "lbl"}] + $it.parts[1:])
          elif (("Σ \($rest)" | disp_len) <= $budget) then ([{t: "Σ ", r: "lbl"}] + $it.parts[1:])
          else $it.parts end
        else
          if (("GCPΣ \($rest)" | disp_len) <= $budget) then ([{t: "GCPΣ ", r: "lbl"}] + $it.parts[1:])
          else $it.parts end
        end
      else $it.parts end
    ) as $new_parts |
    ($it + {parts: $new_parts, pad: 0}) as $cand |
    ($box_w - cap_width($cand; $style)) as $new_pad |
    if $new_pad >= 0 then ($cand + {pad: $new_pad}) else $it end;

  def pack_matrix_rows($items; $max_w; $do_wrap; $sep_w; $wide_style; $narrow_style; $expand_w):
    if ($items | length) < 4 or ($do_wrap | not) or $max_w <= 0 then
      {mode: "flow", rows: pack_rows($items; $max_w; $do_wrap; $sep_w; $wide_style)}
    else
      (if ($items | length) == 4 then pack_rows($items; $max_w; $do_wrap; $sep_w; $wide_style) else null end) as $flow4 |
      if ($flow4 != null) and (($flow4 | length) <= 1) then
        {mode: "flow", rows: $flow4}
      else
        ((($items | length) + 1) / 2 | floor) as $cols2 |
        pair_quota_col4($items) as $m2_items |
        (if $wide_style == "minimal" then 3 else $sep_w end) as $sep2 |
        (
          if (($items | length) >= 5) and ($max_w >= ($cols2 * 20)) then
            (pack_grid($m2_items; $cols2; $max_w; $sep2; $wide_style; true) //
             (if ($max_w >= 86) and ($wide_style != "minimal") then
               (pack_grid(compact_2x4_items($m2_items; 1); $cols2; $max_w; $sep2; $wide_style; true) //
                pack_grid(compact_2x4_items($m2_items; 2); $cols2; $max_w; $sep2; $wide_style; true) //
                pack_grid(compact_2x4_items($m2_items; 3); $cols2; $max_w; $sep2; $wide_style; true) //
                pack_grid(compact_2x4_items($m2_items; 4); $cols2; $max_w; $sep2; $wide_style; true))
              else null end))
          else null end
        ) as $g2 |
        if $g2 != null then
          {mode: "2x4", rows: [ $g2[] | [ .[] | fit_cell_to_budget(.; $wide_style) ] ]}
        else
          pair_4x2_items($items) as $m4_items |
          (if $narrow_style == "minimal" then 3 elif $max_w >= 54 then 2 else 1 end) as $sep4 |
          (if $max_w >= 54 then $max_w
           elif $max_w > 3 then ($max_w - 1)
           else $max_w end) as $target4 |
          (if $target4 < 24 then
            pack_grid(compact_4x2_items($m4_items; 3; false); 1; $target4; 0; $narrow_style; true)
           elif $max_w >= 54 then
            (pack_grid($m4_items; 2; $target4; $sep4; $narrow_style; true) //
             pack_grid(compact_4x2_items($m4_items; 1; true); 2; $target4; $sep4; $narrow_style; true) //
             pack_grid(compact_4x2_items($m4_items; 2; true); 2; $target4; $sep4; $narrow_style; true) //
             pack_grid(compact_4x2_items($m4_items; 3; true); 2; $target4; $sep4; $narrow_style; true) //
             pack_grid(clamp_4x2_items(compact_4x2_items($m4_items; 3; true); $target4; $sep4; $narrow_style); 2; $target4; $sep4; $narrow_style; true))
           else
            (compact_4x2_items($m4_items; 1; false)) as $l1 |
            (compact_4x2_items($m4_items; 2; false)) as $l2 |
            (compact_4x2_items($m4_items; 3; false)) as $l3 |
            (pack_grid($l1; 2; $target4; $sep4; $narrow_style; true) //
             pack_grid($l2; 2; $target4; $sep4; $narrow_style; true) //
             pack_grid($l3; 2; $target4; $sep4; $narrow_style; true) //
             pack_grid(clamp_4x2_items($l3; $target4; $sep4; $narrow_style); 2; $target4; $sep4; $narrow_style; true))
           end) as $g4 |
          if $g4 != null then
            {mode: "4x2", rows: [ $g4[] | [ .[] | fit_cell_to_budget(.; $narrow_style) ] ]}
          else
            (if $max_w < 86 then $narrow_style else $wide_style end) as $fstyle |
            (if $fstyle == "minimal" then 3 elif $max_w < 86 then $sep4 else $sep2 end) as $fsep |
            {mode: "flow", rows: pack_rows($m4_items; $max_w; $do_wrap; $fsep; $fstyle)}
          end
        end
      end
    end;'
else
    JQ_MATRIX_PACK='
  def pair_quota_col4($items):
    if ($items | length) == 8 and ($items[3].cap_id == "gemini") and ($items[4].cap_id == "claude" or $items[4].cap_id == "gcp") then
      [$items[0], $items[1], $items[2], $items[3], $items[5], $items[6], $items[7], $items[4]]
    elif ($items | length) == 6 and ($items[3].cap_id == "gcp") and ($items[4].cap_id == "sessions") and ($items[5].cap_id == "gcp_burn") then
      [$items[0], $items[1], $items[2], $items[3], $items[5], $items[4]]
    else $items end;

  def fit_cell_to_budget($it; $style):
    (if $style == "minimal" then 0 elif $style == "ghost" then 2 else 4 end) as $chrome |
    (if $it.icon != "" then 2 else 0 end) as $ipx |
    (cap_width($it; $style)) as $box_w |
    ($box_w - $chrome - $ipx) as $budget |
    ($L.speed == "速率 ") as $is_zh |
    (
      if $it.cap_id == "context" then
        ([ $it.parts[] | select(.r == "acc") ] | length) as $has_bar |
        ([ $it.parts[] | select(.r == "val") ] | .[0].t // "") as $val |
        if ($has_bar == 0) and ($val | test("%$")) then
          if (("\($L.context)\($val)" | disp_len) <= $budget) then [{t: $L.context, r: "lbl"}, {t: $val, r: "val"}]
          elif (("\($L.ctx)\($val)" | disp_len) <= $budget) then [{t: $L.ctx, r: "lbl"}, {t: $val, r: "val"}]
          else $it.parts end
        else $it.parts end
      elif $it.cap_id == "speed" then
        ([ $it.parts[] | select(.r == "val") ] | .[0].t // "") as $raw_v |
        if ($raw_v | contains("tok/s")) then
          $it.parts
        elif $raw_v != "" then
          ($raw_v | gsub(" ?tok/s$"; "") | sub("t/s$"; "")) as $num |
          if (("\($L.speed)\($num)t/s" | disp_len) <= $budget) then [{t: $L.speed, r: "lbl"}, {t: "\($num)t/s", r: "val"}]
          elif ($is_zh | not) and (("Spd \($num)t/s" | disp_len) <= $budget) then [{t: "Spd ", r: "lbl"}, {t: "\($num)t/s", r: "val"}]
          elif ($is_zh | not) and (("Sp \($num)t/s" | disp_len) <= $budget) then [{t: "Sp ", r: "lbl"}, {t: "\($num)t/s", r: "val"}]
          elif ($is_zh | not) and (("Spd \($num)" | disp_len) <= $budget) then [{t: "Spd ", r: "lbl"}, {t: $num, r: "val"}]
          elif $is_zh and (("速 \($num)t/s" | disp_len) <= $budget) then [{t: "速 ", r: "lbl"}, {t: "\($num)t/s", r: "val"}]
          elif $is_zh and (("速 \($num)" | disp_len) <= $budget) then [{t: "速 ", r: "lbl"}, {t: $num, r: "val"}]
          else $it.parts end
        else
          if (("\($L.speed)--" | disp_len) <= $budget) then [{t: $L.speed, r: "lbl"}, {t: "--", r: "lbl"}]
          elif ($is_zh | not) and (("Spd --" | disp_len) <= $budget) then [{t: "Spd ", r: "lbl"}, {t: "--", r: "lbl"}]
          else $it.parts end
        end
      elif $it.cap_id == "cache" then
        ([ $it.parts[] | select(.r == "lbl" and .t == $L.live_tag) ] | length) as $has_live |
        ([ $it.parts[] | select(.r == "val") ] | .[0].t // "") as $val |
        ([ $it.parts[] | select(.r == "acc") ]) as $accs |
        ([$accs[] | .t] | join("")) as $acc_t |
        if $has_live > 0 then
          $it.parts
        elif $val != "" then
          if (("\($L.cache)\($val)\($acc_t)" | disp_len) <= $budget) then ([{t: $L.cache, r: "lbl"}, {t: $val, r: "val"}] + $accs)
          elif ($is_zh | not) and (("Cch \($val)\($acc_t)" | disp_len) <= $budget) then ([{t: "Cch ", r: "lbl"}, {t: $val, r: "val"}] + $accs)
          elif $is_zh and (("缓 \($val)\($acc_t)" | disp_len) <= $budget) then ([{t: "缓 ", r: "lbl"}, {t: $val, r: "val"}] + $accs)
          else $it.parts end
        else
          if (("\($L.cache)--" | disp_len) <= $budget) then [{t: $L.cache, r: "lbl"}, {t: "--", r: "lbl"}]
          elif ($is_zh | not) and (("Cch --" | disp_len) <= $budget) then [{t: "Cch ", r: "lbl"}, {t: "--", r: "lbl"}]
          else $it.parts end
        end
      elif $it.cap_id == "sessions" and $it.icon == "◆" and (($it.parts | length) <= 2) and (($it.parts[0].t // "") != $L.session) then
        ([ $it.parts[] | select(.r == "val") ] | .[0].t // "") as $val |
        if ($val != "") and (("\($L.burn)\($val)" | disp_len) <= $budget) then
          [{t: $L.burn, r: "lbl"}, {t: $val, r: "val"}]
        else $it.parts end
      elif $it.cap_id == "gemini" and (($it.parts | length) >= 2) and ($it.parts[0].r == "lbl") and (($it.parts[0].t == "G ") or ($it.parts[0].t == "Gem ")) then
        ([$it.parts[1:][] | .t] | join("")) as $rest |
        if (("Gemini \($rest)" | disp_len) <= $budget) then ([{t: "Gemini ", r: "lbl"}] + $it.parts[1:])
        elif (("Gem \($rest)" | disp_len) <= $budget) then ([{t: "Gem ", r: "lbl"}] + $it.parts[1:])
        else $it.parts end
      elif $it.cap_id == "claude" and (($it.parts | length) >= 2) and ($it.parts[0].r == "lbl") and (($it.parts[0].t == "Cl ") or ($it.parts[0].t == "Cla ")) then
        ([$it.parts[1:][] | .t] | join("")) as $rest |
        if (("Claude \($rest)" | disp_len) <= $budget) then ([{t: "Claude ", r: "lbl"}] + $it.parts[1:])
        elif (("Cla \($rest)" | disp_len) <= $budget) then ([{t: "Cla ", r: "lbl"}] + $it.parts[1:])
        else $it.parts end
      elif $it.cap_id == "gcp" and (($it.parts | length) >= 2) and ($it.parts[0].r == "lbl") and ($it.parts[0].t == "G ") then
        ([$it.parts[1:][] | .t] | join("")) as $rest |
        if (("GCP \($rest)" | disp_len) <= $budget) then ([{t: "GCP ", r: "lbl"}] + $it.parts[1:])
        else $it.parts end
      elif $it.cap_id == "gcp_burn" and (($it.parts | length) >= 1) and ($it.parts[0].r == "lbl") and (($it.parts[0].t == "") or ($it.parts[0].t == "Σ ")) then
        ([$it.parts[1:][] | .t] | join("")) as $rest |
        if $it.parts[0].t == "" then
          if (("GCPΣ \($rest)" | disp_len) <= $budget) then ([{t: "GCPΣ ", r: "lbl"}] + $it.parts[1:])
          elif (("Σ \($rest)" | disp_len) <= $budget) then ([{t: "Σ ", r: "lbl"}] + $it.parts[1:])
          else $it.parts end
        else
          if (("GCPΣ \($rest)" | disp_len) <= $budget) then ([{t: "GCPΣ ", r: "lbl"}] + $it.parts[1:])
          else $it.parts end
        end
      else $it.parts end
    ) as $new_parts |
    ($it + {parts: $new_parts, pad: 0}) as $cand |
    ($box_w - cap_width($cand; $style)) as $new_pad |
    if $new_pad >= 0 then ($cand + {pad: $new_pad}) else $it end;

  def pack_matrix_rows($items; $max_w; $do_wrap; $sep_w; $wide_style; $narrow_style; $expand_w):
    if ($items | length) < 5 or ($do_wrap | not) or $max_w <= 0 then
      {mode: "flow", rows: pack_rows($items; $max_w; $do_wrap; $sep_w; $wide_style)}
    else
      ((($items | length) + 1) / 2 | floor) as $cols2 |
      pair_quota_col4($items) as $m2_items |
      (if $wide_style == "minimal" then 3 else $sep_w end) as $sep2 |
      pack_grid($m2_items; $cols2; $max_w; $sep2; $wide_style; true) as $g2 |
      if $g2 != null then
        {mode: "2x4", rows: [ $g2[] | [ .[] | fit_cell_to_budget(.; $wide_style) ] ]}
      else
        {mode: "flow", rows: pack_rows($items; $max_w; $do_wrap; $sep_w; $wide_style)}
      end
    end;'
fi

if [[ "$stdin_payload" == *'"quota"'* ]]; then
    JQ_STDIN_QUOTA='
  def q_pct($o):
    if ($o | type) == "object" and ($o.remaining_fraction | type) == "number" then
      (($o.remaining_fraction * 100) | if . < 0 then 0 elif . > 100 then 100 else . end)
    else null end;
  def q_reset_ep($o; $now):
    if ($o | type) != "object" then null
    elif ($o.reset_in_seconds | type) == "number" then
      (if $o.reset_in_seconds <= 0 then 0 else ($now + ($o.reset_in_seconds | floor)) end)
    elif ($o.reset_time | type) == "string" then
      ($o.reset_time | iso_epoch)
    else null end;'
    JQ_STDIN_QUOTA_VARS='
  ($in.quota // null) as $in_q |
  (($in_q | type) == "object" and (($in_q["gemini-5h"] | type) == "object" or ($in_q["gemini-weekly"] | type) == "object" or ($in_q["3p-5h"] | type) == "object" or ($in_q["3p-weekly"] | type) == "object")) as $has_in_q |
  q_pct($in_q["gemini-5h"]) as $in_pro5 |
  q_pct($in_q["gemini-weekly"]) as $in_prowk |
  q_pct($in_q["3p-5h"]) as $in_cla5 |
  q_pct($in_q["3p-weekly"]) as $in_cla |
  q_reset_ep($in_q["gemini-5h"]; $now_ts) as $in_reset_ep |'
else
    JQ_STDIN_QUOTA=''
    JQ_STDIN_QUOTA_VARS='
  false as $has_in_q |
  null as $in_pro5 |
  null as $in_prowk |
  null as $in_cla5 |
  null as $in_cla |
  null as $in_reset_ep |'
fi

if [[ "$stdin_payload" == *'"current_usage"'* ]]; then
    JQ_CACHE_HIT='
  ((($in.context_window | as_obj).current_usage) // null) as $cur_u |
  (
    if $last_tok != null then (($last_tok.cr / ($last_tok.inp + $last_tok.cr)) * 100)
    elif ($cur_u | type) == "object" then
      (($cur_u.input_tokens // 0) + ($cur_u.cache_read_input_tokens // 0) + ($cur_u.cache_creation_input_tokens // 0)) as $cu_den |
      if $cu_den > 0 then ((($cur_u.cache_read_input_tokens // 0) / $cu_den) * 100) else null end
    else null end
  ) as $cache_hit |'
else
    JQ_CACHE_HIT='
  (if $last_tok != null then (($last_tok.cr / ($last_tok.inp + $last_tok.cr)) * 100) else null end) as $cache_hit |'
fi

JQ_FILTER="${JQ_DISP_LEN}${JQ_COL_HELPERS}"'
  def rst: "\u001b[0m";
  def safe_obj: (try fromjson catch {}) | if type == "object" then . else {} end;
  def as_obj: if type == "object" then . else {} end;
  def iso_epoch:
    if type != "string" then null
    else
      (try capture("^(?<base>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.[0-9]+)?(?<tz>Z|[+-][0-9]{2}:[0-9]{2})?$") catch null) as $m |
      if $m == null then null
      else
        (($m.base + "Z") | fromdateiso8601? // null) as $base_ep |
        if $base_ep == null then null
        elif ($m.tz == null or $m.tz == "" or $m.tz == "Z") then $base_ep
        else
          ($m.tz[0:1]) as $sgn |
          ((($m.tz[1:2] | tonumber) * 10) + ($m.tz[2:3] | tonumber)) as $hh |
          ((($m.tz[4:5] | tonumber) * 10) + ($m.tz[5:6] | tonumber)) as $mm |
          (($hh * 3600) + ($mm * 60)) as $off |
          if $sgn == "+" then ($base_ep - $off) else ($base_ep + $off) end
        end
      end
    end;
  def fmt1:
    (((. * 10) | round) / 10) as $v |
    ($v | tostring) as $s |
    if ($s | contains(".")) then $s else "\($s).0" end;
  def fmt2:
    (((. * 100) | round)) as $c |
    (($c / 100) | floor) as $w |
    ($c - ($w * 100)) as $f |
    "\($w)." + (if $f < 10 then "0\($f)" else "\($f)" end);
  def pct_str($v; $short):
    if $short then "\($v | round)" else ($v | fmt1) end;
  def quota_str($v; $prec; $tight):
    if $prec == "int" or $tight then "\($v | round)"
    elif $prec == "1dp" then ($v | fmt1)
    else ($v | fmt2) end;
  def fmt_tok($n):
    if $n >= 1000000 then "\(($n / 1000000) | fmt1)M"
    elif $n >= 1000 then "\(($n / 1000) | round)K"
    else "\($n)" end;
'"${JQ_STDIN_QUOTA}"'
  def bar6($pct):
    (($pct / 16.6667) | round) as $r |
    (if $r < 0 then 0 elif $r > 6 then 6 else $r end) as $f |
    (("■■■■■■"[0:$f]) + ("□□□□□□"[0:(6 - $f)]));
  def ring($pct):
    if $pct >= 88 then "●"
    elif $pct >= 63 then "◕"
    elif $pct >= 38 then "◑"
    elif $pct >= 13 then "◔"
    else "○" end;

  def row_token_to_slot($tok):
    ({
      "blue": "ctx",
      "green": "ok",
      "yellow": "warn",
      "red": "alert",
      "slate": "base",
      "muted": "muted"
    }[$tok] // "base");

  def slot_style($pal; $slot; $c16):
    if $slot == "ctx" then [$pal.ctx_bg, $pal.ctx_fg, $pal.ctx_acc, $c16.context, ($pal.ctx_gbg // $pal.ctx_bg), ($pal.ctx_glbl // $pal.glass_lbl), ($pal.ctx_gval // $pal.glass_val), "84;108;150"]
    elif $slot == "ok" then [$pal.ok_bg, $pal.ok_fg, $pal.ok_acc, $c16.ok, ($pal.ok_gbg // $pal.ok_bg), ($pal.ok_glbl // $pal.glass_lbl), ($pal.ok_gval // $pal.glass_val), "78;132;98"]
    elif $slot == "warn" then [$pal.warn_bg, $pal.warn_fg, $pal.warn_acc, $c16.warn, ($pal.warn_gbg // $pal.warn_bg), ($pal.warn_glbl // $pal.glass_lbl), ($pal.warn_gval // $pal.glass_val), "158;134;72"]
    elif $slot == "alert" then [$pal.alert_bg, $pal.alert_fg, $pal.alert_acc, $c16.alert, ($pal.alert_gbg // $pal.alert_bg), ($pal.alert_glbl // $pal.glass_lbl), ($pal.alert_gval // $pal.glass_val), "162;82;84"]
    elif $slot == "muted" then [$pal.muted_bg, $pal.muted_fg, $pal.muted_acc, $c16.muted, ($pal.muted_gbg // $pal.muted_bg), ($pal.muted_glbl // $pal.glass_lbl), ($pal.muted_gval // $pal.glass_val), "92;99;112"]
    else [$pal.base_bg, $pal.base_fg, $pal.base_acc, "", ($pal.base_gbg // $pal.base_bg), ($pal.base_glbl // $pal.glass_lbl), ($pal.base_gval // $pal.glass_val), "84;108;150"]
    end;

  def repeat_str($ch; $n):
    if $n <= 0 then "" else ($ch * $n) end;

  def item_plain($it):
    (if $it.icon != "" then "\($it.icon) " else "" end) + ($it.parts | map(.t) | join(""));

  def cap_width($it; $style):
    (item_plain($it) | disp_len) + ($it.pad // 0) + (if $style == "minimal" then 0 elif $style == "ghost" then 2 else 4 end);
'"${JQ_RENDER_CAP}"'

  def pack_rows($items; $max_w; $do_wrap; $sep_w; $style):
    if ($items | length) == 0 then []
    elif ($do_wrap | not) or $max_w <= 0 then [$items]
    else
      reduce $items[] as $it (
        {rows: [], cur: [], cur_w: 0};
        (cap_width($it; $style)) as $iw |
        if (.cur | length) == 0 then
          .cur = [$it] | .cur_w = $iw
        elif (.cur_w + $sep_w + $iw) <= $max_w then
          .cur += [$it] | .cur_w = (.cur_w + $sep_w + $iw)
        else
          .rows += [.cur] | .cur = [$it] | .cur_w = $iw
        end
      ) | (.rows + (if (.cur | length) > 0 then [.cur] else [] end))
    end;

  def expand_col_ws($col_ws; $max_w; $sep_w):
    (($col_ws | add) + ((($col_ws | length) - 1) * $sep_w)) as $cur_w |
    ($max_w - $cur_w) as $extra |
    if $extra <= 0 or (($col_ws | length) == 0) then $col_ws
    else
      reduce range(0; $extra) as $_ (
        $col_ws;
        min as $m | (indices($m) | .[0]) as $mi | .[$mi] += 1
      )
    end;

  def pack_grid_with_floors($items; $cols; $max_w; $sep_w; $style; $expand_w; $floor_ws):
    ((($items | length) + $cols - 1) / $cols | floor) as $nrows |
    [range(0; $nrows) as $r | $items[($r * $cols):(($r + 1) * $cols)]] as $grows |
    [
      range(0; $cols) as $c |
      ([range(0; $nrows) as $r | if $c < ($grows[$r] | length) then cap_width($grows[$r][$c]; $style) else 0 end] | max)
    ] as $nat_ws |
    [
      range(0; $cols) as $c |
      (if ($c < ($floor_ws | length)) and ($floor_ws[$c] > $nat_ws[$c]) then $floor_ws[$c] else $nat_ws[$c] end)
    ] as $raw_ws |
    (($raw_ws | add) + (($cols - 1) * $sep_w)) as $total_w |
    if $total_w <= $max_w then
      (if $expand_w then expand_col_ws($raw_ws; $max_w; $sep_w) else $raw_ws end) as $col_ws |
      [
        $grows[] as $gr |
        [range(0; ($gr | length)) as $c | $gr[$c] + {pad: ($col_ws[$c] - cap_width($gr[$c]; $style))}]
      ]
    elif ($floor_ws | length) > 0 then
      (($nat_ws | add) + (($cols - 1) * $sep_w)) as $nat_total |
      if $nat_total <= $max_w then
        (if $expand_w then expand_col_ws($nat_ws; $max_w; $sep_w) else $nat_ws end) as $col_ws |
        [
          $grows[] as $gr |
          [range(0; ($gr | length)) as $c | $gr[$c] + {pad: ($col_ws[$c] - cap_width($gr[$c]; $style))}]
        ]
      else null end
    else null end;

  def pack_grid($items; $cols; $max_w; $sep_w; $style; $expand_w):
    pack_grid_with_floors($items; $cols; $max_w; $sep_w; $style; $expand_w; []);
'"${JQ_MATRIX_PACK}"'

  ($in_raw | safe_obj) as $in |
  ($u_raw | safe_obj) as $u |
  ($c_raw | safe_obj) as $c |
  ($spd_raw | safe_obj) as $spd |
  ($cfg_raw | safe_obj) as $raw_cfg |

  ($raw_cfg.language // "en") as $lang |
  ($raw_cfg.style // "capsule") as $req_style |
  ($raw_cfg.narrow_style // "auto") as $narrow_style |
  ($raw_cfg.indicator // "ring") as $ind |
  ($raw_cfg.density // "auto") as $density |
  ($raw_cfg.secondary_metric // "burn") as $sec_metric |
  ($raw_cfg.theme // "google") as $theme |
  ($raw_cfg.color_mode // "row") as $color_mode |
  ($raw_cfg.quota_precision // "exact") as $q_prec |
  ($raw_cfg.row_colors | if type == "array" and length > 0 then . else ["blue", "blue", "blue", "blue"] end) as $row_colors |
  ($raw_cfg.capsule_colors | as_obj) as $cap_cols |
  ($raw_cfg.cloud | as_obj) as $cfg_cloud |
  (if ($raw_cfg.top_gap == false) then false else true end) as $top_gap |
  (if ($raw_cfg.line_gap == false) then false else true end) as $line_gap |
  (if $has_tc then $req_style else "minimal" end) as $eff_style |
  (if ($eff_style == "capsule" or $eff_style == "pill" or $eff_style == "powerline") then true else false end) as $wide_is_solid |
  (
    if ($has_tc | not) then "minimal"
    elif $narrow_style == "capsule" then "capsule"
    elif $narrow_style == "outline" then "outline"
    elif $wide_is_solid then "outline"
    else $eff_style
    end
  ) as $raw_narrow_style |
  (if ($raw_narrow_style == "capsule" or $raw_narrow_style == "pill" or $raw_narrow_style == "powerline") then true else false end) as $narrow_is_solid |
  (if ($line_gap | not) and $wide_is_solid then "outline" else $eff_style end) as $wide_matrix_style |
  (if ($line_gap | not) and $narrow_is_solid then "outline" else $raw_narrow_style end) as $narrow_matrix_style |
  (if ($raw_cfg.auto_wrap == false) then false else true end) as $auto_wrap |
  (($raw_cfg.max_width | if type == "number" and . > 0 then . else $term_cols end) - 2) as $eff_cols |
  ($density == "compact") as $use_compact |
  ($density == "auto") as $use_adaptive_2row |
  ($use_adaptive_2row and ($eff_cols >= 118)) as $wide_rich |
  ($use_adaptive_2row and ($eff_cols < 86)) as $narrow_4x2 |
  ($use_adaptive_2row and ($eff_cols <= 95)) as $short_pct |
  ($eff_cols < 86) as $tight_quota |
  (if $narrow_4x2 then $narrow_matrix_style elif $use_adaptive_2row then $wide_matrix_style else $eff_style end) as $probe_style |
  (if ($probe_style == "minimal") then " | " elif $wide_rich or ($narrow_4x2 and ($eff_cols >= 54)) then "  " elif ($use_compact or $use_adaptive_2row) then " " else "  " end) as $base_sep |
  ($base_sep | disp_len) as $base_sep_w |

  ($raw_cfg.modules | as_obj) as $m |
  (if ($m.context == false) then false else true end) as $m_ctx |
  (if ($m.cache == false) then false else true end) as $m_cache |
  (if ($m.speed == false) then false else true end) as $m_speed |
  (if ($m.quota == false) then false else true end) as $m_quota |
  (if ($m.sessions == false) then false else true end) as $m_sess |
  (if ($m.colab == false) then false else true end) as $m_colab |
  (if ($m.gce == false) then false else true end) as $m_gce |
  (if ($m.mailbox == true) then true else false end) as $m_mbox |
  (if ($m.freshness == false) then false else true end) as $m_fresh |

  ($raw_cfg.colors | as_obj) as $col |
  theme_palette($theme; $col) as $pal |
  {
    context: ansi16($col.context // "cyan"),
    ok: ansi16($col.ok // "green"),
    warn: ansi16($col.warn // "yellow"),
    alert: ansi16($col.alert // "red"),
    muted: ansi16($col.muted // "gray")
  } as $c16 |

  (now | floor) as $now_ts |
  # Live transcript metrics: cache hit %, TTL idle age, latest step speed (tok/s), and 60s GCP TPM/RPM
  ($raw_t_txt | split("\n") | map(select(length > 0) | try fromjson catch empty) | map(select(type == "object") | {
    idx: (.step_index // null),
    type: (.type // ""),
    status: (.status // ""),
    ts: (.created_at | iso_epoch),
    inp: (.input_tokens // 0),
    cr: (.cache_read_tokens // 0),
    out: (.output_tokens // 0)
  })) as $tsteps |
  ([ $tsteps[] | select(.type == "PLANNER_RESPONSE" and (.inp + .cr) > 0) ] | last) as $last_tok |
'"${JQ_CACHE_HIT}"'
  (if $last_tok != null and $last_tok.ts != null then ($now_ts - $last_tok.ts) else null end) as $cache_age |

  (
    [
      range(0; ($tsteps | length)) as $i |
      ($tsteps[$i]) as $s |
      select($s.type == "PLANNER_RESPONSE" and $s.status == "DONE" and ($s.out // 0) > 0 and $s.ts != null) |
      if ($i + 1) < ($tsteps | length) then
        ($tsteps[$i + 1]) as $nxt |
        if $nxt.type != "USER_INPUT" and $nxt.ts != null then
          ($nxt.ts - $s.ts) as $dt |
          if $dt >= 1 and $dt <= 300 then (($s.out / $dt) | round) else empty end
        elif ($spd.t_path // "") == $t_path and ($spd.step_index // -1) == ($s.idx // 0) and ($spd.tps // 0) > 0 then
          $spd.tps
        else empty end
      else
        ($t_mtime - $s.ts) as $dt |
        if $dt >= 1 and $dt <= 180 then (($s.out / $dt) | round)
        elif ($spd.t_path // "") == $t_path and ($spd.step_index // -1) == ($s.idx // 0) and ($spd.tps // 0) > 0 then $spd.tps
        else empty end
      end
    ] | last // null
  ) as $live_tps |

  ($in.context_window | as_obj) as $in_cw |
  ($in_cw.used_percentage // null) as $ctx |
'"${JQ_STDIN_QUOTA_VARS}"'
  ($u.sub_5h_reset_at_epoch // $u.pro_5h_reset_at_epoch // null) as $u_rst5 |
  ($u.sub_wk_reset_at_epoch // $u.pro_wk_reset_at_epoch // null) as $u_rstwk |
  ($u_rst5 != null and $u_rst5 > 0 and $now_ts >= ($u_rst5 + 60)) as $u_5h_exp |
  ($u_rstwk != null and $u_rstwk > 0 and $now_ts >= ($u_rstwk + 60)) as $u_wk_exp |
  ($u.sub_5h_pct // $u.pro_5h_pct // null) as $u_sub5_raw |
  ($u.sub_wk_pct // $u.pro_wk_pct // null) as $u_subwk_raw |
  (if $u_5h_exp and ($u_sub5_raw != null) then 100.0 else $u_sub5_raw end) as $u_pro5 |
  (if $u_wk_exp and ($u_subwk_raw != null) then 100.0 else $u_subwk_raw end) as $u_prowk |
  (if $u_5h_exp then 0 else $u_rst5 end) as $u_rst5_eff |
  (if $in_prowk != null then $in_prowk else $u_prowk end) as $prowk |
  (if $in_pro5 != null then $in_pro5 else $u_pro5 end) as $pro5_raw |
  (if ($prowk != null and $prowk <= 0) then 0.0 else $pro5_raw end) as $pro5 |
  (if $in_cla != null then $in_cla else ($u.claude_wk_pct // null) end) as $cla |
  (if $in_cla5 != null then $in_cla5 else ($u.claude_5h_pct // null) end) as $cla5_raw |
  (if ($cla != null and $cla <= 0) then 0.0 else $cla5_raw end) as $cla5 |
  (($cla5 != null and $cla5 < 99.9) or ($cla != null and $cla < 99.9)) as $cla_show |
  ($use_adaptive_2row and ($eff_cols < 100)) as $cla_tight |
  (if $cla_show then
    (if $cla_tight or $tight_quota or ($q_prec == "int") then
      (if $cla5 != null and $cla != null then "\($cla5 | round)·\($cla | round)%"
       elif $cla != null then "\($cla | round)%"
       else "\($cla5 | round)%" end)
     else
      (if $cla5 != null then "\(quota_str($cla5; $q_prec; false))%" else "" end) as $c5p |
      (if $cla != null then "\(quota_str($cla; $q_prec; false))%" else "" end) as $cwp |
      (if $c5p != "" and $cwp != "" then "\($c5p)·\($cwp)"
       elif $cwp != "" then $cwp
       else $c5p end)
     end)
   else "" end) as $cla_val |
  (if $cla5 != null and $cla != null then (if $cla5 < $cla then $cla5 else $cla end)
   elif $cla5 != null then $cla5
   else $cla end) as $cla_min |
  (
    if $has_in_q or $u_5h_exp or $u_wk_exp then
      if ($pro5 != null and $pro5 < 20) or ($prowk != null and $prowk < 20) then "WARN_SUB"
      else "GREEN" end
    elif ($pro5 != null and $pro5 < 20) or ($prowk != null and $prowk < 20) then "WARN_SUB"
    else (($u.quota_gate // "") | if . == "WARN_PRO" then "WARN_SUB" else . end) end
  ) as $gate |
  ($u.sub_count // $u.pro_count // null) as $pc |
  ($u.gcp_count // null) as $gc |
  ($u.tokens_1h // null) as $tok1h |
  (if $in_reset_ep != null then $in_reset_ep else $u_rst5_eff end) as $reset_ep |
  ($c.colab_state // "") as $clb |
  ($c.cloud_ok // ($clb != "DEGRADED" and $clb != "")) as $cloud_ok |
  ($c.cloud_error_kind // (if (($c.error // "") | test("RATE_LIMIT|rateLimit"; "i")) then "rate_limit" elif (($c.error // "") | test("TIMED OUT|TIMEOUT"; "i")) then "timeout" else "" end)) as $err_kind |
  ($c.idle_remaining_seconds // null) as $idle |
  ($c.gce_running_count // null) as $gce |
  ($c.mailbox_tasks_count // null) as $mt |
  ($c.mailbox_failed_count // null) as $mf |
  ($c.mailbox_unverified_count // 0) as $mu |
  (($c.mailbox | as_obj).stale // false) as $m_stale |
  ($c.mailbox_done_count // 0) as $md |
  ($c.adc_ok) as $adc_ok |
  ($u.pty_fetched_epoch // (if $u_mt > 0 then $u_mt else 0 end)) as $pty_ep |
  (if $is_gcp_mode then 0 elif $has_in_q then 0 elif $pty_ep > 0 then ($now_ts - $pty_ep) else 999999 end) as $pty_age |
  (if $c_mt > 0 then ($now_ts - $c_mt) else 999999 end) as $c_age |
  (if $is_gcp_mode then
     (if ($clb == "NOT_CONFIGURED" or $clb == "") then 0 else $c_age end)
   elif ($clb == "NOT_CONFIGURED" or $clb == "") then $pty_age
   else ([ $pty_age, $c_age ] | max) end) as $max_age |
  ($c.colab_balance_cu // null) as $clb_cu |
  (if ($clb_cu | type) == "number" then ((($clb_cu * 10 | round) / 10) | tostring) else "" end) as $clb_cu_txt |
  ($c.gce_instances | if type == "array" then [ .[] | select(type == "object" and (((.status // "") | ascii_upcase) == "RUNNING" or ((.status // "") | ascii_upcase) == "STAGING")) ] | .[0] // null else null end) as $gce_first |
  (if $gce_first != null then ($gce_first.created_at | iso_epoch) else null end) as $gce_ep |
  (if $gce_ep != null and $now_ts >= $gce_ep then ($now_ts - $gce_ep) else null end) as $gce_up_s |
  (if $gce_up_s == null then "" elif $gce_up_s >= 3600 then "\(($gce_up_s / 3600) | floor)h\(((($gce_up_s % 3600) / 60) | floor) | tostring | if length == 1 then "0" + . else . end)m" else "\(($gce_up_s / 60) | floor)m" end) as $gce_up_txt |
  ($gce_first != null and ((($gce_first.provisioning_model // "") | ascii_upcase) == "SPOT")) as $gce_spot |
  ($gcp_win_rpm) as $gcp_rpm_60 |
  ($gcp_win_tpm) as $gcp_tpm_60 |
  (fmt_tok($gcp_tpm_60)) as $gcp_tpm_txt |
  ([($gc // 0), $gcp_win_cids, 1] | max) as $gcp_procs |
  ($gcp_env_proj | if type == "string" and . != "" and . != "your-gcp-project" then . else "" end) as $gcp_env_proj_c |
  (($cfg_cloud.gcp_quota_project // "") | if type == "string" and . != "" and . != "your-gcp-project" then . else "" end) as $cfg_quota_proj_c |
  (($cfg_cloud.gcp_quota_project_name // "") | if type == "string" and . != "" then . else "" end) as $cfg_quota_name_c |
  (($cfg_cloud.gcp_project // "") | if type == "string" and . != "" and . != "your-gcp-project" then . else "" end) as $gcp_cfg_proj_c |
  ([$adc_quota_proj, (($u.channels | as_obj).quota_project // ""), ($c.adc_project_id // "")] | map(select(type == "string" and . != "" and . != "your-gcp-project")) | .[0] // "") as $adc_quota_proj_c |
  ($gcp_env_proj_c != "" and (
    ($cfg_quota_proj_c != "" and $gcp_env_proj_c != $cfg_quota_proj_c) or
    ($cfg_quota_proj_c == "" and $adc_quota_proj_c != "" and $gcp_env_proj_c != $adc_quota_proj_c) or
    ($cfg_quota_proj_c == "" and $adc_quota_proj_c == "" and $gcp_cfg_proj_c != "" and $gcp_env_proj_c != $gcp_cfg_proj_c)
  )) as $gcp_proj_mismatch |
  ([$gcp_env_proj_c, $cfg_quota_proj_c, $adc_quota_proj_c, $gcp_cfg_proj_c] | map(select(type == "string" and . != "" and . != "your-gcp-project")) | .[0] // "") as $gcp_proj |
  (
    if $cfg_quota_name_c != "" then $cfg_quota_name_c
    elif (($c.adc_project_name // "") != "") and ((($c.adc_project_id // "") == "") or ($c.adc_project_id == $gcp_proj)) then $c.adc_project_name
    else $gcp_proj end
  ) as $gcp_proj_disp |
  (if ($gcp_proj_disp | length) > 14 then "\($gcp_proj_disp[0:13])…" else $gcp_proj_disp end) as $gcp_proj_short |
  ($gcp_tpm_warn_env // ($cfg_cloud.gcp_tpm_warn | if type == "number" and . > 0 then . else null end) // 1000000) as $eff_tpm_warn |
  ($gcp_tpm_alert_env // ($cfg_cloud.gcp_tpm_alert | if type == "number" and . > 0 then . else null end) // 2000000) as $eff_tpm_alert |
  ($gcp_rpm_warn_env // ($cfg_cloud.gcp_rpm_warn | if type == "number" and . > 0 then . else null end) // 12) as $eff_rpm_warn |
  ($gcp_rpm_alert_env // ($cfg_cloud.gcp_rpm_alert | if type == "number" and . > 0 then . else null end) // 20) as $eff_rpm_alert |
  (
    if $adc_ok == false then ["▲", "alert", true]
    elif ($gcp_tpm_60 >= $eff_tpm_alert) or ($gcp_rpm_60 >= $eff_rpm_alert) then ["▲", "alert", true]
    elif ($gcp_tpm_60 >= $eff_tpm_warn) or ($gcp_rpm_60 >= $eff_rpm_warn) then ["▲", "warn", true]
    elif ($gcp_tpm_60 == 0 and $gcp_rpm_60 == 0) then ["○", "base", false]
    else ["●", "base", false] end
  ) as $gcp_meta |
  ((($u.burn | as_obj).by_channel | as_obj).gcp | as_obj) as $gcp_ch |
  ($gcp_ch.tokens_1h // 0) as $gcp_b1h |
  ($gcp_ch.tokens_24h // 0) as $gcp_b24h |
  "\(fmt_tok($gcp_b1h))/\(fmt_tok($gcp_b24h))" as $gcp_b_txt |

'

JQ_COMPACT='
    [] |
    (
      if $m_ctx then
        if $ctx != null then
          (($ctx | round)) as $cp |
          (if $cp >= 90 then "alert" elif $cp >= 75 then "warn" else "ctx" end) as $cs |
          [
            (if $ind == "ring" then ring($cp) else "" end),
            ([{t: $L.ctx, r: "lbl"}, {t: "\($cp)%", r: "val"}] + (if $ind == "bar" then [{t: " \(bar6($cp))", r: "acc"}] else [] end)),
            $cs
          ]
        else
          ["◈", [{t: "Faiz", r: "val"}], "ctx"]
        end
      else null end
    ) as $c1 |
    (
      ($c1 // ["●", [], "ctx"]) as $base1 |
      (
        $base1[1] +
        (if $m_cache and ($cache_hit != null) then
          (if ($base1[1] | length) > 0 then [{t: "·", r: "lbl"}] else [] end) +
          [{t: $L.c, r: "lbl"}, {t: "\($cache_hit | round)%", r: "val"}] +
          (if ($cache_age != null and $cache_age >= 240) then [{t: "!", r: "acc"}] else [] end)
         else [] end) +
        (if $m_speed and ($live_tps != null) and ($live_tps > 0) then
          [{t: "·", r: "lbl"}, {t: "\($live_tps)", r: "val"}, {t: "t/s", r: "lbl"}]
         else [] end)
      ) as $p1_parts |
      if ($p1_parts | length) > 0 then . + [{cap_id: "context", icon: $base1[0], parts: $p1_parts, slot: $base1[2], tint: ($base1[2] != "ctx")}] else . end
    ) |
    (
      if $m_quota then
        if $is_gcp_mode then
          (
            if $adc_ok == false then
              [{t: "GCP ", r: "lbl"}, {t: "!ADC", r: "acc"}]
            elif ($gcp_tpm_60 == 0 and $gcp_rpm_60 == 0) then
              [{t: "GCP ", r: "lbl"}, {t: "Idle·\($gcp_procs)p", r: "val"}]
            else
              [{t: "GCP ", r: "lbl"}, {t: "\($gcp_tpm_txt)·\($gcp_rpm_60)r·\($gcp_procs)p", r: (if $gcp_meta[2] then "acc" else "val" end)}]
            end
          ) as $p2_gcp |
          . + [{cap_id: "gcp", icon: $gcp_meta[0], parts: $p2_gcp, slot: $gcp_meta[1], tint: $gcp_meta[2]}]
        elif $pro5 != null or $prowk != null or $cla5 != null or $cla != null then
          (
            [{t: "Gem ", r: "lbl"}, {t: "\(if $pro5 != null then quota_str($pro5; $q_prec; $tight_quota) else "--" end)/\(if $prowk != null then quota_str($prowk; $q_prec; $tight_quota) else "--" end)%", r: "val"}] +
            (if $gate == "WARN_SUB" then [{t: $L.warn_sub_c, r: "acc"}] else [] end) +
            (if $cla_show then
              [{t: "·", r: "lbl"}, {t: (if ($cla_min != null and $cla_min < 20) then "▲" else "Cla " end), r: (if ($cla_min != null and $cla_min < 20) then "acc" else "lbl" end)}, {t: $cla_val, r: "val"}]
             else [] end)
          ) as $p2_parts |
          (
            if $gate == "WARN_SUB" or ($pro5 != null and $pro5 < 20) or ($cla_show and $cla_min != null and $cla_min < 20) then "alert"
            elif ($pro5 != null and $pro5 < 40) or ($cla_show and $cla_min != null and $cla_min < 40) then "warn"
            else "base" end
          ) as $q_slot |
          . + [{cap_id: "gemini", icon: (if $ind == "ring" and $pro5 != null then ring($pro5) else "" end), parts: $p2_parts, slot: $q_slot, tint: ($q_slot != "base")}]
        else
          . + [{cap_id: "gemini", icon: "○", parts: [{t: $L.sync, r: "lbl"}], slot: "muted", tint: false}]
        end
      else . end
    ) |
    (
      (if $m_sess and ($pc != null) then [{t: "\($pc)·\($gc // 0)", r: "val"}] else [] end) +
      (if $m_colab and ($clb != "") and ($clb != "NOT_CONFIGURED") then
        (if ($m_sess and ($pc != null)) then [{t: "·", r: "lbl"}] else [] end) +
        (if $clb == "ONLINE" then [{t: "Colab ", r: "lbl"}, {t: ((if $idle != null then "\(($idle / 60) | floor)m" else "ON" end) + (if $clb_cu_txt != "" then "·CU\($clb_cu_txt)" else "" end)), r: "val"}]
         elif $clb == "STOPPED" then [{t: "Colab ", r: "lbl"}, {t: "OFF", r: "lbl"}]
         elif $clb == "STALE_OFFLINE" then [{t: "Colab!", r: "acc"}]
         elif $clb == "DEGRADED" then [{t: (if $err_kind == "rate_limit" then "Colab LIM" else "Colab ERR" end), r: "acc"}]
         else [{t: "Colab \($clb)", r: "acc"}] end)
       else [] end) +
      (if $m_gce and (($gce // 0) > 0) then
        (if (($m_sess and ($pc != null)) or ($m_colab and ($clb != "") and ($clb != "NOT_CONFIGURED"))) then [{t: "·", r: "lbl"}] else [] end) +
        [{t: "GCE \($gce)\(if $gce_spot then "·S" else "" end)\(if $gce_up_txt != "" then "(\($gce_up_txt))" else "" end)", r: "acc"}]
       else [] end) +
      (if $m_mbox and ($mt != null) and ($clb != "NOT_CONFIGURED") then
        (if (($m_sess and ($pc != null)) or ($m_colab and ($clb != "") and ($clb != "NOT_CONFIGURED")) or ($m_gce and (($gce // 0) > 0))) then [{t: "·", r: "lbl"}] else [] end) +
        (if $m_stale and ($mt == 0) and ($mf == 0) and ($md == 0) then [{t: "Q!", r: "acc"}]
         elif ($mf // 0) > 0 or $mu > 0 then [{t: "Q\($mt) ", r: "lbl"}, {t: "\(if ($mf // 0) > 0 then "\($mf)F" else "" end)\(if $mu > 0 then "\($mu)U" else "" end)", r: "acc"}]
         else [{t: "Q", r: "lbl"}, {t: "\($mt)", r: "val"}] end)
       else [] end) +
      (if $m_fresh and ($max_age >= 120 or (($cloud_ok | not) and ($clb == "DEGRADED"))) then
        [{t: "·", r: "lbl"}, {t: (
          if $max_age >= 999999 then "no-cache"
          elif ($cloud_ok | not) and ($clb == "DEGRADED") then (if $err_kind == "rate_limit" then "rc" else "deg" end)
          elif $max_age < 3600 then "\(($max_age / 60) | floor)m"
          else "\(($max_age / 3600) | floor)h" end
        ), r: "lbl"}]
       else [] end)
    ) as $p3_parts |
    (
      if ($m_mbox and (($mf // 0) > 0)) or ($m_gce and (($gce // 0) > 0)) or $clb == "STALE_OFFLINE" then ["▲", "alert", true]
      elif ($clb == "DEGRADED" or ($m_mbox and ($mu > 0 or $m_stale))) then ["▲", "warn", true]
      elif $clb == "ONLINE" then ["●", "ok", false]
      else ["·", "base", false] end
    ) as $p3_meta |
    (if ($p3_parts | length) > 0 then . + [{cap_id: "colab", icon: $p3_meta[0], parts: $p3_parts, slot: $p3_meta[1], tint: $p3_meta[2]}] else . end)
'

JQ_MAIN='
  def main_items($split_rich; $full_lbl):
  ($wide_rich or $split_rich) as $rich_metrics |
  ($use_adaptive_2row and ($eff_cols <= 95) and ($split_rich | not)) as $short_pct |
  ($eff_cols < 66 or ($eff_cols < 86 and ($split_rich | not))) as $tight_quota |
  {
    cap_id: "gcp",
    icon: $gcp_meta[0],
    parts: (
      if $adc_ok == false then
        (if ($narrow_4x2 and ($split_rich | not) and ($full_lbl | not)) then
          [{t: "GCP ", r: "lbl"}, {t: "!ADC", r: "acc"}]
         else
          [{t: "GCP ", r: "lbl"}, {t: "!ADC · \($gcp_procs)p", r: "acc"}]
         end)
      elif ($gcp_tpm_60 == 0 and $gcp_rpm_60 == 0) then
        (if ($narrow_4x2 and ($split_rich | not) and ($full_lbl | not)) then
          [{t: "GCP ", r: "lbl"}, {t: "Idle·\($gcp_procs)p", r: "val"}]
         else
          [{t: "GCP ", r: "lbl"}, {t: "Idle · \($gcp_procs)p", r: "val"}]
         end)
      elif ($narrow_4x2 and ($split_rich | not) and ($full_lbl | not)) then
        [{t: "GCP ", r: "lbl"}, {t: "\($gcp_tpm_txt)·\($gcp_rpm_60)r", r: (if $gcp_meta[2] then "acc" else "val" end)}]
      else
        [{t: "GCP ", r: "lbl"}, {t: "\($gcp_tpm_txt)·\($gcp_rpm_60)r · \($gcp_procs)p", r: (if $gcp_meta[2] then "acc" else "val" end)}]
      end
    ),
    slot: $gcp_meta[1],
    tint: $gcp_meta[2]
  } as $gcp_pill |
  {
    cap_id: "gcp_burn",
    icon: (if $gcp_proj_mismatch then "▲" else "◆" end),
    parts: (
      if $gcp_proj_mismatch then
        [{t: "!proj ", r: "acc"}, {t: $gcp_b_txt, r: "val"}]
      elif ($rich_metrics or ($full_lbl and ($eff_cols >= 74))) and $gcp_proj_short != "" then
        [{t: "\($gcp_proj_short) ", r: "lbl"}, {t: $gcp_b_txt, r: "val"}]
      else
        [{t: "GCPΣ ", r: "lbl"}, {t: $gcp_b_txt, r: "val"}]
      end
    ),
    slot: (if $gcp_proj_mismatch then "warn" else "base" end),
    tint: $gcp_proj_mismatch
  } as $gcp_burn_pill |
  [] |
  if $m_ctx then
    if $ctx != null then
      (($ctx | round)) as $cp |
      (if $cp >= 90 then "alert" elif $cp >= 75 then "warn" else "ctx" end) as $ctx_slot |
      (if ($ind == "bar") or $rich_metrics then
        [{t: (if ($rich_metrics or $full_lbl) then $L.context else $L.ctx end), r: "lbl"}, {t: "\($cp)% ", r: "val"}, {t: bar6($cp), r: "acc"}]
       else
        [{t: (if $full_lbl then $L.context else $L.ctx end), r: "lbl"}, {t: "\($cp)%", r: "val"}]
       end) as $c_parts |
      . + [{cap_id: "context", icon: (if $ind == "ring" then ring($cp) else "" end), parts: $c_parts, slot: $ctx_slot, tint: ($cp >= 75)}]
    else
      . + [{cap_id: "context", icon: "◈", parts: [{t: "Faiz", r: "val"}], slot: "ctx", tint: false}]
    end
  else . end |

  if $m_cache and ($cache_hit != null) then
    (
      if ($cache_age != null and $cache_age >= 240) then
        ["alert", $L.cold, true]
      elif ($cache_age != null and $cache_age >= 180) then
        ["warn", " 3m!", true]
      elif $cache_hit < 50 then
        ["warn", "", true]
      else
        ["ok", "", false]
      end
    ) as $cmeta |
    . + [{
      cap_id: "cache",
      icon: (if $ind == "ring" then ring($cache_hit) else "●" end),
      parts: (
        [{t: $L.cache, r: "lbl"}, {t: "\(pct_str($cache_hit; $short_pct))%", r: "val"}] +
        (if $cmeta[1] != "" then [{t: $cmeta[1], r: "acc"}]
         elif $rich_metrics and ($cache_age != null) then [{t: $L.live_tag, r: "lbl"}]
         else [] end)
      ),
      slot: $cmeta[0],
      tint: $cmeta[2]
    }]
  elif $m_cache and $use_adaptive_2row and ($ctx != null) then
    . + [{
      cap_id: "cache",
      icon: "○",
      parts: [{t: $L.cache, r: "lbl"}, {t: "--", r: "lbl"}],
      slot: "muted",
      tint: false
    }]
  else . end |

  if $m_speed and ($live_tps != null) and ($live_tps > 0) then
    (if $live_tps < 10 then ["alert", true] elif $live_tps < 25 then ["warn", true] else ["ok", false] end) as $smeta |
    . + [{
      cap_id: "speed",
      icon: "▸",
      parts: (if $rich_metrics then
                [{t: $L.speed, r: "lbl"}, {t: "\($live_tps) tok/s", r: "val"}]
              elif ($narrow_4x2 and ($split_rich | not) and ($full_lbl | not)) then
                [{t: "\($live_tps)t/s", r: "val"}]
              elif $use_adaptive_2row then
                [{t: $L.speed, r: "lbl"}, {t: "\($live_tps)t/s", r: "val"}]
              else
                [{t: "\($live_tps)", r: "val"}, {t: "t/s", r: "lbl"}]
              end),
      slot: $smeta[0],
      tint: $smeta[1]
    }]
  elif $m_speed and $use_adaptive_2row and ($ctx != null) then
    . + [{
      cap_id: "speed",
      icon: "▸",
      parts: (if ($narrow_4x2 and ($split_rich | not) and ($full_lbl | not)) then [{t: "--", r: "lbl"}] else [{t: $L.speed, r: "lbl"}, {t: "--", r: "lbl"}] end),
      slot: "muted",
      tint: false
    }]
  else . end |

  if $m_quota then
    if $is_gcp_mode then
      . + [$gcp_pill]
    elif $pro5 != null or $prowk != null or $cla5 != null or $cla != null then
      ($use_adaptive_2row and ($rich_metrics | not) and ($q_prec != "int")) as $compact_gem_lbl |
      (
        if $compact_gem_lbl then
          (if $pro5 != null then
            [{t: (if ($narrow_4x2 and ($eff_cols < 54)) then "Gem " else "Gemini " end), r: "lbl"}, {t: "\(quota_str($pro5; $q_prec; $tight_quota))%", r: "val"}]
           else [{t: (if ($narrow_4x2 and ($eff_cols < 54)) then "Gem " else "Gemini " end), r: "lbl"}, {t: "--", r: "val"}] end) +
          (if $prowk != null then [{t: "·", r: "lbl"}, {t: "\(quota_str($prowk; $q_prec; $tight_quota))%", r: "val"}] else [{t: "·--", r: "lbl"}] end)
        else
          (if $wide_rich and ($reset_ep != null) and ($reset_ep > 0) then
            (($reset_ep - $now_ts) as $grem |
             if $grem > 0 then
               (if $grem >= 3600 then
                  (($grem / 3600) | floor) as $grh |
                  ((($grem % 3600) / 60) | floor) as $grm |
                  "\($grh)h\(if $grm < 10 then "0" else "" end)\($grm)m"
                else "\(($grem / 60) | floor)m" end) as $grtxt |
               [{t: "(↻\($grtxt))", r: "lbl"}]
             else [] end)
           else [] end) as $g_rst |
          (if $pro5 != null then
            [{t: "Gemini ", r: "lbl"}, {t: "5h:\(quota_str($pro5; $q_prec; ($short_pct and $q_prec == "int")))%", r: "val"}] +
            $g_rst +
            (if $ind == "bar" then [{t: " \(bar6($pro5))", r: "acc"}] else [] end)
           else [{t: "Gemini ", r: "lbl"}, {t: "5h:--", r: "val"}] + $g_rst end) +
          (if $prowk != null then [{t: " · Wk:", r: "lbl"}, {t: "\(quota_str($prowk; $q_prec; ($short_pct and $q_prec == "int")))%", r: "val"}] else [{t: " · Wk:", r: "lbl"}, {t: "--", r: "val"}] end)
        end
      ) as $g_parts |
      (if ($pro5 != null and $pro5 < 20) then "alert"
       elif ($pro5 != null and $pro5 < 40) then "warn"
       else "base" end) as $g_slot |
      . + [{
        cap_id: "gemini",
        icon: (if $ind == "ring" and $pro5 != null then ring($pro5) else "" end),
        parts: $g_parts,
        slot: $g_slot,
        tint: ($g_slot != "base")
      }] |
      (if ($cla5 != null or $cla != null) then
        (if ($narrow_4x2 and ($eff_cols < 54)) then "Cla " else "Claude " end) as $cla_lbl |
        (
          (if $compact_gem_lbl then
            (if $cla5 != null then
              [{t: $cla_lbl, r: "lbl"}, {t: "\(quota_str($cla5; $q_prec; $tight_quota))%", r: "val"}]
             else [{t: $cla_lbl, r: "lbl"}, {t: "--", r: "val"}] end) +
            (if $cla != null then [{t: "·", r: "lbl"}, {t: "\(quota_str($cla; $q_prec; $tight_quota))%", r: "val"}] else [{t: "·--", r: "lbl"}] end)
           else
            (if $cla5 != null then
              [{t: "Claude ", r: "lbl"}, {t: "5h:\(quota_str($cla5; $q_prec; ($short_pct and $q_prec == "int")))%", r: "val"}] +
              (if $ind == "bar" then [{t: " \(bar6($cla5))", r: "acc"}] else [] end)
             else [{t: "Claude ", r: "lbl"}, {t: "5h:--", r: "val"}] end) +
            (if $cla != null then [{t: " · Wk:", r: "lbl"}, {t: "\(quota_str($cla; $q_prec; ($short_pct and $q_prec == "int")))%", r: "val"}] else [{t: " · Wk:", r: "lbl"}, {t: "--", r: "val"}] end)
           end) +
          (if $gate == "WARN_SUB" then [{t: (if ($compact_gem_lbl or $split_rich) then $L.warn_sub_c elif $use_adaptive_2row then $L.warn_sub_2 else $L.warn_sub end), r: "acc"}] else [] end)
        ) as $c_parts |
        (if $gate == "WARN_SUB" or ($cla_min != null and $cla_min < 20) then "alert"
         elif ($cla_min != null and $cla_min < 40) then "warn"
         else "base" end) as $c_slot |
        . + [{
          cap_id: "claude",
          icon: (if $c_slot != "base" then "▲" elif $ind == "ring" and $cla_min != null then ring($cla_min) else "" end),
          parts: $c_parts,
          slot: $c_slot,
          tint: ($c_slot != "base")
        }]
       else . end)
    else
      . + [{
        cap_id: "gemini",
        icon: "○",
        parts: [{t: $L.sync, r: "lbl"}],
        slot: "muted",
        tint: false
      }]
    end
  else . end |

  if $m_sess then
    (
      if ($sess_tok != null and $sess_tok > 0) then $sess_tok
      elif $ctx != null then (($in_cw.total_input_tokens // 0) + ($in_cw.total_output_tokens // 0))
      else null end
    ) as $eff_sess_tok |
    if $sec_metric == "burn" and ($eff_sess_tok != null or $tok1h != null) then
      (
        if $eff_sess_tok != null then
          if $eff_sess_tok >= 1000000 then "\(($eff_sess_tok / 1000000) | (if ($narrow_4x2 and ($eff_cols < 54)) then fmt1 else fmt2 end))M"
          elif $eff_sess_tok >= 1000 then "\(($eff_sess_tok / 1000) | fmt1)K"
          else "\($eff_sess_tok)" end
        else
          if $tok1h >= 1000000 then "\(($tok1h / 1000000) | fmt1)M/h"
          elif $tok1h >= 1000 then "\(($tok1h / 1000) | round)K/h"
          elif $tok1h > 0 then "\($tok1h)/h"
          else "0K/h" end
        end
      ) as $burn_txt |
      (
        if $rich_metrics and ($eff_sess_tok != null) and ($tok1h != null and $tok1h > 0) then
          (if $tok1h >= 1000000 then "\(($tok1h / 1000000) | fmt1)M"
           elif $tok1h >= 1000 then "\(($tok1h / 1000) | round)K"
           else "\($tok1h)" end) as $h1_txt |
          [{t: $L.session, r: "lbl"}, {t: $burn_txt, r: "val"}, {t: " · 1h:\($h1_txt)", r: "lbl"}]
        elif $rich_metrics and ($eff_sess_tok != null) then
          [{t: $L.session, r: "lbl"}, {t: $burn_txt, r: "val"}]
        else
          [{t: $L.burn, r: "lbl"}, {t: $burn_txt, r: "val"}]
        end
      ) as $b_parts |
      . + [{
        cap_id: "sessions",
        icon: "◆",
        parts: $b_parts,
        slot: "base",
        tint: false
      }]
    elif $sec_metric == "reset" and ($reset_ep != null) then
      (
        if $reset_ep == 0 then $L.full
        else
          ($reset_ep - $now_ts) as $rem |
          if $rem <= 0 then $L.soon
          elif $rem >= 3600 then
            (($rem / 3600) | floor) as $rh |
            ((($rem % 3600) / 60) | floor) as $rm |
            "\($rh)h\(if $rm < 10 then "0" else "" end)\($rm)m"
          else "\(($rem / 60) | floor)m" end
        end
      ) as $rst_txt |
      . + [{
        cap_id: "sessions",
        icon: "↻",
        parts: [
          {t: $L.reset, r: "lbl"},
          {t: $rst_txt, r: "val"}
        ],
        slot: "base",
        tint: false
      }]
    elif ($pc != null) then
      . + [{
        cap_id: "sessions",
        icon: "·",
        parts: [
          {t: $L.sess, r: "lbl"},
          {t: (if $use_adaptive_2row then "\($pc) · \($gc // 0)" else "\($pc)·\($gc // 0)" end), r: "val"}
        ],
        slot: "base",
        tint: false
      }]
    else . end
  else . end |

  if $m_colab and ($clb != "") and ($clb != "NOT_CONFIGURED") then
    (
      if $clb == "ONLINE" then
        ["●", [{t: "Colab ", r: "lbl"}, {t: (if $wide_rich then ($L.online + (if $idle != null then "\($L.mleft_p)\(($idle / 60) | floor)\($L.mleft_s)" else "" end) + (if $clb_cu_txt != "" then " · CU:\($clb_cu_txt)" else "" end)) elif $split_rich then ($L.online + (if $idle != null then " · \((($idle / 60) | floor))\($L.m_unit)" else "" end) + (if $clb_cu_txt != "" then " · CU:\($clb_cu_txt)" else "" end)) else ($L.on + (if $idle != null then "(\(($idle / 60) | floor)m)" else "" end)) end), r: "val"}], "ok", false]
      elif $clb == "STOPPED" then
        ["○", [{t: "Colab ", r: "lbl"}, {t: $L.idle, r: "lbl"}], "muted", false]
      elif $clb == "STALE_OFFLINE" then
        ["▲", [{t: "Colab ", r: "lbl"}, {t: $L.stale, r: "acc"}], "alert", true]
      elif $clb == "DEGRADED" then
        (if $err_kind == "rate_limit" then
          ["▲", [{t: "Colab ", r: "lbl"}, {t: (if $rich_metrics then $L.lim_rate else $L.lim end), r: "acc"}], "warn", true]
         else
          ["▲", [{t: "Colab ", r: "lbl"}, {t: (if $rich_metrics then $L.to_net else $L.to end), r: "acc"}], "warn", true]
         end)
      else
        ["◐", [{t: "Colab ", r: "lbl"}, {t: $clb, r: "acc"}], "warn", true]
      end
    ) as $cm |
    . + [{cap_id: "colab", icon: $cm[0], parts: $cm[1], slot: $cm[2], tint: $cm[3]}]
  else . end |

  if $m_gce and ((($gce // 0) > 0) or (($clb != "") and ($clb != "NOT_CONFIGURED")) or (($gce != null) and ($clb != "NOT_CONFIGURED"))) then
    if ($gce // 0) > 0 then
      . + [{
        cap_id: "gce",
        icon: "▲",
        parts: [{t: "GCE ", r: "lbl"}, {t: "\($gce)\($L.gce_s)\(if $gce_spot then "·Spot" else "" end)\(if $gce_up_txt != "" then "(\($gce_up_txt))" else "" end)", r: "acc"}],
        slot: "alert",
        tint: true
      }]
    else
      . + [{
        cap_id: "gce",
        icon: "○",
        parts: [{t: "GCE ", r: "lbl"}, {t: $L.q_idle, r: "lbl"}],
        slot: "muted",
        tint: false
      }]
    end
  else . end |

  if $m_mbox and ($mt != null) and ($clb != "NOT_CONFIGURED") then
    if $m_stale and ($mt == 0) and ($mf == 0) and ($md == 0) then
      . + [{
        cap_id: "mailbox",
        icon: "▲",
        parts: [{t: $L.queue, r: "lbl"}, {t: $L.lim, r: "acc"}],
        slot: "warn",
        tint: true
      }]
    elif $use_adaptive_2row then
      (
        if ($mf // 0) > 0 and $mt > 0 then
          ["▲", "alert", true, (if $rich_metrics then "\($mt)\($L.run) · \($mf)\($L.fail)" else "\($mt)\($L.r_s) · \($mf)\($L.f_s)" end)]
        elif ($mf // 0) > 0 then
          ["▲", "alert", true, "\($mf)\($L.fail)"]
        elif $mt > 0 then
          ["▸", "ok", false, "\($mt)\($L.run)"]
        else
          ["·", "base", false, $L.q_idle]
        end
      ) as $qm2 |
      (if $rich_metrics and ($md > 0) then [{t: " · \($md)\($L.done)", r: "lbl"}]
       elif $m_fresh and ($max_age >= 180) and ($max_age < 999999) and ((($cloud_ok | not) and ($clb == "DEGRADED")) | not)
       then [{t: " · \(($max_age / 60) | floor)\($L.m_unit)", r: "lbl"}]
       else [] end) as $inline_age |
      . + [{
        cap_id: "mailbox",
        icon: $qm2[0],
        parts: ([
          {t: $L.queue, r: "lbl"},
          {t: $qm2[3], r: (if $qm2[2] then "acc" else "val" end)}
        ] + $inline_age),
        slot: $qm2[1],
        tint: $qm2[2]
      }]
    else
      (if ($mf // 0) > 0 then ["alert", true] elif $mu > 0 then ["warn", true] else ["base", false] end) as $qm |
      . + [{
        cap_id: "mailbox",
        icon: (if $qm[1] then "▲" else "" end),
        parts: [
          {t: $L.queue, r: "lbl"},
          {t: ("\($mt)\($L.q_tag)\($mf // 0)\($L.f_tag)" + (if $mu > 0 then "·\($mu)\($L.unv)" else "" end)), r: (if $qm[1] then "acc" else "val" end)}
        ],
        slot: $qm[0],
        tint: $qm[1]
      }]
    end
  else . end |

  if $is_gcp_mode and $m_quota then
    . + [$gcp_burn_pill]
  else . end |

  if $m_fresh and ($use_adaptive_2row | not) then
    (
      if $max_age >= 999999 then $L.nocache
      elif ($cloud_ok | not) and ($clb == "DEGRADED") then
        (if $err_kind == "rate_limit" then $L.rclimit else $L.degraded end)
      elif $max_age < 90 then $L.live
      elif $max_age < 3600 then "\(($max_age / 60) | floor)m\($L.ago)"
      else "\(($max_age / 3600) | floor)h\($L.ago)"
      end
    ) as $ft |
    . + [{cap_id: "freshness", icon: "", parts: [{t: $ft, r: "lbl"}], slot: "muted", tint: false}]
  else . end;
  if ($use_adaptive_2row and ($wide_rich | not)) then
    (main_items(false; false)) as $std_items |
    if (($std_items | length) >= 5) and (($std_items | length) <= 6) then
      (pack_matrix_rows($std_items; $eff_cols; $auto_wrap; $base_sep_w; $wide_matrix_style; $narrow_matrix_style; false)) as $probe |
      if $probe.mode == "2x4" then
        (main_items(false; true)) as $full_2x3 |
        (pack_matrix_rows($full_2x3; $eff_cols; $auto_wrap; $base_sep_w; $wide_matrix_style; $narrow_matrix_style; false)) as $probe_full |
        if $probe_full.mode == "2x4" then $full_2x3 else $std_items end
      elif ($eff_cols >= 66) and ($eff_cols < 86) and ($probe.mode == "4x2") then
        (main_items(true; false)) as $rich_4x2 |
        (pack_matrix_rows($rich_4x2; $eff_cols; $auto_wrap; $base_sep_w; $wide_matrix_style; $narrow_matrix_style; false)) as $probe_rich |
        if $probe_rich.mode == "4x2" then $rich_4x2 else $std_items end
      else $std_items end
    elif ($eff_cols >= 66) and ($eff_cols < 86) then
      (pack_matrix_rows($std_items; $eff_cols; $auto_wrap; $base_sep_w; $wide_matrix_style; $narrow_matrix_style; false)) as $probe |
      if $probe.mode == "4x2" then
        (main_items(true; false)) as $rich_4x2 |
        (pack_matrix_rows($rich_4x2; $eff_cols; $auto_wrap; $base_sep_w; $wide_matrix_style; $narrow_matrix_style; false)) as $probe_rich |
        if $probe_rich.mode == "4x2" then $rich_4x2 else $std_items end
      else $std_items end
    else
      $std_items
    end
  else
    main_items(false; false)
  end
'

JQ_TAIL=' |
  (if $use_adaptive_2row then pack_matrix_rows(.; $eff_cols; $auto_wrap; $base_sep_w; $wide_matrix_style; $narrow_matrix_style; ($wide_rich or ($eff_cols >= 86)))
   else {mode: "flow", rows: pack_rows(.; $eff_cols; $auto_wrap; $base_sep_w; $eff_style)} end) as $grid_res |
  ($grid_res.mode) as $grid_mode |
  ($grid_res.rows) as $rows |
  ($grid_mode == "2x4" or $grid_mode == "4x2") as $is_matrix |
  (
    if $grid_mode == "2x4" then $wide_matrix_style
    elif $grid_mode == "4x2" then $narrow_matrix_style
    elif ($grid_mode == "flow" and $narrow_4x2) then $narrow_matrix_style
    else $eff_style
    end
  ) as $render_style |
  ($render_style == "capsule" or $render_style == "pill" or $render_style == "powerline") as $render_is_solid |
  (if ($render_style == "minimal") then " | " elif $wide_rich or ($grid_mode == "4x2" and ($eff_cols >= 54)) then "  " elif ($grid_mode == "4x2") then " " else $base_sep end) as $sep |
  ($sep | disp_len) as $sep_w |
  [
    range(0; ($rows | length)) as $ri |
    ($rows[$ri]) as $row |
    (if $is_matrix and ($color_mode == "row") then
      row_token_to_slot($row_colors[0])
     elif $color_mode == "row" and (($use_compact | not) or ($rows | length) > 1) then
      row_token_to_slot($row_colors[($ri % ($row_colors | length))])
     else "" end) as $row_slot |
    (
      [
        $row[] as $it |
        ($cap_cols[$it.cap_id // ""] // (if $it.cap_id == "gcp_burn" then $cap_cols.gcp else null end) // "auto") as $cap_tok |
        (if ($cap_tok != "auto") and ($cap_tok != "") then row_token_to_slot($cap_tok)
         elif $color_mode == "semantic" then $it.slot
         elif $row_slot != "" then $row_slot
         else $it.slot end) as $use_slot |
        slot_style($pal; $use_slot; $c16) as $sp |
        slot_style($pal; $it.slot; $c16) as $acc_sp |
        render_capsule($it; $sp; $acc_sp; $pal; $render_style; $has_tc; ($it.tint and ($is_matrix or $color_mode == "semantic")))
      ] | join($sep)
    )
  ] as $rendered_rows |
  (
    if $is_matrix then
      ([ $rows[0][] | cap_width(.; $render_style) ] | add) + ((($rows[0] | length) - 1) * $sep_w)
    else 0 end
  ) as $grid_w |
  (if $has_tc then "\u001b[38;2;54;59;69m" + repeat_str("─"; $grid_w) + rst else repeat_str("-"; $grid_w) end) as $top_rule |
  (if $has_tc then "\u001b[38;2;54;59;69m" + repeat_str("╌"; $grid_w) + rst else repeat_str("-"; $grid_w) end) as $mid_rule |
  (
    if $grid_mode == "4x2" and (($rendered_rows | length) >= 4) then
      (if $line_gap and $render_is_solid then "\n\n" else "\n" end) as $pair_join |
      ($rendered_rows[0:2] | join($pair_join)) +
      (if $line_gap then "\n\($mid_rule)\n" else "\n" end) +
      ($rendered_rows[2:] | join($pair_join))
    elif $grid_mode == "4x2" then
      (if $line_gap and $render_is_solid then "\n\n" else "\n" end) as $pair_join |
      ($rendered_rows | join($pair_join))
    else
      (if $is_matrix and $line_gap then "\n\($mid_rule)\n"
       elif $line_gap and (($narrow_4x2 | not) or $render_is_solid) and (($rendered_rows | length) > 1) and (($rendered_rows | length) <= 4) then "\n\n"
       else "\n" end) as $row_join |
      ($rendered_rows | join($row_join))
    end
  ) as $body |
  if ($grid_mode == "2x4") and $top_gap and ($body != "") then "\($top_rule)\n\($body)"
  elif $top_gap and (($rendered_rows | length) == 1) and ($body != "") then "\n\($body)"
  else $body end
'

_re_compact='"density"[[:space:]]*:[[:space:]]*"compact"'
if [[ "$cfg_raw" =~ $_re_compact ]]; then
    JQ_BODY="$JQ_COMPACT"
else
    JQ_BODY="$JQ_MAIN"
fi
JQ_FILTER="${JQ_FILTER}${JQ_BODY}${JQ_TAIL}"
unset JQ_COMPACT JQ_MAIN JQ_BODY JQ_TAIL

_bus_enabled="${FAIZ_BUS_ENABLED_FILE:-$HOME/.agents/tasks-bridge/bus_enabled}"
_bus_hb="${FAIZ_BUS_HEARTBEAT_FILE:-$HOME/.agents/cache/heartbeats/gt-sentinel.json}"
_bus_bridge_hb="${FAIZ_BRIDGE_HEARTBEAT_FILE:-$HOME/.agents/cache/heartbeats/a2a-bridge.json}"
_oc_hb="${FAIZ_OPENCODE_HEARTBEAT_FILE:-$HOME/.agents/cache/heartbeats/opencode-worker.json}"
_bus_down_msg=""
_bus_auth_msg=""
_oc_3p_tag=""
_oc_3p_msg=""
if [ -e "$_bus_enabled" ]; then
    if [ ! -e "$_bus_hb" ]; then
        _bus_down_msg="gt-sentinel heartbeat missing — run ~/.agents/bin/a2a-up"
    else
        _hb_mt=$(_file_mtime "$_bus_hb")
        if [ "${_hb_mt:-0}" -le 0 ] 2>/dev/null || [ "$((now_ts - _hb_mt))" -gt 120 ] 2>/dev/null; then
            _bus_down_msg="gt-sentinel heartbeat stale (>120s) — run ~/.agents/bin/a2a-up"
        elif grep -q '"advisory":[[:space:]]*"DRIVE_AUTH_REQUIRED"' "$_bus_hb" 2>/dev/null; then
            _bus_auth_msg="gt-sentinel missing Drive OAuth — check ~/.agents/tasks-bridge/logs/gt-sentinel.log"
        fi
    fi
    if [ -z "$_bus_down_msg" ] && [ -n "$_bus_bridge_hb" ] && [ "$_bus_bridge_hb" != "none" ]; then
        if [ ! -e "$_bus_bridge_hb" ]; then
            _bus_down_msg="a2a-bridge heartbeat missing — run ~/.agents/bin/a2a-up"
        else
            _bhb_mt=$(_file_mtime "$_bus_bridge_hb")
            if [ "${_bhb_mt:-0}" -le 0 ] 2>/dev/null || [ "$((now_ts - _bhb_mt))" -gt 120 ] 2>/dev/null; then
                _bus_down_msg="a2a-bridge heartbeat stale (>120s) — run ~/.agents/bin/a2a-up"
            fi
        fi
    fi
fi

if [ -s "$_oc_hb" ]; then
    if grep -q '"status":[[:space:]]*"AUTH_EXPIRED_DPOP"' "$_oc_hb" 2>/dev/null; then
        _oc_3p_tag="[3P-DPOP-EXP]"
        _oc_3p_msg="OpenCode DPoP expired — run opencode auth login"
    elif grep -q '"status":[[:space:]]*"COOLDOWN_429"' "$_oc_hb" 2>/dev/null; then
        _oc_mt=$(_file_mtime "$_oc_hb")
        if [ "${_oc_mt:-0}" -gt 0 ] 2>/dev/null && [ "$((now_ts - _oc_mt))" -le 180 ] 2>/dev/null; then
            _oc_3p_tag="[3P-429]"
            _oc_3p_msg="OpenCode 3P cooling down (429 burst limit)"
        fi
    elif grep -q '"advisory":[[:space:]]*"PILOT_REVIEW_DUE"' "$_oc_hb" 2>/dev/null; then
        _oc_3p_tag="[3P-PILOT-DUE]"
        _oc_3p_msg="OpenCode Ultra 3P pilot past 2027-01-09 — verify ToS profile"
    fi
fi

if [ -f "$CACHE_DIR/agy_radar.alert" ] || [ -n "$_bus_down_msg" ] || [ -n "$_bus_auth_msg" ] || [ -n "$_oc_3p_msg" ]; then
    if [ -n "$t_path" ] && [ -s "$t_path" ]; then
        if [ "$t_sz" -gt 0 ] 2>/dev/null && [ "$t_sz" -le 32768 ] 2>/dev/null; then
            "$JQ_BIN" "${jq_args[@]}" --rawfile raw_t_txt "$t_path" "$JQ_FILTER"
        else
            "$JQ_BIN" "${jq_args[@]}" --rawfile raw_t_txt <(tail -n 120 "$t_path" 2>/dev/null | tail -c 131072) "$JQ_FILTER"
        fi
    else
        "$JQ_BIN" "${jq_args[@]}" --arg raw_t_txt "" "$JQ_FILTER"
    fi
    if [ -f "$CACHE_DIR/agy_radar.alert" ]; then
        _radar_msg=$(head -n 1 "$CACHE_DIR/agy_radar.alert" 2>/dev/null || true)
        [ -n "$_radar_msg" ] && printf '\n\033[1;31m[AGY RADAR]\033[0m %s\n' "$_radar_msg"
    fi
    [ -n "$_bus_down_msg" ] && printf '\n\033[1;31m[BUS-DOWN]\033[0m %s\n' "$_bus_down_msg"
    [ -n "$_bus_auth_msg" ] && printf '\n\033[1;33m[GT-AUTH-REQ]\033[0m %s\n' "$_bus_auth_msg"
    [ -n "$_oc_3p_msg" ] && printf '\n\033[1;33m%s\033[0m %s\n' "$_oc_3p_tag" "$_oc_3p_msg"
    exit 0
fi

if [ -n "$t_path" ] && [ -s "$t_path" ]; then
    if [ "$t_sz" -gt 0 ] 2>/dev/null && [ "$t_sz" -le 32768 ] 2>/dev/null; then
        exec "$JQ_BIN" "${jq_args[@]}" --rawfile raw_t_txt "$t_path" "$JQ_FILTER"
    else
        "$JQ_BIN" "${jq_args[@]}" --rawfile raw_t_txt <(tail -n 120 "$t_path" 2>/dev/null | tail -c 131072) "$JQ_FILTER"
    fi
else
    exec "$JQ_BIN" "${jq_args[@]}" --arg raw_t_txt "" "$JQ_FILTER"
fi
