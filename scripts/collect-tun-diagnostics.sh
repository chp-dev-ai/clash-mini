#!/bin/bash
set -euo pipefail
umask 077
export LC_ALL=C

snapshot_only=false
local_only=false
target_host=''
while (( $# > 0 )); do
  case "$1" in
    --snapshot) snapshot_only=true ;;
    --local-only) local_only=true ;;
    --host)
      host_pattern='^([[:alnum:]]([[:alnum:]-]{0,61}[[:alnum:]])?\.)+[[:alpha:]]([[:alnum:]-]{0,61}[[:alnum:]])?$'
      if [[ ! ${2:-} =~ $host_pattern || ${#2} -gt 253 ]]; then
        printf '请为 --host 提供一个域名，例如 www.example.com。\n' >&2
        exit 2
      fi
      target_host=$2
      shift ;;
    -h|--help)
      printf '%s\n' '用法：collect-tun-diagnostics.sh [--snapshot] [--local-only | --host 域名]' \
        '默认采集开启虚拟网卡前后的报告。--snapshot 只采集当前状态。' \
        '--host 额外探测出现故障的网站，报告会记录该域名。' \
        '--local-only 跳过公网连通性探测。可通过 CLASH_MIN_DATA 指定应用数据目录。'
      exit 0 ;;
    *) printf '未知参数：%s\n' "$1" >&2; exit 2 ;;
  esac
  shift
done

if $local_only && [[ -n $target_host ]]; then
  printf '--local-only 与 --host 请择一使用。\n' >&2
  exit 2
fi

if [[ $(uname -s) != Darwin ]]; then
  printf '本脚本需要在 macOS 上运行。\n' >&2
  exit 1
fi
if ! $snapshot_only && [[ ! -t 0 ]]; then
  printf '前后对比需要终端交互。只采集当前状态可使用 --snapshot。\n' >&2
  exit 2
fi

data_dir=${CLASH_MIN_DATA:-"$HOME/Library/Application Support/clash-min"}
report_base=${TMPDIR:-/tmp}
report_dir=$(mktemp -d "${report_base%/}/clash-mini-tun.XXXXXXXX")
report="$report_dir/report.txt"
printf '报告保存到 %s\n' "$report"

valid_port() {
  [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 ))
}

json_value() {
  /usr/bin/plutil -extract "$1" raw -expect "$2" -o - - 2>/dev/null
}

