#!/usr/bin/env bash
# =============================================================================
#  warp-out — выход для отдельных сайтов через Cloudflare WARP (v1)
#
#  Зачем: сайт или сервис не пускает адрес ноды —
#  его трафик можно выпустить в интернет с адреса Cloudflare.
#  Что пускать через WARP и что вписать в профиль ноды — mynode → 18
#  (сам по себе WARP ничего не забирает: трафик пойдёт через него, только когда
#  в профиль ноды вписаны правила из mynode → 18; по умолчанию там — все нейросети,
#  кроме Gemini).
#
#  Что ставит: официальный клиент Cloudflare WARP (пакет cloudflare-warp из
#  репозитория pkg.cloudflareclient.com) в режиме ЛОКАЛЬНОГО ПРОКСИ:
#  SOCKS5 на 127.0.0.1:40000, только для Xray. В этом режиме WARP не трогает
#  маршруты и трафик самого сервера — через него идёт только то, что Xray
#  отправит в warp-out. Режим прокси включается и проверяется ДО подключения:
#  в обычном режиме WARP забрал бы весь трафик сервера.
#
#  Где ставить: мост или нода прямого выхода (там, где клиенты выходят
#  в интернет). Поддерживаются Ubuntu 22.04/24.04/26.04, Debian 12/13.
#
#  Команды:
#    warp-out install             поставить и подключить
#    warp-out status              диагностика: что работает, что нет и почему
#    warp-out restart             переподключить
#    warp-out uninstall [--force] удалить
#
#  Ограничение: бесплатный WARP рассчитан на личное использование. Пускайте
#  через него только нужные сайты, а не весь трафик.
#  В файле нет IP, ключей и других секретов.
# =============================================================================
set -uo pipefail

PORT=40000
KEYRING=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
LIST=/etc/apt/sources.list.d/cloudflare-client.list
UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36'

C_OK=$'\e[32m'; C_WARN=$'\e[33m'; C_ERR=$'\e[31m'; C_OFF=$'\e[0m'
[ -t 1 ] || { C_OK=; C_WARN=; C_ERR=; C_OFF=; }
ok()   { echo "  ${C_OK}✅${C_OFF} $*"; }
warn() { echo "  ${C_WARN}⚠️${C_OFF}  $*"; }
info() { echo "  ℹ️  $*"; }
hdr()  { echo ""; echo "── $* ──"; }
die()  { echo "${C_ERR}❌ $*${C_OFF}" >&2; exit 1; }
need_root() { [ "$(id -u)" -eq 0 ] || die "Нужен root"; }

wcli() { warp-cli --accept-tos "$@"; }
via()  { local t="$1"; shift; curl -s --max-time "$t" --socks5-hostname "127.0.0.1:$PORT" -A "$UA" "$@"; }
trace() { via 15 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null; }
warp_on() { trace | grep -q '^warp=\(on\|plus\)'; }

# Включён ли режим локального прокси. Настройки печатает warp-cli settings.
proxy_mode() { wcli settings 2>/dev/null | grep -qi 'WarpProxy'; }

# Синтаксис warp-cli менялся: новые версии — "mode proxy" / "proxy port N",
# старые — "set-mode proxy" / "set-proxy-port N".
set_proxy_mode() {
    if wcli mode --help >/dev/null 2>&1; then wcli mode proxy; else wcli set-mode proxy; fi
}
set_proxy_port() {
    if wcli proxy --help >/dev/null 2>&1; then wcli proxy port "$PORT"; else wcli set-proxy-port "$PORT"; fi
}

