#!/usr/bin/env bash
# =============================================================================
#  bridge-check — доходит ли входящая нода до моста (v3)
#
#  Запускать на ВХОДЯЩЕЙ ноде:  bridge-check <IP_МОСТА> [ПОРТ=2087] [SNI]
#
#  Проверяет по шагам и называет причину, а не только "работает / нет":
#    1. открывается ли TCP-порт моста (файрвол моста, слушает ли Xray);
#    2. если указан SNI — отвечает ли мост сертификатом сайта маскировки.
#       Reality пересылает чужое рукопожатие на сайт маскировки (target),
#       поэтому исправный мост показывает сертификат этого сайта.
#    3. держит ли Xray этой ноды соединения к мосту при подключённых клиентах.
#
#  v3 против v2: шаг 3. Сертификат сайта маскировки мост отдаёт любому, кто
#  не прошёл проверку Reality, поэтому шаг 2 проходит и тогда, когда outbound
#  к мосту в профиле входа не совпадает с инбаундом моста (другой serverName,
#  shortId или публичный ключ) — например, SNI поменяли только на мосту.
#  Признак такого расхождения: клиенты к ноде подключены, а соединений
#  к мосту нет. Шаг 3 это ловит и перечисляет, что сверить.
#
#  v2 против версии из install-node.sh: различает "мост принял соединение и
#  сразу оборвал" (Reality не дошёл до target — так выглядит неработающий
#  DNS в контейнере или недоступный target) и "мост не отвечает".
#  В файле нет IP, ключей и других секретов.
# =============================================================================
set -uo pipefail
IP="${1:-}"; PORT="${2:-2087}"; SNI="${3:-}"
if [ -z "$IP" ]; then
    echo "Использование: bridge-check <IP_МОСТА> [ПОРТ=2087] [SNI]"
    echo "Запускать на ВХОДЯЩЕЙ ноде."
    exit 2
fi

if timeout 5 bash -c "</dev/tcp/$IP/$PORT" 2>/dev/null; then
    echo "✅ TCP $IP:$PORT открыт с этой ноды"
else
    MY_IP="$(curl -s4 --max-time 5 https://api.ipify.org 2>/dev/null || true)"
    echo "❌ TCP $IP:$PORT закрыт с этой ноды"
    echo "   Чаще всего — файрвол моста. На мосту выполните:"
    echo "     bridge-allow ${MY_IP:-<IP_ЭТОЙ_НОДЫ>}"
    echo "   Список разрешённых: bridge-allow -l"
    echo "   Если IP уже разрешён — проверьте на мосту, что Xray слушает порт: node-check"
    exit 1
fi

if [ -z "$SNI" ]; then
    echo "ℹ️  SNI не указан — маскировка не проверялась. Полная проверка: bridge-check $IP $PORT <SNI>"
    exit 0
fi

OUT="$(curl -vk -m 10 --resolve "$SNI:$PORT:$IP" "https://$SNI:$PORT" 2>&1 || true)"
if grep -q 'subject:' <<< "$OUT"; then
    echo "✅ Мост отвечает сертификатом сайта маскировки:"
    grep -m1 'subject:' <<< "$OUT" | sed 's/^\*[[:space:]]*/   /'

    # Шаг 3. Сертификат мост отдаёт и тем, кого Reality не признал, поэтому
    # смотрим, ходит ли через мост сам Xray этой ноды.
    TO_BRIDGE="$(ss -tnH state established "( dst $IP and dport = :$PORT )" 2>/dev/null | wc -l)"
    CLIENTS="$(ss -tnH state established '( sport = :443 )' 2>/dev/null | wc -l)"

    if [ "$TO_BRIDGE" -gt 0 ]; then
        echo "✅ Xray этой ноды держит соединений к мосту: $TO_BRIDGE — стык работает."
        exit 0
    fi

    if [ "$CLIENTS" -eq 0 ]; then
        echo "ℹ️  Соединений к мосту нет, но и клиентов на порту 443 сейчас нет —"
        echo "   к мосту Xray подключается только под трафиком. Повторите проверку,"
        echo "   когда к этой ноде кто-нибудь подключится."
        exit 0
    fi

    echo "❌ К этой ноде подключено клиентов: $CLIENTS, а соединений к мосту — 0."
    echo "   Мост отвечает, но Reality на нём не признаёт Xray этой ноды."
    echo "   Почти всегда это расхождение outbound к мосту в профиле ЭТОЙ ноды"
    echo "   с инбаундом моста. Сверьте попарно:"
    echo "     outbound входа: serverName   ↔  мост: serverNames (должен быть $SNI)"
    echo "     outbound входа: shortId      ↔  мост: shortIds"
    echo "     outbound входа: публичный ключ ↔ пара к privateKey моста"
    echo "       (на мосту: docker exec remnanode xray x25519 -i '<privateKey>' — строка Password)"
    echo "     порт, network и path у XHTTP — одинаковые с обеих сторон"
    echo "   После смены SNI или ключей на мосту правок две: инбаунд моста"
    echo "   и outbound КАЖДОГО входа, который в него ходит."
    echo "   Подтверждение на мосту — строки «REALITY: processed invalid connection»:"
    echo "     cd /opt/remnanode && docker compose logs --tail=300 | grep -i 'invalid connection'"
    echo "   Если всё совпадает: часы на обоих серверах (timedatectl) и в панели —"
    echo "   пользователь моста в скваде с инбаундом моста."
    exit 1
fi

echo "❌ Мост не ответил сертификатом для SNI $SNI"
if grep -qiE 'decode error|unexpected eof|connection reset|wrong version|SSL_ERROR_SYSCALL|Empty reply' <<< "$OUT"; then
    echo "   Мост принял соединение и сразу оборвал его. Так бывает, когда Reality"
    echo "   на мосту не может подключиться к сайту маскировки (target). Проверьте на мосту:"
    echo "     1) curl -sI -m 8 https://$SNI | head -1        — виден ли сайт с сервера;"
    echo "     2) docker exec remnanode getent hosts $SNI    — разрешает ли имя контейнер."
    echo "   Если сайт виден с сервера, а контейнер имя не разрешает — в профиле моста"
    echo "   замените \"target\": \"$SNI:443\" на \"target\": \"<IP_САЙТА>:443\" (serverNames не менять)."
elif grep -qiE 'timed out|timeout' <<< "$OUT"; then
    echo "   Мост не ответил за 10 секунд: рукопожатие теряется по дороге или мост перегружен."
else
    echo "   Причина не распознана. Последние строки ответа:"
    tail -4 <<< "$OUT" | sed 's/^/   /'
fi
echo "   Проверьте также, что SNI совпадает с serverNames инбаунда моста."
exit 1
