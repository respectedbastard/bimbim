# VPN Client для Windows x64

Предварительная версия для Windows 11 x64. Графический клиент работает от имени обычного пользователя. Служба `VpnClient` запускает системный туннель sing-box, а команды принимает через защищённый локальный именованный канал. Управление доступно из активного сеанса на консоли Windows. Для подключения через удалённый рабочий стол эта версия не предназначена.

**Kill switch пока недоступен. При обрыве туннеля трафик может пойти напрямую.**

## Сборка

Установите Flutter 3.47.9, Visual Studio с компонентом «Разработка классических приложений на C++», Go 1.27.3 и `protoc` из дистрибутива с каталогом `include`. Для сборки Flutter-плагинов может потребоваться режим разработчика Windows. Добавьте каталоги плагинов генерации в PATH.

```powershell
go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.12
go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.6.2
dart pub global activate protoc_plugin 25.1.0
$goBin = go env GOBIN
if (!$goBin) { $goBin = Join-Path (go env GOPATH) "bin" }
$pubCache = $env:PUB_CACHE
if (!$pubCache) { $pubCache = Join-Path $env:LOCALAPPDATA "Pub/Cache" }
$env:Path += ";$goBin;$(Join-Path $pubCache 'bin')"
flutter doctor -v
.\packaging\windows\build.ps1 -Test
```

Команда создаёт `packaging/windows/out/vpnclient_0.1.0_windows_x64.zip`. Если `protoc` находится в отдельном каталоге или запущен через менеджер пакетов, укажите путь к каталогу с `google/protobuf/timestamp.proto` через параметр `-ProtocInclude`. Задача **Windows x64** в GitHub Actions собирает тот же архив и проверяет установку, запуск и удаление службы.

## Установка и проверка

1. Распакуйте архив. Запустите `.\setup.ps1` в PowerShell от администратора. Скрипт установит клиент и Xray Core в `Program Files\VPN Client`, зарегистрирует и запустит службу и добавит ярлык в меню «Пуск». Для Flutter требуется установленная библиотека Microsoft Visual C++ Redistributable x64.
2. Запустите **VPN Client** из меню «Пуск» обычным пользователем. Импортируйте рабочий профиль VLESS или Hysteria2 и подключитесь. Проверьте статус, доступ в интернет и внешний IP.
3. Отключитесь и проверьте, что вернулись исходный внешний IP и обычный доступ к сети. Повторите проверку с IPv6, списком исключений и после выхода из сна.
4. Для проверки службы запустите в обычном PowerShell из активного локального сеанса:

   ```powershell
   Get-Service VpnClient
   & "$env:ProgramFiles\VPN Client\vpnctl.exe" status
   & "$env:ProgramFiles\VPN Client\vpnctl.exe" logs
   ```

Ошибки запуска службы доступны в журнале «Приложение» Windows с источником `VpnClient`. Перед удалением отключите автозапуск, если он включён. Перед обновлением или удалением закройте клиент через меню трея. Для удаления запустите `.\setup.ps1 -Uninstall` от администратора. Пользовательские профили и настройки сохраняются.
