#!/usr/bin/env bash
# =============================================================================
#  mynode — единая точка входа для скриптов SG VPN  (v4.0)
#
#  v4.0: все пункты в одном меню: новый сервер (1–9) → рабочая нода (10–15) →
#  Psiphon и WARP (16–24) → обслуживание (25–28). Пункт 16 проверяет Psiphon
#  и WARP вместе, 17 и 18 — правила для профиля ноды: что пускать через
#  Psiphon и что через WARP. Psiphon и WARP ставятся сами при установке моста и ноды прямого
#  выхода (install-node v6.4).
#
#  v3.7: WARP для отдельных сайтов (scripts/warp-out.sh, пункты 26–28).
#  Пункт 22 показывает, что через какой выход идёт (Psiphon / WARP),
#  спрашивает, менять ли, и печатает профиль сразу для всех выходов
#  (scripts/routes.sh). По умолчанию через Psiphon — только Gemini.
#
#  v3.6: пункт 25 — удалить остатки старого psiphon32 (manual32).
#
#  v3.5: команда psiphon (scripts/psiphon-ai.sh) — свой выход нейросетей через
#  Psiphon со сторожем, вместо скриптов manual32. Меню: раздел «Нейросети», 20–25.
#
#  v3.4: команда target ДОМЕН [IP] (scripts/target-check.sh) — проверка
#  домена на роль Reality target: DNS, ответ сайта, TLS 1.3, h2, сертификат
#  и все его домены. В меню — тот же пункт 3: ввели подсеть — поиск,
#  ввели домен — проверка.
#
#  v3.3: меню перестроено в порядке работы: «Новый сервер» по шагам
#  (тест → таргет → установка), «Рабочая нода», «Обслуживание». Над меню —
#  состояние сервера и подсказка, с какого раздела начинать; предупреждение,
#  если включён суточный тест хостера. Повторная установка на сервере
#  с нодой требует ввести YES (она сбрасывает файрвол).
#
#  v3.2: меню — пункт 13 спрашивает подсеть для поиска таргетов (раньше
#  сканировал только подсеть самого сервера); пункт 15 — обновить mynode;
#  на мосту пункты 16-18 — bridge-allow (доступ входящих нод к порту моста).
#
#  v3.1: команда bridge-check (scripts/bridge-check.sh) — ставится и на
#  старые ноды, где её не было.
#
#  Изменения против v2:
#   - Новые команды: check (проверка ноды, scripts/node-check.sh) и
#     bench (проверка сервера хостера, scripts/host-bench.sh).
#   - Меню: "mynode" без аргументов в терминале или "mynode menu".
#     У каждого пункта указано, какую нагрузку он создаёт на сервер.
#   - check и bench ставят свой скрипт в /usr/local/sbin (node-check,
#     host-bench): ежечасные замеры по cron вызывают их оттуда.
#
#  Изменения v2 против v1:
#   - Временные файлы гарантированно чистятся при ЛЮБОМ выходе.
#   - install-node.sh принимает флаг --panel-ip=IP как альтернативу
#     переменной MYNODE_PANEL_IP.
#
#  Команды:
#    install         Настройка и установка Linux-ноды (на сервере, root)
#    check           Проверка ноды: нагрузка, соединения, настройки (root)
#    bench           Проверка сервера хостера перед установкой ноды (root)
#    scan            Поиск Reality-таргетов (Linux или macOS)
#    menu            Меню со всеми действиями
#    self-install    Установить эту команду глобально как /usr/local/bin/mynode
#    update          Обновить локальную копию mynode
#
#  Сам этот файл не содержит ничего чувствительного и может свободно лежать
#  в публичном репозитории — реальные IP и ключи передаются переменными
#  окружения или флагами в момент запуска, а не хранятся в тексте скрипта.
# =============================================================================

set -Eeuo pipefail

# === Заполнить один раз после создания репозитория ===
GH_USER="SilkTraders"
GH_REPO="sgvpn-scripts"
GH_REF="main"     # ветка или тег. Для боевого использования лучше зафиксировать
                   # тег релиза (например "v1") — тогда 'main' можно править
                   # без риска на лету изменить то, что выполняется прямо сейчас.
# ======================================================

