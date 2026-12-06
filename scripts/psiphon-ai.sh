#!/usr/bin/env bash
# =============================================================================
#  psiphon-ai — выход нейросетей через Psiphon (v1.3)
#
#  v1.3: profile печатает два правила (UDP нейросетей в BLOCK, TCP в Psiphon)
#  и полный список доменов Google AI.
#
#  v1.2: команда cleanup-old — удалить остатки psiphon32 (manual32), если наш
#  Psiphon работает. Повторный install (обновление) перезапускает службу — новый клиент
#  и конфиг начинают работать сразу; старый psiphon32 трогается, только если
#  он ещё включён.
#
#  v1.1: psiphon-ai status — диагностика с причинами: служба, часы, доступ
#  к s3, туннель, страна выхода, Gemini/ChatGPT, связь Xray → Psiphon.
#
#  Зачем: Gemini, ChatGPT, Claude и другие нейросети не пускают адреса
#  дата-центров и часть стран. Psiphon даёт выход через свою сеть в нужной
#  стране, а Xray отправляет туда только трафик нейросетей.
#
#  Что ставит:
#    - клиент Psiphon от разработчиков (Psiphon-Labs, GitHub), версия
#      зафиксирована и сверяется по SHA-256;
#    - службу psiphon-ai: SOCKS5 на 127.0.0.1:1080, только для Xray,
#      из интернета недоступен;
#    - сторожа psiphon-ai-watch: раз в 5 минут проверяет туннель и Gemini,
#      при отказе сам меняет страну выхода;
#    - команду psiphon-ai для управления.
#  Файрвол, маршруты, DNS, Docker и конфиг Xray НЕ трогает: что вписать
#  в профиль ноды, печатает команда "psiphon-ai profile".
#
#  Где ставить: на зарубежном мосту или ноде прямого выхода (не в России).
#
#  Команды:
#    psiphon-ai install [--region "DE NL"] [--port 1080] [--force]
#    psiphon-ai status            диагностика: что работает, что нет и почему
#    psiphon-ai profile           что вписать в профиль ноды в панели
#    psiphon-ai region CC|auto    сменить страну выхода (auto — подобрать)
#    psiphon-ai restart           перезапустить туннель
#    psiphon-ai log               журнал сторожа
#    psiphon-ai uninstall [--restore-old]   удалить (и вернуть старый psiphon32)
#    psiphon-ai cleanup-old       удалить остатки старого psiphon32 (manual32)
#    psiphon-ai watch             проверка для таймера (вручную не нужна)
#
#  Зависит только от Psiphon: параметры сети ниже — публичные параметры
#  официального клиента Psiphon. В файле нет IP, ключей и других секретов.
# =============================================================================
set -uo pipefail
umask 022

# --- Клиент Psiphon: зафиксированная сборка ---------------------------------
# Обновление: взять новый коммит из github.com/Psiphon-Labs/psiphon-tunnel-core-binaries,
# скачать linux/psiphon-tunnel-core-x86_64 по этому коммиту, посчитать sha256sum.
PSI_COMMIT=5ef8dc79dc7cb19b0db998bbe6c595e856f49439      # 04.12.2026
PSI_SHA256=1bc1bffba94284562e3387e45be184ccfc9edbd753da6f9d058d4c9c167e3cfb
PSI_URLS=(
  "https://raw.githubusercontent.com/Psiphon-Labs/psiphon-tunnel-core-binaries/$PSI_COMMIT/linux/psiphon-tunnel-core-x86_64"
  "https://cdn.jsdelivr.net/gh/Psiphon-Labs/psiphon-tunnel-core-binaries@$PSI_COMMIT/linux/psiphon-tunnel-core-x86_64"
)

# --- Пути --------------------------------------------------------------------
SELF=/usr/local/sbin/psiphon-ai
LIB=/usr/local/lib/psiphon-ai
BIN=$LIB/psiphon
ETC=/etc/psiphon-ai
ENVF=$ETC/env
CONF=$ETC/psiphon.json
DATA=/var/lib/psiphon-ai
STATE=$DATA/watch.state
LOG=/var/log/psiphon-ai.log
USR=psiphonai
UNIT=psiphon-ai.service
WUNIT=psiphon-ai-watch.service
WTIMER=psiphon-ai-watch.timer

# --- Настройки по умолчанию ---------------------------------------------------
DEFAULT_REGIONS="DE NL FR SE CH AT GB US"
DENY_CC="RU BY CN HK MO IR KP SY CU VE"        # выход в этих странах нейросети не пускают
GEMINI_DENY="RUS BLR CHN HKG MAC IRN PRK SYR CUB VEN"
COOLDOWN=600            # не менять страну чаще, чем раз в 10 минут
MAX_ROT_DAY=24          # не больше 24 смен страны в сутки
DEAD_LIMIT=2            # туннель мёртв 2 проверки подряд — перезапуск

