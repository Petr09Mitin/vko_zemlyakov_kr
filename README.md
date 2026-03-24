# Имитационная модель ВКО (Bash + SQLite)

## Структура
- `bin/` — запуск/остановка/статус системы и отдельных элементов
- `components/` — КП, РЛС, СПРО, ЗРДН
- `config/` — параметры варианта
- `lib/` — общие функции, сообщения, SQLite
- `scripts/` — инициализация БД и статистика
- `db/` — файл БД
- `logs/` — журналы
- `messages/` — шина сообщений (с подписью)
- `runtime/` — pid/state

## Быстрый старт
```bash
bash ./scripts/init_db.sh
bash ./bin/start.sh
```

## Остановка
```bash
bash ./bin/stop.sh
```

## Управление отдельным элементом
```bash
bash ./bin/start_one.sh RLS1
bash ./bin/stop_one.sh RLS1
```

## Статус
```bash
bash ./bin/status.sh
```

## Статистика
```bash
bash ./scripts/stats.sh
```

## Важно
- Запуск разрешен только в Linux, под не-root пользователем, интерпретатором Bash.
- Цели читаются из `/tmp/GenTargets/Targets`.
- Поражение цели: создание файла в `/tmp/GenTargets/Destroy/{id}`.