RAW_BASE="https://raw.githubusercontent.com/${GH_USER}/${GH_REPO}/${GH_REF}"
MIRROR_BASE="https://cdn.jsdelivr.net/gh/${GH_USER}/${GH_REPO}@${GH_REF}"
SELF_DEST="/usr/local/bin/mynode"

C_OK=$'\e[32m'; C_WARN=$'\e[33m'; C_ERR=$'\e[31m'; C_OFF=$'\e[0m'
say()  { echo "${C_OK}$*${C_OFF}"; }
warn() { echo "${C_WARN}⚠️  $*${C_OFF}"; }
die()  { echo "${C_ERR}❌ $*${C_OFF}"; exit 1; }

# --- Гарантированная очистка временных файлов ---
# Не "local tmp" внутри функций: под set -e при ненулевом коде выхода
# команда после "bash "$TMP_FILE" ..." не выполняется, и локальная
# переменная всё равно исчезает по возврату из функции — trap на EXIT
# срабатывает независимо от того, как именно скрипт завершился.
TMP_FILE=""
trap 'rm -f "${TMP_FILE:-}"' EXIT

usage() {
cat <<USAGE
mynode — управление нодами SG VPN

Команды:
  menu                Меню со всеми действиями (то же, что mynode без аргументов)
  install [опции]     Установка Linux-ноды (требует root)
  check [опции]       Проверка ноды (требует root)
  bench [опции]       Проверка сервера хостера (требует root)
  bridge-check IP [ПОРТ] [SNI]  Доходит ли входящая нода до моста (требует root)
  scan [опции]        Поиск Reality-таргетов (Linux и macOS)
  target ДОМЕН [IP]   Проверка домена на роль Reality target (Linux и macOS)
  warp КОМАНДА        WARP для отдельных сайтов: install | status | restart | uninstall [--force]
  routes [КОМАНДА]    Что через какой выход: rules psiphon|warp | list | add ЧТО ВЫХОД | del ЧТО | profile [ВЫХОД]
  psiphon КОМАНДА     Нейросети через Psiphon: install | status | profile | region CC|auto | restart | log | uninstall [--restore-old] [--force] | cleanup-old
  self-install        Установить эту команду глобально как 'mynode'
  update              Обновить локальную копию до текущей версии из репозитория
  help                Эта справка

Опции install:
  --panel-ip=IP        IP панели — альтернатива переменной MYNODE_PANEL_IP.

Опции check (нагрузку на сервер не создаёт):
  (без опций)          полный отчёт на экран, ≈10 секунд
  --history            журнал ежечасных замеров
  --install            включить ежечасные замеры
  --uninstall          выключить ежечасные замеры

Опции bench:
  --quick              без нагрузки на процессор: паспорт, сеть, IP
  (без опций)          полный тест, ≈35 секунд грузит ВСЕ ядра
  --watch              суточный тест пустого сервера (нагрузка 15 с раз в час)
  --history            журнал суточного теста
  --unwatch            выключить суточный тест
  --iperf-server [IP]  ждать замер скорости от другого своего сервера
  --iperf-client IP    замерить скорость до другого своего сервера
  --to IP:ПОРТ         добавить свою точку в замер задержки

Примеры:
  MYNODE_PANEL_IP=1.2.3.4 sudo -E mynode install
  sudo mynode check
  sudo mynode bench --quick
  mynode scan --subnet 91.234.56.0/24
  mynode target example.com
  mynode psiphon install

Первый запуск (без установки):
  bash <(curl -fsSL ${RAW_BASE}/mynode.sh) install
  bash <(curl -fsSL ${RAW_BASE}/mynode.sh) bench --quick
USAGE
}

# fetch <путь-в-репозитории> <куда-сохранить>
# Сначала GitHub напрямую, при неудаче — зеркало jsDelivr (на случай блокировки).
fetch() {
    local path="$1" dest="$2"
    if curl -fsSL --max-time 20 -o "$dest" "${RAW_BASE}/${path}" 2>/dev/null; then
        return 0
    fi
    warn "GitHub недоступен, пробую зеркало jsDelivr..."
    curl -fsSL --max-time 20 -o "$dest" "${MIRROR_BASE}/${path}"
}

