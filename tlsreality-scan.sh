
#!/usr/bin/env bash

set -Eeuo pipefail
# Подключаем отдельный канал для пользовательского ввода
if [[ ! -r /dev/tty ]]; then
    echo "Ошибка: скрипт необходимо запускать из терминала."
    exit 1
fi

exec 3</dev/tty
VERSION="0.2.1"
BIN="RealiTLScanner-linux-64"
URL="https://github.com/XTLS/RealiTLScanner/releases/download/v${VERSION}/${BIN}"

WORKDIR="/opt/tlsreality-scanner"
LOG="${WORKDIR}/scan.log"
CSV="${WORKDIR}/results.csv"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

clear

echo -e "${CYAN}"
echo "=============================================="
echo "          TLS REALITY SCANNER"
echo "=============================================="
echo -e "${NC}"

# Проверка root
if [[ $EUID -ne 0 ]]; then
    echo -e "${RED}Запусти скрипт от root:${NC}"
    echo "sudo bash tlsreality-scan.sh"
    exit 1
fi

# Проверка зависимостей
for cmd in wget ip timeout python3; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo -e "${YELLOW}Устанавливаю $cmd...${NC}"
        apt-get update -qq
        apt-get install -y "$cmd"
    fi
done

mkdir -p "$WORKDIR"
cd "$WORKDIR"

# ==============================================
# АВТОМАТИЧЕСКОЕ ОПРЕДЕЛЕНИЕ IP
# ==============================================

echo -e "${CYAN}Определяю IP сервера...${NC}"

ROUTE=$(ip -4 route get 1.1.1.1 2>/dev/null || true)

SERVER_IP=$(awk '{
    for (i=1; i<=NF; i++) {
        if ($i=="src") {
            print $(i+1)
            exit
        }
    }
}' <<< "$ROUTE")

# Резервный способ
if [[ -z "$SERVER_IP" ]]; then
    SERVER_IP=$(ip -4 -o addr show scope global |
        awk 'NR==1 {split($4,a,"/"); print a[1]}')
fi

if [[ -z "$SERVER_IP" ]]; then
    echo -e "${RED}Не удалось определить IP сервера.${NC}"
    exit 1
fi

# Проверка IPv4
if ! python3 -c '
import ipaddress
import sys
try:
    ip = ipaddress.ip_address(sys.argv[1])
    if ip.version != 4:
        raise ValueError("Нужен IPv4")
except ValueError as e:
    print("Ошибка IP:", e)
    sys.exit(1)
' "$SERVER_IP"; then
    exit 1
fi

echo
echo -e "${GREEN}IP сервера:${NC} $SERVER_IP"
echo -e "${GREEN}Режим:${NC} Infinity Mode"
echo -e "${GREEN}CIDR:${NC} не используется"

# ==============================================
# ВЫБОР ВРЕМЕНИ
# ==============================================
echo
echo -e "${BOLD}Выбери продолжительность сканирования:${NC}"
echo
echo "  1) 30 секунд"
echo "  2) 60 секунд"
echo "  3) 90 секунд"
echo "  4) 120 секунд"
echo "  5) 180 секунд"
echo

while true; do
    read -r -p "Твой выбор [1-5]: " CHOICE <&3

    case "$CHOICE" in
        1) DURATION=30; break ;;
        2) DURATION=60; break ;;
        3) DURATION=90; break ;;
        4) DURATION=120; break ;;
        5) DURATION=180; break ;;
        *)
            echo -e "${RED}Неверный выбор. Попробуй ещё раз.${NC}"
            ;;
    esac
done
# ==============================================
# ЗАГРУЗКА СКАНЕРА
# ==============================================

if [[ ! -s "$BIN" ]]; then
    echo
    echo -e "${CYAN}Загружаю RealiTLScanner v${VERSION}...${NC}"

    if ! wget --https-only --show-progress "$URL" -O "$BIN"; then
        rm -f "$BIN"
        echo -e "${RED}Ошибка загрузки сканера.${NC}"
        exit 1
    fi
fi

chmod +x "$BIN"

# ==============================================
# ПОДТВЕРЖДЕНИЕ
# ==============================================

