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

## Сборка и установка

Нужны Go, Flutter, protoc с плагинами `protoc-gen-go`, `protoc-gen-go-grpc` и `protoc-gen-dart`.

```bash
packaging/deb/build.sh
sudo apt install ./packaging/deb/out/vpnclient_0.1.0_amd64.deb
```

После установки приложение «VPN-клиент» появляется в меню. Служба `vpnd`
запускается автоматически при первом обращении приложения.

### Windows x64

Для Windows 11 доступна предварительная реализация с отдельной системной службой. Команды сборки, установки и ручной проверки описаны в [инструкции для Windows](packaging/windows/README.md). Kill switch пока доступен только на Linux.

## Структура

- [`proto/`](proto/) — gRPC-контракт между GUI и демоном.
- [`daemon/`](daemon/) — привилегированный демон `vpnd` (Go, sing-box).
- [`app/`](app/) — Flutter-приложение.
- [`packaging/deb/`](packaging/deb/) — сборка `.deb`.
- [`packaging/windows/`](packaging/windows/) — сборка и установщик для Windows x64.
- [`docs/architecture.md`](docs/architecture.md) — архитектура и принятые решения.

## Лицензия

GPLv3, см. [LICENSE](LICENSE).