# Домены нейросетей: этот трафик Xray отправит в Psiphon (psiphon-ai profile)
AI_DOMAINS="gemini.google.com gemini.google gemini.gstatic.com bard.google.com
geminiweb-pa.clients6.google.com geminiweb-pa.clients.google.com robinfrontend-pa.googleapis.com
geminipersonalization-pa.googleapis.com proactivebackend-pa.googleapis.com geller-pa.googleapis.com
speechs3proto2-pa.googleapis.com aistudio.google.com ai.studio makersuite.google.com
alkalimakersuite-pa.clients6.google.com webchannel-alkalimakersuite-pa.clients6.google.com
alkalicore-pa.clients6.google.com generativelanguage.googleapis.com ai.google.dev generativeai.google
notebooklm.google.com notebooklm.google notebooklm-pa.googleapis.com notebooklm.googleapis.com
labstailwind.pa.googleapis.com labs.google labs.google.com aisandbox-pa.googleapis.com
aitestkitchen.withgoogle.com stitch.withgoogle.com flow.google flow.google.com opal.google opal.google.com
jules.google jules.google.com deepmind.google deepmind.com antigravity.google antigravity-pa.googleapis.com
antigravity.googleapis.com cloudcode-pa.googleapis.com daily-cloudcode-pa.googleapis.com
cloudaicompanion.googleapis.com
openai.com chatgpt.com chat.com oaistatic.com oaiusercontent.com sora.com
claude.ai claude.com anthropic.com
perplexity.ai pplx.ai grok.com x.ai copilot.microsoft.com elevenlabs.io"

C_OK=$'\e[32m'; C_WARN=$'\e[33m'; C_ERR=$'\e[31m'; C_OFF=$'\e[0m'
[ -t 1 ] || { C_OK=; C_WARN=; C_ERR=; C_OFF=; }
ok()   { echo "  ${C_OK}✅${C_OFF} $*"; }
warn() { echo "  ${C_WARN}⚠️${C_OFF}  $*"; }
info() { echo "  ℹ️  $*"; }
hdr()  { echo ""; echo "── $* ──"; }
OLD_STOPPED=0
die()  {
    echo "${C_ERR}❌ $*${C_OFF}" >&2
    # Установка упала после того, как выключили старый psiphon32 — включаем его обратно
    if [ "$OLD_STOPPED" = 1 ]; then
        systemctl disable --now psiphon-ai-watch.timer psiphon-ai.service >/dev/null 2>&1
        [ -f /etc/systemd/system/psiphon32-net.service ] && systemctl enable --now psiphon32-net.service >/dev/null 2>&1
        systemctl enable --now psiphon32.service psiphon32-watch.timer >/dev/null 2>&1 \
            && echo "   старый psiphon32 включён обратно" >&2
    fi
    exit 1
}
logw() { mkdir -p "$(dirname "$LOG")"; echo "$(date '+%F %T') $*" >> "$LOG"; }
need_root() { [ "$(id -u)" -eq 0 ] || die "Нужен root: sudo psiphon-ai $*"; }
in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }

load_env() {
    PORT=1080; REGION=""; REGIONS="$DEFAULT_REGIONS"
    # shellcheck disable=SC1090
    [ -r "$ENVF" ] && . "$ENVF"
}
set_env() {   # set_env КЛЮЧ ЗНАЧЕНИЕ
    local k="$1" v="$2" tmp
    tmp="$(mktemp "$ETC/.env.XXXXXX")" || return 1
    { grep -v "^$k=" "$ENVF" 2>/dev/null; printf '%s="%s"\n' "$k" "$v"; } > "$tmp"
    chmod 644 "$tmp" && mv -f "$tmp" "$ENVF"
}

# Запрос через туннель Psiphon (SOCKS5, имя разрешает Psiphon)
via() { local t="$1"; shift; curl -s --max-time "$t" --socks5-hostname "127.0.0.1:$PORT" "$@"; }

