
#!/usr/bin/env bash

set -Eeuo pipefail

VERSION="0.2.1"
BIN="RealiTLScanner-linux-64"
URL="https://github.com/XTLS/RealiTLScanner/releases/download/v${VERSION}/${BIN}"

WORKDIR="${HOME}/tlsreality-scanner"
LOG="${WORKDIR}/scan.log"
CSV="${WORKDIR}/results.csv"

# Цвета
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
    echo -e "${RED}Запусти скрипт от root.${NC}"
    echo "Пример: sudo bash tlsreality-scan.sh"
    exit 1
fi

# Проверка утилит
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

SERVER_IP=$(ip -4 -o addr show dev "$IFACE" scope global |
    awk 'NR==1 {split($4,a,"/"); print a[1]}')

DETECTED_CIDR=$(ip -4 -o addr show dev "$IFACE" scope global |
    awk 'NR==1 {print $4}')

if [[ -z "$SERVER_IP" || -z "$DETECTED_CIDR" ]]; then
    echo -e "${RED}Не удалось определить IPv4/CIDR.${NC}"
    exit 1
fi

echo -e "${GREEN}Сетевой интерфейс:${NC} $IFACE"
echo -e "${GREEN}IP сервера:${NC} $SERVER_IP"
echo -e "${GREEN}Обнаруженный CIDR:${NC} $DETECTED_CIDR"

echo
echo -e "${YELLOW}Укажи CIDR, который разрешено сканировать.${NC}"
echo "Для использования обнаруженного диапазона нажми Enter."
read -r -p "CIDR [$DETECTED_CIDR]: " CIDR
CIDR="${CIDR:-$DETECTED_CIDR}"

# Проверка CIDR
python3 - "$CIDR" <<'PY'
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
PY

if [[ $? -ne 0 ]]; then
    exit 1
fi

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
if [[ ! -x "$BIN" ]]; then
    echo
    echo -e "${CYAN}Загружаю RealiTLScanner v${VERSION}...${NC}"

    wget -q --show-progress "$URL" -O "$BIN"
    chmod +x "$BIN"
fi

echo
echo -e "${GREEN}Сканер готов.${NC}"
echo
echo "----------------------------------------------"
echo " CIDR:       $CIDR"
echo " Время:      ${DURATION} секунд"
echo " Порт:       443"
echo " Режим:      Ограниченное сканирование CIDR"
echo "----------------------------------------------"
echo

read -r -p "Начать сканирование? [y/N]: " CONFIRM

if [[ ! "$CONFIRM" =~ ^[YyДд]$ ]]; then
    echo "Отменено."
    exit 0
fi

# Запуск с ограничением времени
echo
echo -e "${GREEN}Сканирование запущено!${NC}"
echo

START=$(date +%s)

set +e
timeout --signal=TERM --kill-after=3s "${DURATION}s" \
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

# Извлечение cert-domain из журнала.
# Это позволяет учитывать успешные TLS-соединения,
# даже если процесс остановлен до завершения диапазона.

echo
echo -e "${CYAN}Формирую статистику доменов...${NC}"

python3 - "$LOG" <<'PY'
import re
import sys
from collections import Counter

logfile = sys.argv[1]
domains = Counter()

with open(logfile, encoding="utf-8", errors="replace") as f:
    for line in f:
        match = re.search(r'cert-domain=(?:"([^"]+)"|(\S+))', line)
        if match:
            domain = (match.group(1) or match.group(2)).strip()
            if domain:
                domains[domain] += 1

print()
print("=" * 58)
print("             CERT-DOMAIN STATISTICS")
print("=" * 58)
print(f"{'ДОМЕН':<42} | {'СЧЁТЧИК':>10}")
print("-" * 58)

if not domains:
    print("Результатов не обнаружено.")
else:
    for domain, count in sorted(
        domains.items(),
        key=lambda item: (-item[1], item[0])
    ):
        print(f"{domain:<42} | {count:>10}")

print("-" * 58)
print(f"Уникальных доменов: {len(domains)}")
print(f"Всего обнаружений:  {sum(domains.values())}")
print("=" * 58)
PY

echo
echo -e "${GREEN}СКАНИРОВАНИЕ ЗАВЕРШЕНО${NC}"
echo
echo "Время выполнения: ${ELAPSED} сек."
echo "CIDR:             ${CIDR}"
echo "Лог:              ${LOG}"
echo "CSV:              ${CSV}"
echo