echo
echo "=============================================="
echo " IP:          $SERVER_IP"
echo " Режим:       Infinity Mode"
echo " Время:       ${DURATION} секунд"
echo " Потоки:      2"
echo " Порт:        443"
echo "=============================================="
echo

read -r -p "Начать сканирование? [y/N]: " CONFIRM <&3

if [[ ! "$CONFIRM" =~ ^[YyДд]$ ]]; then
    echo "Отменено."
    exit 0
fi

# ==============================================
# ЗАПУСК СКАНИРОВАНИЯ
# ==============================================

rm -f "$LOG" "$CSV"

echo
echo -e "${GREEN}СКАНИРОВАНИЕ ЗАПУЩЕНО${NC}"
echo -e "${YELLOW}Ограничение времени: ${DURATION} секунд${NC}"
echo

START=$(date +%s)

set +e

timeout \
    --signal=INT \
    --kill-after=5s \
    "${DURATION}s" \
    "./$BIN" \
    -addr "$SERVER_IP" \
    -thread 2 \
    -timeout 3 \
    -out "$CSV" \
    > "$LOG" 2>&1

EXIT_CODE=$?

set -e

END=$(date +%s)
ELAPSED=$((END - START))

echo
echo -e "${YELLOW}Сканирование остановлено.${NC}"

if [[ $EXIT_CODE -eq 124 || $EXIT_CODE -eq 130 ]]; then
    echo -e "${GREEN}Время сканирования завершено.${NC}"
elif [[ $EXIT_CODE -ne 0 ]]; then
    echo -e "${YELLOW}Код завершения: $EXIT_CODE${NC}"
fi

# ==============================================
# СТАТИСТИКА CERT_DOMAIN
# ==============================================

echo
echo -e "${CYAN}Подсчитываю обнаруженные домены...${NC}"

python3 - "$LOG" "$CSV" <<'PY'
import csv
import os
import re
import sys
from collections import Counter

logfile = sys.argv[1]
csvfile = sys.argv[2]

domains = Counter()

# Основной источник — журнал успешных TLS-подключений.
# Он сохраняется даже при принудительной остановке сканера.

pattern = re.compile(
    r'\bConnected to target\b.*?\bdomain=(?:"([^"]+)"|(\S+))'
)

if os.path.isfile(logfile):
    with open(logfile, encoding="utf-8", errors="replace") as f:
        for line in f:
            match = pattern.search(line)
            if match:
                domain = (match.group(1) or match.group(2)).strip()
                if domain:
                    domains[domain] += 1

# Резервный источник — CSV, если в журнале нет результатов.
if not domains and os.path.isfile(csvfile):
    try:
        with open(
            csvfile,
            encoding="utf-8-sig",
            newline=""
        ) as f:
            reader = csv.DictReader(f)

            for row in reader:
                domain = (row.get("CERT_DOMAIN") or "").strip()
                if domain:
                    domains[domain] += 1

    except (OSError, csv.Error) as e:
        print("Ошибка чтения CSV:", e)

# Вывод
print()
print("=" * 68)
print("                 CERT-DOMAIN STATISTICS")
print("=" * 68)

if not domains:
    print("Домены не обнаружены.")
else:
    width = max(15, min(55, max(len(d) for d in domains)))

    print(f"{'ДОМЕН':<{width}} | {'СЧЁТЧИК':>12}")
    print("-" * (width + 16))

    for domain, count in sorted(
        domains.items(),
        key=lambda item: (-item[1], item[0])
    ):
        print(f"{domain:<{width}} | {count:>12}")

    print("-" * (width + 16))

print(f"Уникальных доменов: {len(domains)}")
print(f"Всего обнаружений:  {sum(domains.values())}")

print("=" * 68)
PY

# ==============================================
# ЗАВЕРШЕНИЕ
# ==============================================

echo
echo -e "${GREEN}"
echo "=============================================="
echo "          СКАНИРОВАНИЕ ЗАВЕРШЕНО"
echo "=============================================="
echo -e "${NC}"

echo "IP сервера:       $SERVER_IP"
echo "Режим:            Infinity Mode"
echo "Время:            ${ELAPSED} сек."
echo "Лог:              $LOG"
echo "CSV:              $CSV"

echo