tunnel_alive() { [ "$(via 15 -o /dev/null -w '%{http_code}' https://www.gstatic.com/generate_204 2>/dev/null)" = 204 ]; }
wait_tunnel() {   # wait_tunnel СЕКУНД
    local i
    for ((i = 0; i < $1; i += 5)); do tunnel_alive && return 0; sleep 5; done
    return 1
}
# Страна выхода по данным Cloudflare: "IP CC"
exit_info() {
    via 15 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null \
        | awk -F= '$1 == "ip" {ip = $2} $1 == "loc" {cc = $2} END {print ip, cc}'
}
# Gemini: "ok СТРАНА" / "bad ПРИЧИНА" / "down"
# Страница Gemini содержит трёхбуквенный код страны, которую видит Google.
# Если код из запрещённых или Google отправил на капчу — выход не годится.
gemini_check() {
    local page url cc
    page="$(via 25 -L --compressed -H 'Accept-Language: en-US,en;q=0.9' -w '\n%{url_effective}' https://gemini.google.com/app 2>/dev/null)"
    url="${page##*$'\n'}"
    case "$url" in *"/sorry/"*|*google_abuse*) echo "bad капча Google"; return ;; esac
    [ -n "${page%$'\n'*}" ] || { echo "down"; return; }
    cc="$(printf '%s' "$page" | grep -oE '200,"[A-Z]{3}"' | head -1 | grep -oE '[A-Z]{3}')"
    if [ -n "$cc" ] && in_list "$cc" "$GEMINI_DENY"; then echo "bad страна $cc"; return; fi
    echo "ok ${cc:-?}"
}
# ChatGPT API без ключа: 401 — доступен, 403 — страна не поддерживается
openai_check() { via 15 -o /dev/null -w '%{http_code}' https://api.openai.com/v1/models 2>/dev/null; }

# Годен ли текущий выход: код 0 — да. Печатает причину, если нет.
exit_good() {
    local e cc g
    tunnel_alive || { echo "туннель не отвечает"; return 2; }
    e="$(exit_info)"; cc="${e#* }"
    if [ -n "$cc" ] && in_list "$cc" "$DENY_CC"; then echo "выход в стране $cc"; return 1; fi
    g="$(gemini_check)"
    case "$g" in bad*) echo "Gemini: ${g#bad }"; return 1 ;; esac
    return 0
}

write_config() {
    local tmp nid
    nid="sgvpn-$(head -c 12 /etc/machine-id 2>/dev/null || hostname)"
    tmp="$(mktemp "$ETC/.psiphon.XXXXXX")" || return 1
    cat > "$tmp" <<JSON
{
  "PropagationChannelId": "92AACC5BABE0944C",
  "SponsorId": "1BC527D3D09985CF",
  "RemoteServerListURLs": [
    {"URL": "$(printf %s 'https://s3.amazonaws.com/psiphon/web/mjr4-p23r-puwl/server_list_compressed' | base64 -w0)", "OnlyAfterAttempts": 0, "SkipVerify": false}
  ],
  "ObfuscatedServerListRootURLs": [
    {"URL": "$(printf %s 'https://s3.amazonaws.com/psiphon/web/mjr4-p23r-puwl/osl' | base64 -w0)", "OnlyAfterAttempts": 0, "SkipVerify": false}
  ],
  "RemoteServerListSignaturePublicKey": "MIICIDANBgkqhkiG9w0BAQEFAAOCAg0AMIICCAKCAgEAt7Ls+/39r+T6zNW7GiVpJfzq/xvL9SBH5rIFnk0RXYEYavax3WS6HOD35eTAqn8AniOwiH+DOkvgSKF2caqk/y1dfq47Pdymtwzp9ikpB1C5OfAysXzBiwVJlCdajBKvBZDerV1cMvRzCKvKwRmvDmHgphQQ7WfXIGbRbmmk6opMBh3roE42KcotLFtqp0RRwLtcBRNtCdsrVsjiI1Lqz/lH+T61sGjSjQ3CHMuZYSQJZo/KrvzgQXpkaCTdbObxHqb6/+i1qaVOfEsvjoiyzTxJADvSytVtcTjijhPEV6XskJVHE1Zgl+7rATr/pDQkw6DPCNBS1+Y6fy7GstZALQXwEDN/qhQI9kWkHijT8ns+i1vGg00Mk/6J75arLhqcodWsdeG/M/moWgqQAnlZAGVtJI1OgeF5fsPpXu4kctOfuZlGjVZXQNW34aOzm8r8S0eVZitPlbhcPiR4gT/aSMz/wd8lZlzZYsje/Jr8u/YtlwjjreZrGRmG8KMOzukV3lLmMppXFMvl4bxv6YFEmIuTsOhbLTwFgh7KYNjodLj/LsqRVfwz31PgWQFTEPICV7GCvgVlPRxnofqKSjgTWI4mxDhBpVcATvaoBl1L/6WLbFvBsoAUBItWwctO2xalKxF5szhGm8lccoc5MZr8kfE0uxMgsxz4er68iCID+rsCAQM=",
  "ServerEntrySignaturePublicKey": "sHuUVTWaRyh5pZwy4UguSgkwmBe0EHtJJkoF5WrxmvA=",
  "DataRootDirectory": "$DATA",
  "LocalSocksProxyPort": $PORT,
  "DisableLocalHTTPProxy": true,
  "EgressRegion": "$REGION",
  "NetworkID": "$nid",
  "EmitDiagnosticNotices": false
}
JSON
    chmod 644 "$tmp" && mv -f "$tmp" "$CONF"
}

# Сменить страну и дождаться туннеля. Код 0 — туннель поднялся.
switch_region() {   # switch_region CC
    REGION="$1"; set_env REGION "$REGION"; write_config || return 1
    systemctl restart "$UNIT"
    wait_tunnel 90
}

