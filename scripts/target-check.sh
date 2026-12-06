#!/usr/bin/env bash
# =============================================================================
#  target-check — проверка домена на роль Reality target (v1)
#
#  Использование:  target-check <ДОМЕН> [IP]
#    ДОМЕН — сайт, который проверяем (он же SNI / serverNames в Reality)
#    IP    — необязательно: подключиться к этому IP, а не к адресу из DNS.
#            Так проверяется target, заданный в профиле IP-адресом.
#
#  Запускать на том сервере, где этот target будет стоять: Reality
#  подключается к target именно оттуда.
#
#  Что проверяет:
#    1. DNS — в какие IP резолвится домен
#    2. Сайт — открывается ли по HTTPS, код ответа, редирект, задержка
#    3. TLS 1.3 и HTTP/2 (h2) — без них Reality с этим target не работает
#    4. Сертификат — на кого выдан, все домены в нём (SAN), издатель,
#       срок, доверенный ли
#
#  Заменяет ручные команды:
#    curl -Iv https://ДОМЕН
#    openssl s_client -connect ДОМЕН:443 -servername ДОМЕН | openssl x509 ...
#
#  Работает на Linux-сервере и на macOS. Root не нужен.
#  В файле нет IP, ключей и других секретов.
# =============================================================================
set -uo pipefail

PORT="${TARGET_PORT:-443}"
WARNS=0
hdr()  { echo ""; echo "── $* ──"; }
ok()   { echo "  ✅ $*"; }
warn() { echo "  ⚠️  $*"; WARNS=$((WARNS + 1)); }
info() { echo "  ℹ️  $*"; }
die()  { echo "❌ $*" >&2; exit 1; }

usage() {
    echo "Использование: target-check <ДОМЕН> [IP]"
    echo "  mynode target example.com              — подключиться по DNS"
    echo "  mynode target example.com 1.2.3.4      — подключиться к этому IP"
}

# Домен можно вставить как ссылку: https://Example.com/path → example.com
DOM="$(echo "${1:-}" | sed -E 's#^[a-zA-Z]+://##; s#[/:?].*$##' | tr 'A-Z' 'a-z')"
IP="${2:-}"
[ -n "$DOM" ] || { usage; exit 2; }
[[ "$DOM" =~ ^[a-z0-9.-]+\.[a-z0-9-]{2,}$ ]] || die "Не похоже на домен: '$DOM'"
if [ -n "$IP" ] && ! [[ "$IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then die "Не похоже на IPv4: '$IP'"; fi
command -v curl >/dev/null 2>&1 || die "Нет curl"
command -v openssl >/dev/null 2>&1 || die "Нет openssl"

# timeout на Linux, gtimeout на macOS (brew install coreutils)
TO=()
if command -v timeout >/dev/null 2>&1; then TO=(timeout 10)
elif command -v gtimeout >/dev/null 2>&1; then TO=(gtimeout 10); fi

TMPD="$(mktemp -d)"; trap 'rm -rf "$TMPD"' EXIT
CONN="${IP:-$DOM}"
RES=(); [ -n "$IP" ] && RES=(--resolve "$DOM:$PORT:$IP")

echo "target-check: $DOM${IP:+ через $IP}, порт $PORT, с сервера $(hostname)"

# -----------------------------------------------------------------------------
hdr "DNS"
DNS_IPS=""
if command -v getent >/dev/null 2>&1; then
    DNS_IPS="$(getent ahostsv4 "$DOM" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ')"
elif command -v dscacheutil >/dev/null 2>&1; then
    DNS_IPS="$(dscacheutil -q host -a name "$DOM" 2>/dev/null | awk '/^ip_address:/ {print $2}' | sort -u | tr '\n' ' ')"
fi
if [ -n "${DNS_IPS// /}" ]; then
    ok "Домен резолвится в: $DNS_IPS"
    if [ -n "$IP" ] && [[ " $DNS_IPS" != *" $IP "* ]]; then
        warn "Указанного IP $IP среди них нет: по DNS сайт живёт в другом месте (поиск таргетов называет это PHANTOM)"
    fi
elif [ -n "$IP" ]; then
    info "Домен не резолвится с этого сервера — проверяю по указанному IP $IP"
else
    warn "Домен не резолвится с этого сервера (нет записи или не работает DNS)"
    echo ""; echo "  Дальше проверять нечего. Есть IP сайта — запустите: mynode target $DOM <IP>"
    exit 1
fi

# -----------------------------------------------------------------------------
hdr "Сайт"
# -k: сертификат проверяем отдельно ниже, здесь нужен сам факт ответа
OUT="$(curl -k -s -o /dev/null --connect-timeout 5 --max-time 10 "${RES[@]}" \
        -w '%{http_code}|%{remote_ip}|%{time_connect}|%{time_appconnect}|%{redirect_url}|%{ssl_verify_result}' \
        "https://$DOM:$PORT/" 2>"$TMPD/curl.err")"
RC=$?
IFS='|' read -r CODE RIP TCON TAPP REDIR VERIFY <<< "$OUT"
if [ "$RC" -ne 0 ] && [ "${CODE:-000}" = "000" ]; then
    case "$RC" in
        6)  warn "Имя не разрешилось" ;;
        7)  warn "Порт $PORT закрыт или сервер не отвечает (TCP не установлен)" ;;
        28) warn "Нет ответа за 10 секунд" ;;
        35) warn "Соединение есть, но TLS-рукопожатие не прошло" ;;
        *)  warn "Сайт не открылся (curl, код $RC): $(head -c 200 "$TMPD/curl.err")" ;;
    esac
    echo ""; echo "  Дальше проверять нечего: с этого сервера сайт недоступен."
    exit 1