cmd_install() {
    [[ "$EUID" -eq 0 ]] || die "install требует root. Запустите: sudo -E mynode install (флаг -E сохраняет MYNODE_PANEL_IP при переходе в root; если на этом хосте всё равно не долетает — используйте sudo -E mynode install --panel-ip=IP)"
    if node_installed; then
        warn "На этом сервере уже стоит нода. Повторная установка сбросит файрвол (ufw)"
        warn "и откроет пустой docker-compose.yml. Для рабочей ноды это не нужно."
        [[ -t 0 ]] || die "Повторная установка без терминала запрещена."
        local ans; read -r -p "Точно переустановить? Введите YES: " ans
        [[ "$ans" == "YES" ]] || die "Отменено."
    fi
    say "Загрузка install-node.sh (${GH_REF})..."
    TMP_FILE="$(mktemp)"
    fetch "scripts/install-node.sh" "$TMP_FILE" || die "Не удалось скачать install-node.sh"
    chmod +x "$TMP_FILE"
    bash "$TMP_FILE" "$@"
}

cmd_psiphon() {
    [[ "$(uname -s)" == "Linux" ]] || die "psiphon работает только на Linux-сервере."
    [[ "$EUID" -eq 0 ]] || die "psiphon требует root — запустите через sudo."
    say "Загрузка psiphon-ai.sh (${GH_REF})..."
    TMP_FILE="$(mktemp)"
    fetch "scripts/psiphon-ai.sh" "$TMP_FILE" || die "Не удалось скачать psiphon-ai.sh"
    bash "$TMP_FILE" "${@:-status}"
}

cmd_warp() {
    [[ "$(uname -s)" == "Linux" ]] || die "warp работает только на Linux-сервере."
    [[ "$EUID" -eq 0 ]] || die "warp требует root — запустите через sudo."
    say "Загрузка warp-out.sh (${GH_REF})..."
    TMP_FILE="$(mktemp)"
    fetch "scripts/warp-out.sh" "$TMP_FILE" || die "Не удалось скачать warp-out.sh"
    bash "$TMP_FILE" "${@:-status}"
}

cmd_routes() {
    [[ "$(uname -s)" == "Linux" ]] || die "routes работает только на Linux-сервере."
    [[ "$EUID" -eq 0 ]] || die "routes требует root — запустите через sudo."
    say "Загрузка routes.sh (${GH_REF})..."
    TMP_FILE="$(mktemp)"
    fetch "scripts/routes.sh" "$TMP_FILE" || die "Не удалось скачать routes.sh"
    bash "$TMP_FILE" "${@:-list}"
}

cmd_target() {
    say "Загрузка target-check.sh (${GH_REF})..."
    TMP_FILE="$(mktemp)"
    fetch "scripts/target-check.sh" "$TMP_FILE" || die "Не удалось скачать target-check.sh"
    bash "$TMP_FILE" "$@"
}

cmd_scan() {
    say "Загрузка scan-target.sh (${GH_REF})..."
    TMP_FILE="$(mktemp)"
    fetch "scripts/scan-target.sh" "$TMP_FILE" || die "Не удалось скачать scan-target.sh"
    chmod +x "$TMP_FILE"
    bash "$TMP_FILE" "$@"
}

# run_tool <путь-в-репозитории> <имя-в-/usr/local/sbin> [аргументы]
# Ставит свежую версию скрипта в /usr/local/sbin и запускает её.
# Локальная копия нужна потому, что ежечасные замеры по cron вызывают
# именно её. Если репозиторий недоступен, а копия уже есть — работает она.
run_tool() {
    local path="$1" name="$2"; shift 2
    local dest="/usr/local/sbin/$name"
    [[ "$(uname -s)" == "Linux" ]] || die "$name работает только на Linux-сервере."
    [[ "$EUID" -eq 0 ]] || die "$name требует root — запустите ту же команду через sudo."
    TMP_FILE="$(mktemp)"
    if fetch "$path" "$TMP_FILE" && [[ -s "$TMP_FILE" ]]; then
        install -m 755 "$TMP_FILE" "$dest"
        rm -f "$TMP_FILE"   # меню вызывает run_tool в подоболочке, trap EXIT там не действует
    elif [[ -x "$dest" ]]; then
        warn "Не удалось скачать $path — запускаю уже установленную копию."
    else
        die "Не удалось скачать $path"
    fi
    "$dest" "$@"
}