# Перебрать страны, оставить первую годную. Код 0 — нашли.
pick_region() {   # pick_region [СТРАНЫ]
    local cand="${1:-$REGIONS}" r why first_alive=""
    for r in $cand; do
        echo "  … пробую $r"
        if ! switch_region "$r"; then echo "     туннель в $r не поднялся"; continue; fi
        [ -n "$first_alive" ] || first_alive="$r"
        if why="$(exit_good)"; then ok "страна выхода: $r ($(exit_info))"; logw "выбрана $r"; return 0; fi
        echo "     не годится: $why"
    done
    if [ -n "$first_alive" ]; then
        switch_region "$first_alive" >/dev/null
        warn "ни одна страна не прошла проверку Gemini — оставляю $first_alive, туннель работает"
        logw "ни одна страна не прошла, оставлена $first_alive"
    fi
    return 1
}

# =============================================================================
cmd_install() {
    need_root install
    local force=0 regions_arg="" port_arg="" old_env="" old_port=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --region) regions_arg="$(echo "${2:-}" | tr ',a-z' ' A-Z')"; shift 2 ;;
            --port)   port_arg="${2:-}"; shift 2 ;;
            --force)  force=1; shift ;;
            *) die "Неизвестный ключ: $1" ;;
        esac
    done

    hdr "Проверка сервера"
    [ -d /run/systemd/system ] || die "Нужен systemd"
    [ "$(uname -m)" = x86_64 ] || die "Нужен процессор x86_64 (сейчас $(uname -m))"
    for t in curl sha256sum systemctl useradd ss base64; do command -v "$t" >/dev/null || die "Нет программы $t"; done
    local loc
    loc="$(curl -s --max-time 10 https://www.cloudflare.com/cdn-cgi/trace | sed -n 's/^loc=//p')"
    if [ "$loc" = RU ] || [ "$loc" = BY ]; then
        [ "$force" = 1 ] || die "Сервер в стране $loc. Psiphon ставят на зарубежный мост или ноду прямого выхода (--force, если очень нужно)"
    fi
    ok "сервер в стране ${loc:-?}"
    if command -v docker >/dev/null && docker inspect remnanode >/dev/null 2>&1; then
        if [ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' remnanode)" = host ]; then ok "remnanode в сети хоста — Xray увидит 127.0.0.1"
        else warn "remnanode не в сети хоста: Xray не увидит 127.0.0.1:1080 — нужен network_mode: host"; fi
    fi

    # Старый psiphon32 (manual32): забираем его порт, чтобы профиль в панели не менять
    if systemctl is-enabled --quiet psiphon32.service 2>/dev/null || systemctl is-active --quiet psiphon32.service 2>/dev/null; then
        old_env=/etc/psiphon32/env
        local old_listen
        old_listen="$( (. "$old_env" 2>/dev/null; echo "${LISTEN:-lo}") )"
        old_port="$( (. "$old_env" 2>/dev/null; echo "${PORT:-1080}") )"
        if [ "$old_listen" != lo ] && [ "$force" = 0 ]; then
            die "Старый psiphon32 слушает не 127.0.0.1, а $old_listen: после замены профиль в панели придётся менять на 127.0.0.1. Если согласны — запустите с --force"
        fi
        info "найден psiphon32 (manual32) на порту $old_port — выключу его, файлы оставлю (откат: psiphon-ai uninstall --restore-old)"
    fi

    load_env
    [ -n "$port_arg" ] && PORT="$port_arg"
    [ -n "$old_port" ] && [ -z "$port_arg" ] && PORT="$old_port"
    [ -n "$regions_arg" ] && REGIONS="$regions_arg"
    [[ "$PORT" =~ ^[0-9]+$ ]] || die "Некорректный порт: $PORT"
    # Порт занят чем-то, кроме старого psiphon32 на этом же порту и нашей службы — стоп до любых изменений
    if ss -tlnH "sport = :$PORT" | grep -q . \
       && ! { [ -n "$old_env" ] && [ "$old_port" = "$PORT" ]; } \
       && ! systemctl is-active --quiet "$UNIT"; then
        die "Порт $PORT занят: $(ss -tlnpH "sport = :$PORT" | grep -oE 'users:\(\("[^"]+' | cut -d'"' -f2 | head -1). Укажите другой: --port N"
    fi
    if ! curl -s -o /dev/null --max-time 15 https://s3.amazonaws.com/; then
        warn "сервер не открывает s3.amazonaws.com — Psiphon может не получить список своих серверов"
    fi

    hdr "Клиент Psiphon"
    local tmp got=0 u
    tmp="$(mktemp -d)"
    for u in "${PSI_URLS[@]}"; do
        if curl -fsSL --retry 2 --connect-timeout 15 --max-time 300 -o "$tmp/psiphon" "$u" \
           && [ "$(sha256sum "$tmp/psiphon" | cut -d' ' -f1)" = "$PSI_SHA256" ]; then
            got=1; ok "скачан с $(echo "$u" | cut -d/ -f3), контрольная сумма совпала"; break
        fi
        warn "с $(echo "$u" | cut -d/ -f3) не скачался или сумма не совпала"
    done
    [ "$got" = 1 ] || { rm -rf "$tmp"; die "Клиент Psiphon получить не удалось, сервер не менял"; }

    hdr "Установка"
    if [ -n "$old_env" ]; then
        systemctl disable --now psiphon32-watch.timer psiphon32.service >/dev/null 2>&1
        systemctl disable --now psiphon32-net.service >/dev/null 2>&1
        ok "старый psiphon32 выключен (файлы на месте)"
        OLD_STOPPED=1
    fi
    id "$USR" >/dev/null 2>&1 || useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$USR" || die "не создался пользователь $USR"
    install -d -m 755 "$LIB" "$ETC"
    install -d -m 700 -o "$USR" -g "$USR" "$DATA"
    install -m 755 "$tmp/psiphon" "$BIN"; rm -rf "$tmp"
    install -m 755 "$0" "$SELF" 2>/dev/null || cp "$0" "$SELF"; chmod 755 "$SELF"
    grep -q '^cmd_watch()' "$SELF" 2>/dev/null || die "команда $SELF записалась не целиком — запускайте через: mynode psiphon install"
    [ -f "$ENVF" ] || : > "$ENVF"
    set_env PORT "$PORT"; set_env REGIONS "$REGIONS"
    REGION="${REGION:-${REGIONS%% *}}"; set_env REGION "$REGION"
    set_env INSTALLED "$(date -Is)"
    [ -n "$old_env" ] && set_env REPLACED psiphon32
    write_config || die "не записался конфиг"

    cat > "/etc/systemd/system/$UNIT" <<UNITEOF
[Unit]
Description=psiphon-ai: выход нейросетей через Psiphon (SOCKS5 127.0.0.1:$PORT)
Wants=network-online.target
After=network-online.target

[Service]
User=$USR
Group=$USR
ExecStart=$BIN -config $CONF
Restart=always
RestartSec=5
MemoryMax=300M
CPUQuota=50%
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=$DATA
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
CapabilityBoundingSet=

[Install]
WantedBy=multi-user.target
UNITEOF
    cat > "/etc/systemd/system/$WUNIT" <<UNITEOF
[Unit]
Description=psiphon-ai: сторож выхода
After=$UNIT

[Service]
Type=oneshot
ExecStart=$SELF watch
TimeoutStartSec=600
UNITEOF
    cat > "/etc/systemd/system/$WTIMER" <<UNITEOF
[Unit]
Description=psiphon-ai: проверка раз в 5 минут

[Timer]
OnBootSec=3min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
UNITEOF
    systemctl daemon-reload
    systemctl enable "$UNIT" >/dev/null 2>&1
    # restart, а не start: при обновлении служба уже работает со старым клиентом и конфигом
    systemctl restart "$UNIT" >/dev/null 2>&1 || die "служба $UNIT не запустилась"
    ok "служба $UNIT запущена"

    hdr "Подбор страны выхода"
    if wait_tunnel 120 && exit_good >/dev/null; then
        ok "страна $REGION подходит ($(exit_info))"
    else
        pick_region "$REGIONS" || true
    fi
    systemctl enable --now "$WTIMER" >/dev/null 2>&1 && ok "сторож включён: проверка раз в 5 минут"
    logw "установлен, страна $REGION, порт $PORT"

    hdr "Готово"
    echo "  Проверка:              psiphon-ai status"
    echo "  Что вписать в профиль: psiphon-ai profile"
    [ -n "$old_env" ] && echo "  Адрес прежний (127.0.0.1:$PORT) — профиль в панели менять не нужно."
    echo ""
}

# Последние строки журнала службы, похожие на ошибки (Psiphon пишет события в stderr)
svc_errors() {
    journalctl -u "$UNIT" -n 200 --no-pager -o cat 2>/dev/null \
        | grep -iE 'error|fail|alert|denied|refused|timeout' | tail -n "${1:-3}" | cut -c1-200
}

# Диагностика: не только «работает / нет», но и почему.
# Порядок — от сервера к нейросетям: служба → интернет сервера → туннель →
# выход → нейросети → связь Xray с Psiphon.
cmd_status() {
    need_root status; load_env
    [ -x "$BIN" ] || die "psiphon-ai не установлен: mynode psiphon install"
    local problems=0
    bad() { warn "$*"; problems=$((problems + 1)); }

    hdr "Служба Psiphon"
    if systemctl is-active --quiet "$UNIT"; then
        ok "работает с $(systemctl show -p ActiveEnterTimestamp --value "$UNIT")"
        local nr; nr="$(systemctl show -p NRestarts --value "$UNIT" 2>/dev/null)"
        [ "${nr:-0}" -gt 3 ] && bad "служба падала и перезапускалась $nr раз — причины ниже, в ошибках журнала"
    else
        bad "служба не работает ($(systemctl is-active "$UNIT" 2>/dev/null))"
        if ss -tlnH "sport = :$PORT" | grep -q .; then
            bad "порт $PORT занят другой программой: $(ss -tlnpH "sport = :$PORT" | grep -oE 'users:\(\("[^"]+' | cut -d'"' -f2 | head -1)"
        fi
    fi
    if ss -tlnpH "sport = :$PORT" 2>/dev/null | grep -q psiphon; then ok "слушает 127.0.0.1:$PORT"
    elif systemctl is-active --quiet "$UNIT"; then bad "служба запущена, но порт $PORT не слушает (клиент ещё стартует или упал)"; fi
    if systemctl is-active --quiet "$WTIMER"; then ok "сторож включён"
    else bad "сторож выключен — включить: systemctl enable --now $WTIMER"; fi
    info "страна по настройке: ${REGION:-любая}, порядок перебора: $REGIONS"

    hdr "Сервер: что нужно Psiphon"
    local tr ts skew
    tr="$(curl -s --max-time 10 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null)"
    ts="$(printf '%s' "$tr" | sed -n 's/^ts=\([0-9]*\).*/\1/p')"
    if [ -z "$tr" ]; then
        bad "сервер не выходит в интернет напрямую (Cloudflare не ответил)"
    else
        ok "интернет на сервере есть"
        if [ -n "$ts" ]; then
            skew=$(( $(date +%s) - ts )); skew="${skew#-}"
            if [ "$skew" -gt 60 ]; then bad "часы сервера отстают или спешат на ${skew} с — Psiphon может не подключаться (проверить: timedatectl)"
            else ok "часы точные (расхождение ${skew} с)"; fi
        fi
    fi
    if curl -s -o /dev/null --max-time 15 https://s3.amazonaws.com/; then ok "s3.amazonaws.com открывается — Psiphon получит список своих серверов"
    else bad "s3.amazonaws.com не открывается — Psiphon не может скачать список серверов (спросить хостера)"; fi

    hdr "Туннель и выход"
    if ! tunnel_alive; then
        bad "туннель не отвечает"
        info "после запуска Psiphon подключается до 1–2 минут — если только что перезапускали, подождите"
        info "не помогает: psiphon-ai region auto (другая страна) или psiphon-ai restart"
    else
        local e; e="$(exit_info)"
        ok "туннель работает, выход: IP ${e% *}, страна ${e#* }"
        in_list "${e#* }" "$DENY_CC" && bad "страна выхода ${e#* } — нейросети её не пускают: psiphon-ai region auto"

        hdr "Нейросети через туннель"
        local g o
        g="$(gemini_check)"
        case "$g" in
            ok*)  ok "Gemini: пускает (Google видит страну ${g#ok })" ;;
            bad*) bad "Gemini: не пускает — ${g#bad }. Сменить страну: psiphon-ai region auto" ;;
            *)    bad "Gemini: не ответил за 25 с — туннель медленный или Google тормозит" ;;
        esac
        o="$(openai_check)"
        case "$o" in
            401|200) ok "ChatGPT (API): пускает" ;;
            403)     bad "ChatGPT (API): страна не поддерживается (403) — сменить страну: psiphon-ai region auto" ;;
            *)       bad "ChatGPT (API): ответ ${o:-нет ответа}" ;;
        esac
    fi

    hdr "Связь Xray → Psiphon"
    if command -v docker >/dev/null && docker inspect remnanode >/dev/null 2>&1; then
        if [ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' remnanode)" = host ]; then ok "remnanode в сети хоста — видит 127.0.0.1:$PORT"
        else bad "remnanode НЕ в сети хоста — Xray не достанет до 127.0.0.1:$PORT (нужен network_mode: host)"; fi
    else
        info "контейнер remnanode не найден"
    fi
    # Плагин фильтра исходящих в ноде Remnawave может резать обращения к 127.0.0.0/8
    if command -v nft >/dev/null && nft list set ip remnanode egress-filter-ip 2>/dev/null | grep -qE '127\.0\.0\.(0/8|1)'; then
        bad "фильтр исходящих ноды (nftables remnanode) режет 127.0.0.0/8 — Xray не достанет до Psiphon"
    fi
    local conns
    conns="$(ss -tnH state established "( dport = :$PORT )" 2>/dev/null | grep -c '127.0.0.1')"
    if [ "${conns:-0}" -gt 0 ]; then ok "сейчас через Psiphon идёт $conns соединений — Xray отправляет туда нейросети"
    else info "сейчас соединений Xray → Psiphon нет. Если клиенты пользуются нейросетями, а здесь всегда 0 — в профиле ноды нет psiphon-out или правила (пункт 22)"; fi

    local errs; errs="$(svc_errors 3)"
    if [ -n "$errs" ]; then hdr "Последние ошибки в журнале Psiphon"; printf '%s\n' "$errs" | sed 's/^/  /'; fi
    if [ -s "$LOG" ]; then hdr "Последние записи сторожа"; tail -n 5 "$LOG" | sed 's/^/  /'; fi

    hdr "Итог"
    if [ "$problems" -eq 0 ]; then echo "  ✅ Всё работает"
    else echo "  ⚠️  Проблем: $problems (строки с ⚠️ выше — там же, что делать)"; fi
    echo ""
}

