# TLS Reality Scanner

### Быстрый запуск на Ubuntu 24.04

```bash
curl -fsSL https://raw.githubusercontent.com/SSp0tt3r/auto_tlstrality-scan/main/tlsreality-scan.sh | sudo bash
```

### Возможности
- Автоматическое определение IP и CIDR сервера.
- Выбор времени сканирования: 30, 60, 90, 120 или 180 секунд.
- Автоматическая загрузка RealiTLScanner v0.2.1.
- Сбор и подсчёт повторяющихся cert-domain.
- Итоговый отчёт с сортировкой по частоте обнаружений.

**Требования:** Ubuntu 24.04, root-доступ.

Используйте только для сетей, сканирование которых разрешено.