cmd_check() { run_tool "scripts/node-check.sh" "node-check" "$@"; }
cmd_bench() { run_tool "scripts/host-bench.sh" "host-bench" "$@"; }
cmd_bridge_check() { run_tool "scripts/bridge-check.sh" "bridge-check" "$@"; }

# --- Меню ---
# Все пункты сразу, по порядку работы: новый сервер → рабочая нода →
# Psiphon и WARP → обслуживание. Справа — нагрузка на сервер.
# Над меню — что это за сервер, что на нём стоит, и напоминания.
ask() { local v; read -r -p "$1" v; echo "$v"; }

# Нода установлена: есть непустой compose или работает Xray.
node_installed() { [[ -s /opt/remnanode/docker-compose.yml ]] || pgrep -x rw-core >/dev/null 2>&1; }
# Мост: только на нём install-node.sh ставит bridge-allow.
is_bridge() { command -v bridge-allow >/dev/null 2>&1; }
has_psiphon() { [[ -x /usr/local/sbin/psiphon-ai ]]; }
has_warp() { command -v warp-cli >/dev/null 2>&1; }

menu_status() {
    local s
    if node_installed; then
        if pgrep -x rw-core >/dev/null 2>&1; then s="нода работает"
        else s="нода установлена, но Xray НЕ запущен — пункт 10"; fi
        if is_bridge; then s="$s, мост"; fi
        echo " Этот сервер: $s · Psiphon: $(has_psiphon && echo есть || echo нет) · WARP: $(has_warp && echo есть || echo нет)"
    else
        echo " Этот сервер: нода не установлена → пункты 1–4 по порядку"
    fi
    if [[ -f /etc/cron.d/host-bench ]]; then
        echo "${C_WARN} ⚠️  Суточный тест хостера ВКЛЮЧЁН — выключите до установки ноды: пункт 7${C_OFF}"
    fi
    if node_installed && [[ ! -f /etc/cron.d/node-check ]]; then
        echo "${C_WARN} ⚠️  Ежечасные замеры ноды выключены — включить: пункт 26${C_OFF}"
    fi
    return 0
}

# Пункт 16: проверить всё, что стоит из Psiphon и WARP
cmd_exits_check() {
    if ! has_psiphon && ! has_warp; then
        warn "Ни Psiphon, ни WARP на этом сервере нет. Поставить: пункт 20 (Psiphon), пункт 21 (WARP)."
        return 0
    fi
    if has_psiphon; then echo ""; echo "████ PSIPHON (Gemini)"; ( cmd_psiphon status ); fi
    if has_warp;    then echo ""; echo "████ WARP (отдельные сайты)"; ( cmd_warp status ); fi
}

cmd_menu() {
    local c ip port sni sub
    while true; do
        echo ""
        echo "================  mynode  ================    нагрузка на сервер"
        menu_status
        cat <<'MENU'

 НОВЫЙ СЕРВЕР — по шагам сверху вниз
  1) Тест хостера: быстрый                    нет, ≈150 МБ трафика
  2) Тест хостера: полный                     ВСЕ ЯДРА ≈35 с
  3) Reality-таргет: поиск или проверка       скан подсети / нет
  4) Установка ноды                           только на новом сервере
     Если сомневаешься в хостере:
  5) Суточный тест хостера: включить          ВСЕ ЯДРА 15 с раз в час
  6) Суточный тест хостера: журнал            нет
  7) Суточный тест хостера: выключить         нет
  8) Скорость между серверами: ждать          канал, 20 с
  9) Скорость между серверами: замерить       канал, 20 с

 РАБОЧАЯ НОДА
 10) Проверка ноды                            нет (замер 10 с)
 11) Журнал замеров ноды                      нет
 12) Связь с мостом                           нет (запуск на входящей ноде)
MENU
        if is_bridge; then
            cat <<'BMENU'
 13) Мост: открыть доступ входящей ноде       нет
 14) Мост: для кого открыт                    нет
 15) Мост: закрыть доступ входящей ноде       нет