cmd_profile() {
    load_env
    local d list="" first=1
    for d in $AI_DOMAINS; do
        if [ "$first" = 1 ]; then list="\"domain:$d\""; first=0; else list="$list, \"domain:$d\""; fi
    done
    cat <<PROFILE

Что вписать в профиль ноды (Remnawave → Config Profiles):

1) В "outbounds" — новый выход (если его ещё нет):

    {
      "tag": "psiphon-out",
      "protocol": "socks",
      "settings": { "servers": [ { "address": "127.0.0.1", "port": $PORT } ] }
    }

2) В "routing" → "rules" — ДВА правила, в этом порядке, ВЫШЕ остальных правил
   с доменами (после правил блокировки private/рекламы/торрентов):

    {
      "domain": [ $list ],
      "network": "udp",
      "outboundTag": "BLOCK"
    },
    {
      "domain": [ $list ],
      "network": "tcp",
      "outboundTag": "psiphon-out"
    }

Зачем первое правило: браузеры ходят к Google и ChatGPT ещё и по QUIC (UDP).
Без блока UDP этот трафик ушёл бы мимо Psiphon напрямую с адреса сервера —
нейросеть увидела бы дата-центр и отказала. Заблокированный QUIC браузер сам
заменяет на обычный TCP, а TCP уходит в Psiphon.
Выход "BLOCK" (blackhole) в стандартном профиле уже есть.
PROFILE
}

