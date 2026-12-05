
#!/usr/bin/env bash

set -Eeuo pipefail

# ==============================================
# TLS REALITY SCANNER
# Ubuntu 24.04
# ==============================================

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

# Установка необходимых утилит
echo -e "${CYAN}Проверка зависимостей...${NC}"

for cmd in wget ip timeout python3; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo -e "${YELLOW}Устанавливаю $cmd...${NC}"
        apt-get update -qq
        apt-get install -y "$cmd"
    fi
done

mkdir -p "$WORKDIR"
cd "$WORKDIR"

# Определение интерфейса
IFACE=$(ip -4 route show default | awk 'NR==1 {print $5}')

if [[ -z "$IFACE" ]]; then
    echo -e "${RED}Не удалось определить сетевой интерфейс.${NC}"
    exit 1
fi

# Определение IPv4 и CIDR
DETECTED_CIDR=$(ip -4 -o addr show dev "$IFACE" scope global |
    awk 'NR==1 {print $4}')

if [[ -z "$DETECTED_CIDR" ]]; then
    echo -e "${RED}Не удалось определить IPv4/CIDR.${NC}"
    exit 1
fi

SERVER_IP="${DETECTED_CIDR%/*}"

echo
echo -e "${GREEN}Сетевой интерфейс:${NC} $IFACE"
echo -e "${GREEN}IP сервера:${NC} $SERVER_IP"
echo -e "${GREEN}Обнаруженный CIDR:${NC} $DETECTED_CIDR"

# Выбор CIDR
echo
echo -e "${YELLOW}Укажи CIDR, который разрешено сканировать.${NC}"
echo "Для использования обнаруженного диапазона нажми Enter."

read -r -p "CIDR [$DETECTED_CIDR]: " CIDR
CIDR="${CIDR:-$DETECTED_CIDR}"

# Исправленная проверка CIDR
if ! python3 -c '
import ipaddress
import sys

try:
    network = ipaddress.ip_network(sys.argv[1], strict=False)

    if network.version != 4:
        raise ValueError("Требуется IPv4 CIDR")

    if network.num_addresses > 65536:
        raise ValueError("Диапазон слишком большой (максимум 65536 адресов)")

except ValueError as e:
    print("Ошибка CIDR:", e)
    sys.exit(1)
' "$CIDR"; then
    exit 1
fi

# Выбор времени
echo
echo -e "${BOLD}Выбери продолжительность сканирования:${NC}"
echo
echo "  1) 30 секунд"
echo "  2) 60 секунд"
echo "  3) 90 секунд"
echo "  4) 120 секунд"
echo "  5) 180 секунд"
echo

read -r -p "Твой выбор [1-5]: " CHOICE

case "$CHOICE" in
    1) DURATION=30 ;;
    2) DURATION=60 ;;
    3) DURATION=90 ;;
    4) DURATION=120 ;;
    5) DURATION=180 ;;
    *)
        echo -e "${RED}Неверный выбор.${NC}"
        exit 1
        ;;
esac

# Загрузка сканера
if [[ ! -s "$BIN" ]]; then
    echo
    echo -e "${CYAN}Загружаю RealiTLScanner v${VERSION}...${NC}"

    if ! wget --https-only --show-progress "$URL" -O "$BIN"; then
        rm -f "$BIN"
        echo -e "${RED}Ошибка загрузки сканера.${NC}"
        exit 1
    fi

    chmod +x "$BIN"
fi

# Проверка исполняемого файла
if [[ ! -x "$BIN" ]]; then
    chmod +x "$BIN"
fi

echo
echo -e "${GREEN}Сканер готов к работе.${NC}"
echo
echo "=============================================="
echo " CIDR:       $CIDR"
echo " Время:      ${DURATION} секунд"
echo " Потоков:    5"
echo " Порт:       443"
echo "=============================================="
echo

read -r -p "Начать сканирование? [y/N]: " CONFIRM

if [[ ! "$CONFIRM" =~ ^[YyДд]$ ]]; then
    echo "Сканирование отменено."
    exit 0
fi

# Удаление результатов предыдущего запуска
rm -f "$LOG" "$CSV"

# Запуск сканирования
echo
echo -e "${GREEN}СКАНИРОВАНИЕ ЗАПУЩЕНО${NC}"
echo -e "${YELLOW}Продолжительность: ${DURATION} секунд${NC}"
echo

START=$(date +%s)

set +e

timeout \
    --signal=TERM \
    --kill-after=5s \
    "${DURATION}s" \
    "./$BIN" \
    -addr "$CIDR" \
    -thread 5 \
    -timeout 3 \
    -v \
    -out "$CSV" \
    > "$LOG" 2>&1

EXIT_CODE=$?

set -e

END=$(date +%s)
ELAPSED=$((END - START))

echo
echo -e "${YELLOW}Сканирование остановлено.${NC}"

if [[ $EXIT_CODE -eq 124 ]]; then
    echo -e "${GREEN}Время сканирования истекло.${NC}"
elif [[ $EXIT_CODE -ne 0 ]]; then
    echo -e "${YELLOW}Сканер завершился с кодом: $EXIT_CODE${NC}"
fi

# Формирование статистики из CSV
echo
echo -e "${CYAN}Формирую итоговый отчет...${NC}"

python3 - "$CSV" <<'PY'
import csv
import os
import sys
from collections import Counter

filename = sys.argv[1]
domains = Counter()

if os.path.isfile(filename) and os.path.getsize(filename) > 0:
    try:
        with open(
            filename,
            "r",
            encoding="utf-8-sig",
            newline=""
        ) as f:
            reader = csv.DictReader(f)

            if reader.fieldnames and "CERT_DOMAIN" in reader.fieldnames:
                for row in reader:
                    domain = (row.get("CERT_DOMAIN") or "").strip()

                    if domain:
                        domains[domain] += 1

    except (OSError, csv.Error) as e:
        print(f"Ошибка чтения CSV: {e}")

print()
print("=" * 68)
print("                 CERT-DOMAIN STATISTICS")
print("=" * 68)

if not domains:
    print("Результатов не обнаружено.")
else:
    width = max(
        12,
        min(55, max(len(d) for d in domains))
    )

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

# Финальная информация
echo
echo -e "${GREEN}"
echo "=============================================="
echo "          СКАНИРОВАНИЕ ЗАВЕРШЕНО"
echo "=============================================="
echo -e "${NC}"

echo "IP сервера:       $SERVER_IP"
echo "CIDR:             $CIDR"
echo "Время выполнения: ${ELAPSED} сек."
echo "Лог:              $LOG"
echo "CSV:              $CSV"

echo