BMENU
        else
            echo " (13–15 — доступ к мосту: появляются только на мосту)"
        fi
        cat <<'TAIL'

 PSIPHON И WARP — мост и нода прямого выхода
 16) Проверка: Gemini и сайты работают?       нет, ≈1 МБ трафика
 17) Правила для профиля: Psiphon             нет
 18) Правила для профиля: WARP                нет
 19) Сменить страну Psiphon                   нет; Gemini пропадёт на ≈1 мин
 20) Поставить / обновить Psiphon             нет; Gemini пропадёт на ≈1 мин
 21) Поставить / обновить WARP                нет
 22) Удалить Psiphon                          нет
 23) Удалить WARP                             нет
 24) Удалить остатки manual32 (psiphon32)     нет

 ОБСЛУЖИВАНИЕ
 25) Обновить mynode                          нет
 26) Ежечасные замеры ноды: включить          нет
 27) Ежечасные замеры ноды: выключить         нет
 28) Справка по командам и опциям             нет
  0) Выход
TAIL
        c="$(ask 'Номер: ')"
        # В подоболочке: ошибка одного пункта не закрывает меню.
        case "$c" in
            1)  ( cmd_bench --quick ) ;;
            2)  ( cmd_bench ) ;;
            3)  echo " Подсеть (1.2.3.0/24) — найти кандидатов; домен (site.com) — проверить его."
                sub="$(ask 'Подсеть или домен (пусто = подсеть этого сервера): ')"
                if [[ -z "$sub" ]]; then
                    ( cmd_scan )
                elif [[ "$sub" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]]; then
                    ( cmd_scan --subnet "$sub" )
                else
                    ip="$(ask 'IP, к которому подключаться (пусто = по DNS): ')"
                    # shellcheck disable=SC2086
                    ( cmd_target "$sub" $ip )
                fi ;;
            4)  ( cmd_install ) ;;
            5)  ( cmd_bench --watch ) ;;
            6)  ( cmd_bench --history ) ;;
            7)  ( cmd_bench --unwatch ) ;;
            8)  ip="$(ask 'IP сервера, с которого придёт замер (нужен, если включён ufw): ')"
                # shellcheck disable=SC2086
                ( cmd_bench --iperf-server $ip ) ;;
            9)  ip="$(ask 'IP сервера, который ждёт замер: ')"; ( cmd_bench --iperf-client "$ip" ) ;;
            10) ( cmd_check ) ;;
            11) ( cmd_check --history ) ;;
            12) ip="$(ask 'IP моста: ')"; port="$(ask 'Порт моста [2087]: ')"; sni="$(ask 'SNI моста (можно пусто): ')"
                # shellcheck disable=SC2086
                ( cmd_bridge_check "$ip" "${port:-2087}" $sni ) ;;
            13|14|15)
                if ! is_bridge; then
                    warn "Эти пункты работают только на мосту (bridge-allow ставит установка с ролью 2)."
                elif [[ "$c" == 14 ]]; then
                    ( bridge-allow -l )
                else
                    ip="$(ask 'IP входящей ноды: ')"
                    if [[ "$c" == 13 ]]; then ( bridge-allow "$ip" ); else ( bridge-allow -d "$ip" ); fi
                fi ;;
            16) cmd_exits_check ;;
            17) ( cmd_routes rules psiphon ) ;;
            18) ( cmd_routes rules warp ) ;;
            19) sub="$(ask 'Страна выхода Psiphon (DE, NL, FR…; auto — подобрать самому): ')"
                [[ -n "$sub" ]] && ( cmd_psiphon region "$sub" ) ;;
            20) ( cmd_psiphon install ) ;;
            21) ( cmd_warp install ) ;;
            22) if [[ "$(ask 'Удалить Psiphon? Введите YES: ')" == "YES" ]]; then
                    if [[ "$(ask 'Включить обратно старый psiphon32 (manual32), если он был? (y/N): ')" =~ ^[YyДд]$ ]]; then
                        ( cmd_psiphon uninstall --restore-old )
                    else
                        ( cmd_psiphon uninstall ) || {
                            [[ "$(ask 'Удалить всё равно (Gemini у клиентов перестанет открываться)? Введите YES: ')" == "YES" ]] \
                                && ( cmd_psiphon uninstall --force ); }
                    fi
                else warn "Отменено."; fi ;;
            23) if [[ "$(ask 'Удалить WARP? Введите YES: ')" == "YES" ]]; then
                    ( cmd_warp uninstall ) || {
                        [[ "$(ask 'Удалить всё равно (эти сайты у клиентов перестанут открываться)? Введите YES: ')" == "YES" ]] \
                            && ( cmd_warp uninstall --force ); }
                else warn "Отменено."; fi ;;
            24) if [[ "$(ask 'Удалить остатки psiphon32 (manual32) насовсем? Введите YES: ')" == "YES" ]]; then
                    ( cmd_psiphon cleanup-old )
                else warn "Отменено."; fi ;;
            25) ( cmd_update ) && say "Если версия обновилась — выйдите (0) и снова запустите mynode: новое меню появится только после перезапуска." ;;
            26) ( cmd_check --install ) ;;
            27) ( cmd_check --uninstall ) ;;
            28) usage ;;
            0|q|"") return 0 ;;
            *)  warn "Нет такого пункта." ;;
        esac || true
        read -r -p "Enter — вернуться в меню… " _
    done
}

