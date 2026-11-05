# VPN Client

Open-source VPN-клиент для Linux с поддержкой VLESS и Hysteria2.
Интерфейс на Flutter, туннель поднимает отдельный системный демон на базе sing-box.

> Статус: в разработке (MVP).

## Возможности MVP

- Подключение к серверам VLESS (TLS, Reality, XTLS-Vision, WS, gRPC) и Hysteria2.
- Импорт серверов из share-ссылок, файлов и подписок.
- Режимы «весь трафик через VPN» и «всё, кроме списка доменов».
- Kill switch, защита от утечек DNS, IPv4/IPv6.
- Автоподключение, автопереподключение, работа после сна.
- GUI запускается без root.

## Структура

- [`proto/`](proto/) — gRPC-контракт между GUI и демоном.
- [`daemon/`](daemon/) — привилегированный демон `vpnd` (Go, sing-box).
- [`app/`](app/) — Flutter-приложение.
- [`packaging/deb/`](packaging/deb/) — сборка `.deb`.
- [`docs/architecture.md`](docs/architecture.md) — архитектура и принятые решения.

## Лицензия

GPLv3, см. [LICENSE](LICENSE).
