#!/usr/bin/env bash
# =============================================================================
#  routes — что через какой выход идёт на этой ноде (v1.2)
#
#  v1.2: отдельно «правила для Psiphon» и «правила для WARP»: показывает, что
#  идёт через выход, даёт включить/выключить нейросети и свои сайты, печатает
#  правила только для этого выхода.
#
#  v1.1: выбор по умолчанию: Gemini → Psiphon, остальные нейросети (ChatGPT,
#  Claude, Perplexity, Grok, Copilot, ElevenLabs) → WARP — если WARP на ноде
#  стоит; если нет, они идут напрямую. Gemini через WARP не работает (WARP
#  выходит в стране ноды, а Gemini смотрит на страну), остальные нейросети
#  не любят адреса дата-центров — им хватает адреса Cloudflare.
#
#  Выходы для отдельных сайтов:
#    psiphon — Psiphon (scripts/psiphon-ai.sh), SOCKS5 127.0.0.1:1080, тег psiphon-out
#    warp    — Cloudflare WARP (scripts/warp-out.sh), SOCKS5 127.0.0.1:40000, тег warp-out
#  Всё, что здесь не выбрано, идёт как обычно (DIRECT).
#
#  Выбор хранится на ноде в /etc/sgvpn/routes.conf: по строке «что выход».
#  «Что» — готовая нейросеть из списка ниже (gemini, chatgpt…) или свой
#  домен (example.com — вместе с поддоменами).
#  Пока файла нет, действует выбор по умолчанию: Gemini → psiphon,
#  остальные нейросети → warp (если WARP стоит), всё прочее — напрямую.
#
#  Профиль ноды скрипт НЕ меняет: команда profile печатает, что вписать в
#  панель. Для каждого выхода — два правила: UDP этих доменов → BLOCK
#  (браузер переходит с QUIC на TCP), TCP → выход.
#
#  Команды:
#    routes rules psiphon         что идёт через Psiphon: включить/выключить, напечатать правила
#    routes rules warp            то же для WARP
#    routes list                  что куда идёт сейчас
#    routes add ЧТО ВЫХОД         gemini psiphon | chatgpt warp | example.com warp
#    routes del ЧТО               убрать
#    routes profile [psiphon|warp] текст для профиля (все выходы или один)
#
#  В файле нет IP, ключей и других секретов.
# =============================================================================
set -uo pipefail
# Кириллица в выравнивании: длина строк в символах, а не в байтах
for _l in C.UTF-8 C.utf8 en_US.UTF-8; do
    if locale -a 2>/dev/null | grep -qix "$_l"; then export LC_ALL="$_l"; break; fi
done
pad() { printf '%s%*s' "$1" $(( ${2:-48} - ${#1} > 1 ? ${2:-48} - ${#1} : 1 )) ''; }

CONF=/etc/sgvpn/routes.conf
EXITS="psiphon warp"
exit_tag()  { case "$1" in psiphon) echo psiphon-out ;; warp) echo warp-out ;; esac; }
exit_port() { case "$1" in psiphon) echo 1080 ;; warp) echo 40000 ;; esac; }
exit_name() { case "$1" in psiphon) echo "Psiphon" ;; warp) echo "WARP" ;; esac; }