cmd_region() {
    need_root region; load_env
    local r; r="$(echo "${1:-}" | tr 'a-z' 'A-Z')"
    [ -n "$r" ] || die "Укажите страну: psiphon-ai region DE  (или auto — подобрать)"
    if [ "$r" = AUTO ]; then pick_region "$REGIONS"; return; fi
    [[ "$r" =~ ^[A-Z]{2}$ ]] || die "Страна — двухбуквенный код: DE, NL, FR…"
    if switch_region "$r"; then
        ok "страна $r, выход: $(exit_info)"; logw "вручную: страна $r"
        local why; why="$(exit_good)" || warn "проверка: $why"
    else
        warn "туннель в $r не поднялся за 90 с — верните прежнюю: psiphon-ai region auto"
    fi
}

cmd_watch() {
    need_root watch; load_env
    [ -x "$BIN" ] || exit 0
    local dead=0 last_rot=0 rot_day="" rot_n=0 now today why
    # shellcheck disable=SC1090
    [ -r "$STATE" ] && . "$STATE"
    now="$(date +%s)"; today="$(date +%F)"
    [ "$rot_day" = "$today" ] || { rot_day="$today"; rot_n=0; }

    if ! systemctl is-active --quiet "$UNIT"; then
        systemctl restart "$UNIT"; logw "служба не работала — запустил"
    fi
    local rc
    why="$(exit_good)"; rc=$?
    if [ "$rc" = 0 ]; then
        dead=0
    elif [ "$rc" = 2 ]; then
        dead=$((dead + 1))
        if [ "$dead" -ge "$DEAD_LIMIT" ]; then
            systemctl restart "$UNIT"; logw "туннель не отвечает $dead проверки подряд — перезапуск"; dead=0
        fi
    else
        dead=0
        if [ $((now - last_rot)) -lt "$COOLDOWN" ]; then
            logw "плохой выход ($why), но страну меняли недавно — жду"
        elif [ "$rot_n" -ge "$MAX_ROT_DAY" ]; then
            logw "плохой выход ($why), но лимит $MAX_ROT_DAY смен за сутки исчерпан"
        else
            local next="" r found=0
            for r in $REGIONS; do
                if [ "$found" = 1 ]; then next="$r"; break; fi
                [ "$r" = "$REGION" ] && found=1
            done
            [ -n "$next" ] || next="${REGIONS%% *}"
            logw "плохой выход в ${REGION:-?} ($why) — меняю на $next"
            switch_region "$next" || logw "туннель в $next не поднялся"
            last_rot="$now"; rot_n=$((rot_n + 1))
        fi
    fi
    printf 'dead=%s\nlast_rot=%s\nrot_day=%s\nrot_n=%s\n' "$dead" "$last_rot" "$rot_day" "$rot_n" > "$STATE"
    # журнал не растёт бесконечно: последние 2000 строк
    if [ -f "$LOG" ] && [ "$(wc -l < "$LOG")" -gt 2500 ]; then tail -n 2000 "$LOG" > "$LOG.tmp" && mv -f "$LOG.tmp" "$LOG"; fi
}