fi
ms() { awk -v t="$1" 'BEGIN {printf "%.0f", t * 1000}'; }
ok "Открывается: IP ${RIP:-?}, TCP $(ms "${TCON:-0}") мс, TLS $(ms "${TAPP:-0}") мс"
case "$CODE" in
    2??)     ok "Ответ HTTP $CODE" ;;
    3??)     info "Ответ HTTP $CODE (редирект)" ;;
    4??)     info "Ответ HTTP $CODE — сайт работает, но эту страницу не отдаёт" ;;
    *)       warn "Ответ HTTP $CODE — сайт отвечает ошибкой" ;;
esac
if [ -n "$REDIR" ]; then
    RHOST="$(echo "$REDIR" | sed -E 's#^[a-zA-Z]+://##; s#[/:?].*$##' | tr 'A-Z' 'a-z')"
    if [ -n "$RHOST" ] && [ "$RHOST" != "$DOM" ] && [ "$RHOST" != "www.$DOM" ] && [ "www.$RHOST" != "$DOM" ]; then
        info "Редирект на другой домен: $REDIR"
    else
        info "Редирект: $REDIR"
    fi
fi

# -----------------------------------------------------------------------------
hdr "TLS 1.3 и HTTP/2 (требования Reality)"
if openssl s_client -help 2>&1 | grep -q -- '-tls1_3'; then
    echo | "${TO[@]}" openssl s_client -connect "$CONN:$PORT" -servername "$DOM" \
        -tls1_3 -alpn h2 > "$TMPD/s13.txt" 2>&1
    if grep -q -- '-----BEGIN CERTIFICATE-----' "$TMPD/s13.txt"; then
        ok "TLS 1.3 поддерживается"
        if grep -qE 'ALPN protocol: *h2' "$TMPD/s13.txt"; then ok "HTTP/2 (h2) поддерживается"
        else warn "HTTP/2 (h2) не согласован — для Reality target нужен h2"; fi
    else
        warn "TLS 1.3 не поддерживается — Reality с этим target работать не будет"
    fi
else
    info "Эта версия openssl не умеет -tls1_3 — проверка TLS 1.3 и h2 пропущена"
fi

# -----------------------------------------------------------------------------
hdr "Сертификат"
echo | "${TO[@]}" openssl s_client -connect "$CONN:$PORT" -servername "$DOM" 2>/dev/null \
    | openssl x509 > "$TMPD/cert.pem" 2>/dev/null
if [ ! -s "$TMPD/cert.pem" ]; then
    warn "Сертификат получить не удалось"
else
    SUBJ="$(openssl x509 -in "$TMPD/cert.pem" -noout -subject 2>/dev/null | sed 's/^subject= *//')"
    ISS="$(openssl x509 -in "$TMPD/cert.pem" -noout -issuer 2>/dev/null | sed 's/^issuer= *//')"
    END="$(openssl x509 -in "$TMPD/cert.pem" -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
    # SAN через -text: опция -ext есть не во всех openssl (на macOS её нет)
    openssl x509 -in "$TMPD/cert.pem" -noout -text 2>/dev/null \
        | awk '/Subject Alternative Name/ {getline; print; exit}' \
        | tr ',' '\n' | sed -n 's/^ *DNS://p' > "$TMPD/san.txt"
    SAN_N="$(wc -l < "$TMPD/san.txt" | tr -d ' ')"

    info "Выдан на: ${SUBJ:-?}"
    info "Издатель: ${ISS:-?}"

    COVER=false
    while read -r n; do
        [ "$n" = "$DOM" ] && COVER=true
        case "$n" in \*.*) [ "${DOM#*.}" = "${n#\*.}" ] && COVER=true ;; esac
    done < "$TMPD/san.txt"
    if [ "$COVER" = true ]; then ok "Домен $DOM есть в сертификате"
    else warn "Домена $DOM нет в сертификате — сервер отдаёт чужой сертификат"; fi

    if [ "${VERIFY:-1}" = "0" ]; then ok "Сертификат доверенный (проходит проверку)"
    else warn "Сертификат не проходит проверку (самоподписанный, неполная цепочка или чужой)"; fi

    if openssl x509 -in "$TMPD/cert.pem" -noout -checkend 2592000 >/dev/null 2>&1; then
        ok "Действует до: $END (больше 30 дней)"
    elif openssl x509 -in "$TMPD/cert.pem" -noout -checkend 0 >/dev/null 2>&1; then
        warn "Действует до: $END — меньше 30 дней, при замене сертификата маскировка может сломаться"
    else
        warn "Истёк: $END"
    fi

    echo "  ℹ️  Домены в сертификате ($SAN_N):"
    head -n 40 "$TMPD/san.txt" | sed 's/^/       /'
    [ "$SAN_N" -gt 40 ] && echo "       … и ещё $((SAN_N - 40))"
fi

# -----------------------------------------------------------------------------
hdr "Итог"
if [ "$WARNS" -eq 0 ]; then
    echo "  ✅ Замечаний нет: технически подходит как Reality target"
else
    echo "  ⚠️  Замечаний: $WARNS (строки с ⚠️ выше)"
fi
echo "  Подсеть, белые списки ТСПУ и PHANTOM проверяет поиск: mynode scan --subnet …"
echo ""