# --- Готовые сервисы: ключ | название | домены -------------------------------
CATALOG="gemini|Gemini, AI Studio, NotebookLM (Google AI)|gemini.google.com gemini.google gemini.gstatic.com bard.google.com geminiweb-pa.clients6.google.com geminiweb-pa.clients.google.com robinfrontend-pa.googleapis.com geminipersonalization-pa.googleapis.com proactivebackend-pa.googleapis.com geller-pa.googleapis.com speechs3proto2-pa.googleapis.com aistudio.google.com ai.studio makersuite.google.com alkalimakersuite-pa.clients6.google.com webchannel-alkalimakersuite-pa.clients6.google.com alkalicore-pa.clients6.google.com generativelanguage.googleapis.com ai.google.dev generativeai.google notebooklm.google.com notebooklm.google notebooklm-pa.googleapis.com notebooklm.googleapis.com labstailwind.pa.googleapis.com labs.google labs.google.com aisandbox-pa.googleapis.com aitestkitchen.withgoogle.com stitch.withgoogle.com flow.google flow.google.com opal.google opal.google.com jules.google jules.google.com deepmind.google deepmind.com antigravity.google antigravity-pa.googleapis.com antigravity.googleapis.com cloudcode-pa.googleapis.com daily-cloudcode-pa.googleapis.com cloudaicompanion.googleapis.com
chatgpt|ChatGPT, Sora (OpenAI)|openai.com chatgpt.com chat.com oaistatic.com oaiusercontent.com sora.com
claude|Claude (Anthropic)|claude.ai claude.com anthropic.com
perplexity|Perplexity|perplexity.ai pplx.ai
grok|Grok (xAI)|grok.com x.ai
copilot|Microsoft Copilot|copilot.microsoft.com
elevenlabs|ElevenLabs|elevenlabs.io"

C_OK=$'\e[32m'; C_WARN=$'\e[33m'; C_ERR=$'\e[31m'; C_OFF=$'\e[0m'
[ -t 1 ] || { C_OK=; C_WARN=; C_ERR=; C_OFF=; }
ok()   { echo "  ${C_OK}✅${C_OFF} $*"; }
warn() { echo "  ${C_WARN}⚠️${C_OFF}  $*"; }
die()  { echo "${C_ERR}❌ $*${C_OFF}" >&2; exit 1; }

cat_line()   { printf '%s\n' "$CATALOG" | grep "^$1|"; }
is_service() { [ -n "$(cat_line "$1")" ]; }
svc_title()  { cat_line "$1" | cut -d'|' -f2; }
svc_domains(){ cat_line "$1" | cut -d'|' -f3; }
is_domain()  { [[ "$1" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]; }

# Текущий выбор: строки «что выход»
entries() {
    if [ -s "$CONF" ]; then grep -vE '^\s*(#|$)' "$CONF"
    else
        echo "gemini psiphon"
        if exit_up warp; then for k in chatgpt claude perplexity grok copilot elevenlabs; do echo "$k warp"; done; fi
    fi
}
save_entries() {   # stdin → CONF
    local tmp; mkdir -p "$(dirname "$CONF")"
    tmp="$(mktemp "$(dirname "$CONF")/.routes.XXXXXX")" || die "не записать $CONF"
    { echo "# Что через какой выход идёт на этой ноде. Меняется: mynode routes"; cat; } > "$tmp"
    chmod 644 "$tmp"; mv -f "$tmp" "$CONF"
}
exit_up() { ss -tlnH "sport = :$(exit_port "$1")" 2>/dev/null | grep -q '127.0.0.1'; }
need_root() { [ "$(id -u)" -eq 0 ] || die "Нужен root"; }

norm_item() {   # https://Site.com/path → site.com; сервисы — как есть
    local x; x="$(echo "$1" | tr 'A-Z' 'a-z' | sed -E 's#^[a-z]+://##; s#^domain:##; s#^www\.##; s#[/:?].*$##')"
    echo "$x"
}

cmd_list() {
    echo ""
    echo "Что через какой выход идёт на этой ноде$( [ -s "$CONF" ] || echo ' (выбор по умолчанию)'):"
    local what ex title shown=0
    while read -r what ex; do
        [ -n "$what" ] || continue
        if is_service "$what"; then title="$(svc_title "$what")"; else title="$what (свой сайт)"; fi
        printf '  %s→ %s\n' "$(pad "$title")" "$(exit_name "$ex")"
        shown=1
    done < <(entries)
    [ "$shown" = 1 ] || echo "  (ничего — всё идёт напрямую)"
    local e
    for e in $EXITS; do
        if entries | awk -v e="$e" '$2 == e {f = 1} END {exit !f}' && ! exit_up "$e"; then
            warn "$(exit_name "$e") на этой ноде не запущен (127.0.0.1:$(exit_port "$e")) — эти сайты не откроются у клиентов, пока его не поставите"
        fi
    done
    echo ""
}

cmd_add() {
    need_root
    local item ex; item="$(norm_item "${1:-}")"; ex="$(echo "${2:-}" | tr 'A-Z' 'a-z')"
    [ -n "$item" ] && [ -n "$ex" ] || die "Использование: routes add ЧТО ВЫХОД (psiphon или warp)"
    case " $EXITS " in *" $ex "*) ;; *) die "Выход — psiphon или warp, а не '$ex'" ;; esac
    is_service "$item" || is_domain "$item" || die "'$item' — не сервис из списка и не похоже на домен"
    { entries | awk -v w="$item" '$1 != w'; echo "$item $ex"; } | save_entries
    ok "$( is_service "$item" && svc_title "$item" || echo "$item") → $(exit_name "$ex")"
    exit_up "$ex" || warn "$(exit_name "$ex") на этой ноде ещё не стоит — поставьте его, иначе сайт не откроется"
}