# Удалить остатки psiphon32 (manual32) после перехода на psiphon-ai.
# Удаляется, только если наш Psiphon работает: иначе у нейросетей не останется выхода.
cmd_cleanup_old() {
    need_root cleanup-old; load_env
    local u found=0 p
    local units="psiphon32-watch.timer psiphon32-watch.service psiphon32.service psiphon32-net.service"
    local paths="/etc/psiphon32 /usr/local/lib/psiphon32 /var/lib/psiphon32 /var/lib/psiphon32-watch /var/lib/psiphon32-profile /usr/local/sbin/psiphon32"
    for u in $units; do [ -f "/etc/systemd/system/$u" ] && found=1; done
    for p in $paths; do [ -e "$p" ] && found=1; done
    id psiphon32 >/dev/null 2>&1 && found=1
    [ "$found" = 1 ] || { ok "остатков psiphon32 нет — чистить нечего"; return 0; }

    systemctl is-active --quiet psiphon32.service \
        && die "старый psiphon32 сейчас работает — сначала поставьте наш (mynode → 20), он его выключит"
    systemctl is-active --quiet "$UNIT" \
        || die "psiphon-ai не работает — без него старый удалять нельзя: у нейросетей не останется выхода (mynode → 21)"
    tunnel_alive \
        || die "туннель psiphon-ai сейчас не отвечает — разберитесь (mynode → 21), старый пусть пока лежит запасным"

    for u in $units; do systemctl disable --now "$u" >/dev/null 2>&1; rm -f "/etc/systemd/system/$u"; done
    systemctl daemon-reload
    systemctl reset-failed psiphon32.service psiphon32-watch.service >/dev/null 2>&1
    ip link del psi32 >/dev/null 2>&1
    for p in $paths; do rm -rf "$p"; done
    id psiphon32 >/dev/null 2>&1 && userdel psiphon32 >/dev/null 2>&1
    ok "psiphon32 удалён: службы, файлы, пользователь"

    # Общие папки manual32 — только если от него не осталось других программ (например, warp32)
    if compgen -G '/etc/systemd/system/*warp32*' >/dev/null || [ -e /usr/local/sbin/warp32 ] || [ -d /etc/warp32 ]; then
        info "на сервере есть warp32 (тоже manual32) — общие папки /etc/manual32, /var/log/manual32 оставляю"
    else
        rm -rf /etc/manual32 /var/log/manual32 /root/manual32-backups
        ok "общие папки manual32 удалены"
    fi
    if [ -f "$ENVF" ]; then set_env REPLACED ""; fi
    logw "остатки psiphon32 удалены"
}