cmd_install() {
    need_root
    hdr "Проверка сервера"
    [ -r /etc/os-release ] || die "Не определить систему (/etc/os-release)"
    local id code
    id="$( (. /etc/os-release; echo "${ID:-}") )"; code="$( (. /etc/os-release; echo "${VERSION_CODENAME:-}") )"
    case "$id" in ubuntu|debian) ok "система: $id $code" ;; *) die "Поддерживаются Ubuntu и Debian (сейчас: ${id:-?})" ;; esac
    [ -n "$code" ] || die "Не определить кодовое имя версии системы"
    local loc; loc="$(curl -s --max-time 10 https://www.cloudflare.com/cdn-cgi/trace | sed -n 's/^loc=//p')"
    [ "$loc" = RU ] || [ "$loc" = BY ] && warn "сервер в стране $loc — WARP ставят на ноду, где клиенты выходят в интернет (мост, нода прямого выхода)"
    if ss -tlnH "sport = :$PORT" | grep -q . && ! systemctl is-active --quiet warp-svc; then
        die "Порт $PORT занят другой программой: $(ss -tlnpH "sport = :$PORT" | grep -oE 'users:\(\("[^"]+' | cut -d'"' -f2 | head -1)"
    fi

    hdr "Клиент Cloudflare WARP"
    if command -v warp-cli >/dev/null; then
        ok "уже установлен: $(warp-cli --version 2>/dev/null | head -1)"
    else
        command -v gpg >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq gnupg >/dev/null
        curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg | gpg --yes --dearmor -o "$KEYRING" \
            || die "Не скачался ключ репозитория Cloudflare"
        echo "deb [signed-by=$KEYRING] https://pkg.cloudflareclient.com/ $code main" > "$LIST"
        DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cloudflare-warp >/dev/null 2>&1 \
            || die "Пакет cloudflare-warp не установился (поддерживается ли версия системы $id $code?)"
        ok "установлен: $(warp-cli --version 2>/dev/null | head -1)"
    fi
    systemctl enable --now warp-svc >/dev/null 2>&1

    for _ in $(seq 1 20); do wcli status >/dev/null 2>&1 && break; sleep 1; done
    wcli status >/dev/null 2>&1 || die "Служба warp-svc не отвечает"

    hdr "Настройка: только локальный прокси"
    wcli registration show >/dev/null 2>&1 || wcli registration new >/dev/null 2>&1 || die "WARP не зарегистрировался"
    ok "регистрация есть"
    set_proxy_mode >/dev/null 2>&1; set_proxy_port >/dev/null 2>&1
    # Главная защита: без режима прокси подключать нельзя — WARP забрал бы весь трафик сервера
    if ! proxy_mode; then
        wcli disconnect >/dev/null 2>&1
        die "Режим локального прокси не включился — WARP НЕ подключаю (иначе через него пошёл бы весь трафик сервера). Вывод настроек: warp-cli settings"
    fi
    ok "режим: локальный прокси на 127.0.0.1:$PORT"
    wcli connect >/dev/null 2>&1
    for _ in $(seq 1 12); do warp_on && break; sleep 5; done
    if warp_on; then ok "WARP подключён: $(trace | awk -F= '$1=="ip"{ip=$2} $1=="loc"{l=$2} END{print "выход " ip ", страна " l}')"
    else warn "WARP пока не отвечает через прокси — подождите минуту и проверьте: mynode → 16"; fi

    hdr "Готово"
    echo "  Через WARP пойдут нейросети (кроме Gemini), когда впишешь в профиль ноды текст из mynode → 18."
    echo "  Там же можно добавить свой сайт или убрать что-то из WARP."
    echo "  Диагностика:              mynode → 16"
    echo ""
}