cmd_del() {
    need_root
    local item; item="$(norm_item "${1:-}")"
    entries | awk -v w="$item" '$1 == w {f = 1} END {exit !f}' || die "'$item' в списке нет"
    entries | awk -v w="$item" '$1 != w' | save_entries
    ok "$item убран — теперь идёт напрямую"
}

json_list() { local d out="" ; for d in "$@"; do out="$out${out:+, }\"domain:$d\""; done; printf '%s' "$out"; }
domains_for() {   # все домены, назначенные выходу
    local what ex
    while read -r what ex; do
        [ "$ex" = "$1" ] || continue
        if is_service "$what"; then svc_domains "$what"; else echo "$what"; fi
    done < <(entries) | tr ' ' '\n' | grep . | awk '!seen[$0]++' | tr '\n' ' '
}

# Текст для профиля ноды. Без аргумента — все выходы, с аргументом — только один.
cmd_profile() {   # cmd_profile [psiphon|warp]
    local only="${1:-}" e list used="" n=1 name tag
    for e in $EXITS; do
        [ -n "$only" ] && [ "$e" != "$only" ] && continue
        [ -n "$(domains_for "$e")" ] && used="$used $e"
    done
    if [ -z "$used" ]; then
        if [ -n "$only" ]; then
            name="$(exit_name "$only")"; tag="$(exit_tag "$only")"
            echo ""
            echo "Через $name сейчас ничего не идёт — правил для профиля нет."
            echo "Если в профиле ноды остались выход \"$tag\" и его правила — удалите их."
        else
            echo "Ничего не выбрано — в профиль вписывать нечего."
        fi
        return
    fi
    echo ""
    echo "════ Текст для профиля ноды (Remnawave → Config Profiles) ════"
    echo ""
    echo "$n) В \"outbounds\" — добавить (если такого tag ещё нет):"; n=$((n + 1))
    for e in $used; do
        cat <<OUT

    {
      "tag": "$(exit_tag "$e")",
      "protocol": "socks",
      "settings": { "servers": [ { "address": "127.0.0.1", "port": $(exit_port "$e") } ] }
    }
OUT
    done
    echo ""
    echo "$n) В \"routing\" → \"rules\" — добавить ВЫШЕ остальных правил с доменами"
    echo "   (после правил блокировки private / рекламы / торрентов)."
    echo "   Если там уже есть правила с этим outboundTag — заменить их этими:"
    for e in $used; do
        # shellcheck disable=SC2046
        list="$(json_list $(domains_for "$e"))"
        cat <<RULES

    {
      "domain": [ $list ],
      "network": "udp",
      "outboundTag": "BLOCK"
    },
    {
      "domain": [ $list ],
      "network": "tcp",
      "outboundTag": "$(exit_tag "$e")"
    }
RULES
    done
    cat <<'NOTE'

Первое правило (UDP → BLOCK) нужно: приложения ходят ещё и по QUIC (UDP), без него
этот трафик ушёл бы мимо выхода. Заблокированный QUIC приложение само заменяет на TCP.
Выход "BLOCK" в стандартном профиле уже есть.
NOTE
    for e in $used; do
        exit_up "$e" || warn "$(exit_name "$e") на этой ноде не запущен — сначала поставьте его, иначе эти сайты не откроются"
    done
}