cmd_uninstall() {
    need_root uninstall
    systemctl disable --now "$WTIMER" "$UNIT" >/dev/null 2>&1
    rm -f "/etc/systemd/system/$UNIT" "/etc/systemd/system/$WUNIT" "/etc/systemd/system/$WTIMER"
    systemctl daemon-reload
    rm -rf "$LIB" "$ETC" "$DATA"
    id "$USR" >/dev/null 2>&1 && userdel "$USR" >/dev/null 2>&1
    ok "psiphon-ai удалён (журнал оставлен: $LOG)"
    if [ "${1:-}" = "--restore-old" ] && [ -f /etc/systemd/system/psiphon32.service ]; then
        [ -f /etc/systemd/system/psiphon32-net.service ] && systemctl enable --now psiphon32-net.service >/dev/null 2>&1
        systemctl enable --now psiphon32.service psiphon32-watch.timer >/dev/null 2>&1 && ok "старый psiphon32 включён обратно"
    fi
    rm -f "$SELF"
}

case "${1:-}" in
    install)   shift; cmd_install "$@" ;;
    status|"") cmd_status ;;
    profile)   cmd_profile ;;
    region)    shift; cmd_region "${1:-}" ;;
    restart)   need_root restart; systemctl restart "$UNIT"; load_env; if wait_tunnel 90; then ok "туннель работает: $(exit_info)"; else warn "туннель не поднялся за 90 с"; fi ;;
    log)       [ -s "$LOG" ] && tail -n 40 "$LOG" || echo "Журнал пуст: $LOG" ;;
    watch)     cmd_watch ;;
    uninstall) shift; cmd_uninstall "${1:-}" ;;
    cleanup-old) cmd_cleanup_old ;;
    -h|--help|help) awk 'NR > 1 && /^#/ {sub(/^# ?/, ""); print; next} NR > 1 {exit}' "$0" ;;
    *) die "Неизвестная команда: $1 (справка: psiphon-ai help)" ;;
esac