cmd_self_install() {
    say "Загрузка mynode.sh (${GH_REF})..."
    TMP_FILE="$(mktemp)"
    fetch "mynode.sh" "$TMP_FILE" || die "Не удалось скачать mynode.sh"
    chmod +x "$TMP_FILE"

    local dest_dir; dest_dir="$(dirname "$SELF_DEST")"
    if [[ -w "$dest_dir" ]]; then
        mv "$TMP_FILE" "$SELF_DEST"
    elif command -v sudo >/dev/null 2>&1; then
        say "Нужны права на запись в $dest_dir — запрошу sudo."
        sudo mv "$TMP_FILE" "$SELF_DEST"
        sudo chmod +x "$SELF_DEST"
    else
        die "Нет прав на запись в $dest_dir и нет sudo. Скопируйте файл вручную."
    fi
    chmod +x "$SELF_DEST" 2>/dev/null || true

    say "Готово. Команда 'mynode' установлена."
    echo "Проверьте: mynode help"

    # /usr/local/bin обычно уже в PATH, но на некоторых системах — нет.
    if ! command -v mynode >/dev/null 2>&1; then
        warn "$dest_dir не найден в PATH."
        echo "Добавьте в ~/.zshrc или ~/.bashrc:"
        echo '  export PATH="/usr/local/bin:$PATH"'
    fi
}

cmd_update() {
    TMP_FILE="$(mktemp)"
    fetch "mynode.sh" "$TMP_FILE" || die "Не удалось скачать актуальную версию"
    chmod +x "$TMP_FILE"

    if [[ -f "$SELF_DEST" ]] && diff -q "$SELF_DEST" "$TMP_FILE" >/dev/null 2>&1; then
        say "Уже установлена актуальная версия (${GH_REF})."
        return 0
    fi

    if [[ -f "$SELF_DEST" ]]; then
        warn "Найдены отличия от установленной версии:"
        diff "$SELF_DEST" "$TMP_FILE" || true
        echo ""
    fi

    read -r -p "Установить эту версию как $SELF_DEST? (y/N): " ans
    if ! [[ "$ans" =~ ^[Yy]$ ]]; then
        say "Отменено."; return 0
    fi

    local dest_dir; dest_dir="$(dirname "$SELF_DEST")"
    if [[ -w "$dest_dir" ]]; then
        mv "$TMP_FILE" "$SELF_DEST"
    else
        sudo mv "$TMP_FILE" "$SELF_DEST"
    fi
    chmod +x "$SELF_DEST" 2>/dev/null || sudo chmod +x "$SELF_DEST"
    say "Обновлено до ${GH_REF}."
}

# Без аргументов: в терминале — меню, иначе (например, через pipe) — справка.
if [[ $# -eq 0 ]]; then
    if [[ -t 0 && -t 1 ]]; then set -- menu; else set -- help; fi
fi

case "$1" in
    install)      shift; cmd_install "$@" ;;
    check)        shift; cmd_check "$@" ;;
    bench)        shift; cmd_bench "$@" ;;
    bridge-check) shift; cmd_bridge_check "$@" ;;
    scan)         shift; cmd_scan "$@" ;;
    target)       shift; cmd_target "$@" ;;
    psiphon)      shift; cmd_psiphon "$@" ;;
    warp)         shift; cmd_warp "$@" ;;
    routes)       shift; cmd_routes "$@" ;;
    menu)         cmd_menu ;;
    self-install) cmd_self_install ;;
    update)       cmd_update ;;
    help|-h|--help) usage ;;
    *) echo "Неизвестная команда: $1"; echo ""; usage; exit 1 ;;
esac