# Пункты «Правила для Psiphon» / «Правила для WARP»: показать, что идёт через
# выход, дать включить и выключить нейросети и свои сайты, напечатать правила.
cmd_rules() {   # cmd_rules psiphon|warp
    need_root
    local ex="${1:-}" name inp tok i k cur keys own_list item moved=""
    case " $EXITS " in *" $ex "*) ;; *) die "Использование: routes rules psiphon|warp" ;; esac
    name="$(exit_name "$ex")"
    exit_up "$ex" || warn "$name на этой ноде не запущен — правила напечатаю, но сайты заработают, только когда он будет стоять"
    if [ -t 0 ]; then
        while true; do
            echo ""
            echo "Что идёт через $name ([✓] — да):"
            i=0; keys=""
            while IFS='|' read -r k _t _d; do
                i=$((i + 1)); keys="$keys $k"
                cur="$(entries | awk -v w="$k" '$1 == w {print $2}')"
                if [ "$cur" = "$ex" ]; then printf '  %2d) [✓] %s\n' "$i" "$_t"
                elif [ -n "$cur" ]; then printf '  %2d) [ ] %s  (сейчас через %s)\n' "$i" "$_t" "$(exit_name "$cur")"
                else printf '  %2d) [ ] %s\n' "$i" "$_t"; fi
            done <<< "$CATALOG"
            own_list="$(entries | awk -v e="$ex" '$2 == e && $1 ~ /\./ {print $1}')"
            for item in $own_list; do
                i=$((i + 1)); keys="$keys $item"
                printf '  %2d) [✓] %s  (свой сайт)\n' "$i" "$item"
            done
            echo ""
            echo "  Номер — включить или выключить (можно несколько: 2 3)."
            echo "  Свой сайт — впиши домен (например example.com)."
            read -r -p "  Enter — готово, напечатать правила: " inp
            [ -n "$inp" ] || break
            for tok in $inp; do
                if [[ "$tok" =~ ^[0-9]+$ ]]; then
                    k="$(echo "$keys" | awk -v n="$tok" '{print $n}')"
                    if [ -z "$k" ]; then warn "нет пункта $tok"; continue; fi
                    cur="$(entries | awk -v w="$k" '$1 == w {print $2}')"
                    if [ "$cur" = "$ex" ]; then ( cmd_del "$k" )
                    else
                        [ -n "$cur" ] && moved="$moved $cur"
                        ( cmd_add "$k" "$ex" )
                    fi
                else
                    ( cmd_add "$tok" "$ex" )
                fi
            done
        done
    fi
    cmd_profile "$ex"
    # Перенесли что-то с другого выхода — его правила в профиле тоже надо обновить,
    # иначе старое правило перехватит этот трафик.
    local o
    for o in $(echo "$moved" | tr ' ' '\n' | sort -u); do
        warn "часть сайтов перенесена из $(exit_name "$o") — обнови в профиле и правила $(exit_name "$o"): mynode → $( [ "$o" = psiphon ] && echo 17 || echo 18)"
    done
}

case "${1:-list}" in
    rules)   shift; cmd_rules "${1:-}" ;;
    list)    cmd_list ;;
    add)     shift; cmd_add "${1:-}" "${2:-}" ;;
    del|rm)  shift; cmd_del "${1:-}" ;;
    profile) shift; cmd_profile "${1:-}" ;;
    -h|--help|help) awk 'NR > 1 && /^#/ {sub(/^# ?/, ""); print; next} NR > 1 {exit}' "$0" ;;
    *) die "Неизвестная команда: $1 (справка: routes help)" ;;
esac