print_json_fields() {
  local json=$1 field key type value
  shift
  for field in "$@"; do
    key=${field%:*}
    type=${field##*:}
    if value=$(printf '%s' "$json" | json_value "$key" "$type"); then
      if [[ $type != string || $value =~ ^[A-Za-z0-9._-]{1,32}$ ]]; then
        printf '%s=%s\n' "$key" "$value"
      fi
    fi
  done
  return 0
}

core_request() {
  # The API token travels over stdin to the loopback controller only.
  printf 'Authorization: Bearer %s\n' "$controller_token" | /usr/bin/curl -q \
    --noproxy '*' --silent --max-time 2 --max-filesize 262144 --write-out '\n%{http_code}' \
    --header @- "http://127.0.0.1:$controller_port/$1" 2>/dev/null
}

inspect_core() {
  local runtime="$data_dir/core/active.yaml" response status configs
  printf '\n[Clash Mini / Mihomo]\n'
  /bin/ps -axo uid=,pid=,comm= | awk '
    $NF ~ /(^|\/)(mihomo|clash-min)$/ {
      name=$NF; sub(/^.*\//,"",name); found=1
      printf "%s pid=%s root=%s\n", name, $2, ($1 == 0 ? "yes" : "no")
    }
    END { if (!found) print "process=not-found" }'
  if [[ -r "$data_dir/profiles.json" ]]; then
    print_json_fields "$(<"$data_dir/profiles.json")" \
      restoreTUNOnLaunch:bool tunnelOptions.dnsMode:string
  fi
  if [[ ! -r $runtime ]]; then
    printf 'controller=runtime-not-found\n'
    return
  fi
  awk '
    /^tun:$/ { inside=1; next }
    /^[^[:space:]]/ { inside=0 }
    inside && $1 ~ /^(enable|auto-route|auto-detect-interface|strict-route):$/ && $2 ~ /^(true|false)$/ {
      sub(/:$/, "", $1); print "runtime.tun." $1 "=" $2
    }' "$runtime"
  controller_port=$(awk '/^external-controller: 127\.0\.0\.1:[0-9]+$/ { sub(/.*:/, ""); print; exit }' "$runtime")
  if ! valid_port "$controller_port"; then
    printf 'controller=loopback-address-not-found\n'
    return
  fi
  controller_token=''
  if [[ -r "$data_dir/profiles.json" ]]; then
    controller_token=$(json_value kernelOptions.accessToken string < "$data_dir/profiles.json") || controller_token=''
  fi
  if [[ -z $controller_token ]]; then
    # Generated Mihomo tokens are 64 hexadecimal characters.
    controller_token=$(awk '$1 == "secret:" && NF == 2 { print $2; exit }' "$runtime")
    if [[ ! $controller_token =~ ^[[:xdigit:]]{64}$ ]]; then
      printf 'controller=token-unavailable\n'
      return
    fi
  fi
  if [[ ! $controller_token =~ ^[[:graph:]]+$ ]]; then
    printf 'controller=token-unavailable\n'
    return
  fi
  if response=$(core_request configs); then
    status=${response##*$'\n'}
  else
    printf 'controller=request-failed curl_exit=%s\n' "$?"
    return
  fi
  if [[ $status != 200 ]]; then
    printf 'controller=request-failed http=%s\n' "$status"
    return
  fi
  configs=${response%$'\n'*}
  printf 'controller=reachable\n'
  if response=$(core_request version) && [[ ${response##*$'\n'} == 200 ]]; then
    print_json_fields "${response%$'\n'*}" version:string
  fi
  print_json_fields "$configs" mode:string ipv6:bool tun.enable:bool tun.device:string tun.stack:string \
    tun.mtu:integer tun.auto-route:bool tun.auto-detect-interface:bool tun.strict-route:bool \
    dns.enable:bool dns.enhanced-mode:string
  proxy_port=$(printf '%s' "$configs" | json_value mixed-port integer) || proxy_port=''
  if ! valid_port "$proxy_port"; then
    proxy_port=$(printf '%s' "$configs" | json_value port integer) || proxy_port=''
  fi
  if valid_port "$proxy_port"; then printf 'http-proxy-port=%s\n' "$proxy_port"; fi
}

inspect_network() {
  printf '\n[Interfaces / routes]\n'
  /sbin/ifconfig -l
  /sbin/ifconfig | awk '/^utun[0-9]+:/ {print}'
  local probe family address target
  for probe in 'inet default' 'inet 1.1.1.1' 'inet6 default' 'inet6 2606:4700:4700::1111'; do
    read -r family address <<< "$probe"
    target=$(/sbin/route -n get "-$family" "$address" 2>/dev/null) || target=''
    printf 'route %s %s: ' "$family" "$address"
    if [[ -n $target ]]; then
      printf '%s\n' "$target" | awk '$1 == "interface:" || $1 == "flags:" {printf "%s%s ", $1, $2} END {print ""}'
    else
      printf 'unavailable\n'
    fi
  done
  printf '\n[DNS resolver scopes]\n'
  /usr/sbin/scutil --dns | awk '
    /^DNS configuration/ {print}
    /^resolver #[0-9]+/ || $1 == "if_index" {print}
    $1 ~ /^nameserver\[[0-9]+\]$/ {print "  " $1 ": " ($3 ~ /:/ ? "IPv6" : "IPv4")}'
  printf '\n[System proxy switches]\n'
  /usr/sbin/scutil --proxy | awk '$1 ~ /^(HTTPEnable|HTTPSEnable|SOCKSEnable|ProxyAutoConfigEnable|ProxyAutoDiscoveryEnable)$/ && $3 ~ /^[01]$/ {print}'
}

probe_https() {
  local label=$1 code=0 metrics
  shift
  metrics=$(/usr/bin/curl -q --silent --head --output /dev/null --connect-timeout 3 --max-time 5 \
    --write-out 'http=%{http_code} dns=%{time_namelookup}s tcp=%{time_connect}s tls=%{time_appconnect}s total=%{time_total}s' \
    "$@" 2>/dev/null) || code=$?
  printf '%s: curl_exit=%s %s\n' "$label" "$code" "$metrics"
}

inspect_connectivity() {
  printf '\n[HTTPS probes]\n'
  if $local_only; then
    printf 'public-probes=skipped\n'
    return
  fi
  # Run the probes concurrently so the longest timeout bounds the sample.
  local results
  results=$(mktemp -d "$report_dir/probes.XXXXXXXX")
  probe_https 'Cloudflare (system DNS)' --noproxy '*' https://one.one.one.one/ > "$results/1" &
  probe_https 'Cloudflare (fixed IPv4, same TLS host)' --noproxy '*' \
    --resolve one.one.one.one:443:1.1.1.1 https://one.one.one.one/ > "$results/2" &
  probe_https 'Apple (system DNS)' --noproxy '*' https://www.apple.com/ > "$results/3" &
  if valid_port "$proxy_port"; then
    probe_https 'Cloudflare (explicit local Mihomo HTTP proxy)' --noproxy '' \
      --proxy "http://127.0.0.1:$proxy_port" https://one.one.one.one/ > "$results/4" &
  fi
  if [[ -n $target_host ]]; then
    probe_https "$target_host (system DNS)" --noproxy '*' "https://$target_host/" > "$results/5" &
    if valid_port "$proxy_port"; then
      probe_https "$target_host (explicit local Mihomo HTTP proxy)" --noproxy '' \
        --proxy "http://127.0.0.1:$proxy_port" "https://$target_host/" > "$results/6" &
    fi
  fi
  wait
  cat "$results"/*
  rm -r -- "$results"
}

collect() {
  local controller_port='' controller_token='' proxy_port=''
  printf '\n=== %s (%s) ===\n' "$1" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  inspect_core
  inspect_network
  inspect_connectivity
}

{
  printf 'Clash Mini TUN diagnostics\n'
  printf 'macOS=%s architecture=%s\n' "$(/usr/bin/sw_vers -productVersion)" "$(uname -m)"
  printf 'curl exit codes: 6=DNS, 7=connection, 28=timeout, 35/60=TLS. HTTP status is reported separately.\n'
} > "$report"

if $snapshot_only; then
  printf '正在采集当前状态…\n'
  collect 'CURRENT' >> "$report"
else
  printf '请在 Clash Mini 中关闭虚拟网卡，并保持系统代理关闭。准备好后按回车。\n'
  read -r || exit 1
  printf '正在采集开启前状态…\n'
  collect 'BEFORE TUN' >> "$report"
  printf '请在 Clash Mini 中开启虚拟网卡。确认界面已开启并复现无法使用后，按回车。\n'
  read -r || exit 1
  printf '正在采集开启后状态…\n'
  collect 'AFTER TUN' >> "$report"
fi
printf '采集完成：%s\n' "$report"