cmd_status() {
    need_root
    local problems=0
    bad() { warn "$*"; problems=$((problems + 1)); }
    command -v warp-cli >/dev/null || die "WARP не установлен: mynode → 21"

    hdr "Служба WARP"
    if systemctl is-active --quiet warp-svc; then ok "warp-svc работает"
    else bad "служба warp-svc не работает — перезапустить: systemctl restart warp-svc"; fi
    local st; st="$(wcli status 2>/dev/null | tr '\n' ' ')"
    case "$st" in
        *Connected*) ok "подключён к Cloudflare" ;;
        *) bad "не подключён ($(echo "$st" | cut -c1-80)) — mynode warp restart" ;;
    esac
    if proxy_mode; then ok "режим: локальный прокси"
    else bad "режим НЕ прокси — WARP может забирать трафик сервера! Немедленно: warp-cli --accept-tos disconnect"; fi
    if ss -tlnH "sport = :$PORT" | grep -q '127.0.0.1'; then ok "слушает 127.0.0.1:$PORT"
    else bad "порт $PORT не слушается"; fi

    hdr "Выход"
    local t; t="$(trace)"
    if printf '%s' "$t" | grep -q '^warp=\(on\|plus\)'; then
        ok "через прокси трафик идёт в WARP: $(printf '%s' "$t" | awk -F= '$1=="ip"{ip=$2} $1=="loc"{l=$2} END{print "выход " ip ", страна " l}')"
    elif [ -n "$t" ]; then
        bad "прокси отвечает, но WARP выключен (warp=off) — mynode warp restart"
    else
        bad "через прокси нет связи"
    fi
    local g; g="$(via 15 -o /dev/null -w '%{http_code} %{redirect_url}' 'https://www.google.com/search?q=weather' 2>/dev/null)"
    case "$g" in
        *"/sorry/"*) info "Google ставит адресу WARP капчу — Google через WARP пускать не стоит" ;;
        200*)        ok "Google через WARP — без капчи" ;;
    esac

    hdr "Связь Xray → WARP"
    if command -v docker >/dev/null && docker inspect remnanode >/dev/null 2>&1; then
        if [ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' remnanode)" = host ]; then ok "remnanode в сети хоста — видит 127.0.0.1:$PORT"
        else bad "remnanode НЕ в сети хоста — Xray не достанет до 127.0.0.1:$PORT"; fi
    fi
    local conns; conns="$(ss -tnH state established "( dport = :$PORT )" 2>/dev/null | grep -c '127.0.0.1')"
    if [ "${conns:-0}" -gt 0 ]; then ok "сейчас через WARP идёт $conns соединений"
    else info "сейчас соединений Xray → WARP нет. Если клиенты открывают выбранные сайты, а здесь всегда 0 — в профиле нет warp-out или правил (mynode → 18)"; fi

    hdr "Итог"
    if [ "$problems" -eq 0 ]; then echo "  ✅ Всё работает"
    else echo "  ⚠️  Проблем: $problems (строки с ⚠️ выше — там же, что делать)"; fi
    echo ""
}

cmd_restart() {
    need_root
    wcli disconnect >/dev/null 2>&1; sleep 2
    proxy_mode || die "Режим не прокси — не подключаю. Переставьте: mynode → 21"
    wcli connect >/dev/null 2>&1
    local _; for _ in $(seq 1 12); do warp_on && break; sleep 5; done
    if warp_on; then ok "WARP подключён"; else warn "WARP не поднялся за минуту — mynode → 16"; fi
}

cmd_uninstall() {
    need_root
    local force=0; [ "${1:-}" = --force ] && force=1
    local conns; conns="$(ss -tnH state established "( dport = :$PORT )" 2>/dev/null | grep -c '127.0.0.1')"
    if [ "$force" = 0 ] && [ "${conns:-0}" -gt 0 ]; then
        die "Сейчас через WARP идёт $conns соединений: в профиле ноды есть warp-out. Уберите из профиля warp-out и его правила, иначе эти сайты у клиентов перестанут открываться. Удалить всё равно: mynode warp uninstall --force"
    fi
    if command -v warp-cli >/dev/null; then
        wcli disconnect >/dev/null 2>&1
        wcli registration delete >/dev/null 2>&1
    fi
    systemctl disable --now warp-svc >/dev/null 2>&1
    DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq cloudflare-warp >/dev/null 2>&1
    rm -f "$LIST" "$KEYRING"
    ok "WARP удалён"
    warn "если в профиле ноды остался warp-out — уберите его и его правила (и уберите эти сайты из выбора: mynode → 18)"
}

case "${1:-status}" in
    install)   cmd_install ;;
    status)    cmd_status ;;
    restart)   cmd_restart ;;
    uninstall) shift; cmd_uninstall "${1:-}" ;;
    -h|--help|help) awk 'NR > 1 && /^#/ {sub(/^# ?/, ""); print; next} NR > 1 {exit}' "$0" ;;
    *) die "Неизвестная команда: $1 (справка: warp-out help)" ;;
esac
