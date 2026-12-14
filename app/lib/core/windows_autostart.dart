import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import 'system.dart';

class WindowsAutostart implements AppAutostart {
  @override
  Future<void> set(bool enabled) async {
    using((arena) {
      final path = PCWSTR(
        r'Software\Microsoft\Windows\CurrentVersion\Run'.toNativeUtf16(
          allocator: arena,
        ),
      );
      final name = PCWSTR('VpnClient'.toNativeUtf16(allocator: arena));
      final handle = arena<Pointer>();
      final opened = enabled
          ? RegCreateKeyEx(
              HKEY_CURRENT_USER,
              path,
              null,
              REG_OPTION_NON_VOLATILE,
              KEY_SET_VALUE,
              null,
              handle,
              null,
            )
          : RegOpenKeyEx(HKEY_CURRENT_USER, path, null, KEY_SET_VALUE, handle);
      if (opened == ERROR_FILE_NOT_FOUND && !enabled) return;
      if (opened != ERROR_SUCCESS) _fail(opened);
      final key = HKEY(handle.value);
      try {
        if (enabled) {
          final command =
              '"${Platform.resolvedExecutable}" ${Autostart.minimizedArg}';
          final result = RegSetValueEx(
            key,
            name,
            REG_SZ,
            command.toNativeUtf16(allocator: arena).cast(),
            (command.length + 1) * sizeOf<Uint16>(),
          );
          if (result != ERROR_SUCCESS) _fail(result);
        } else {
          final result = RegDeleteValue(key, name);
          if (result != ERROR_SUCCESS && result != ERROR_FILE_NOT_FOUND) {
            _fail(result);
          }
        }
      } finally {
        RegCloseKey(key);
      }
    });
  }

  Never _fail(WIN32_ERROR error) => throw FileSystemException(
    'Update Windows autostart',
    null,
    OSError('Registry error', error),
  );
}
