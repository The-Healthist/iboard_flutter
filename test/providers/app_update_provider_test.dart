import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iboard_app/providers/app_update_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('AppUpdateProvider.checkForUpdate', () {
    test('parses flexible remote version fields without requiring update',
        () async {
      SharedPreferences.setMockInitialValues({});

      final provider = AppUpdateProvider(
        currentVersionLoader: () async => {
          'version': '124.0.0',
          'buildNumber': '1',
        },
        appVersionLoader: () async => {
          'data': {
            'currentVersion': {
              'versionNumber': 123,
              'buildNumber': 2,
              'downloadUrl': 789,
              'description': 456,
            },
          },
        },
      );
      addTearDown(provider.dispose);

      await provider.checkForUpdate();

      expect(provider.error, isNull);
      expect(provider.currentVersion, 'v124.0.0 (1)');
      expect(provider.remoteVersion, 'v123 (2)');
      expect(provider.remoteVersionNumber, '123');
      expect(provider.remoteBuildNumber, '2');
      expect(provider.downloadUrl, '789');
      expect(provider.updateDescription, '456');
      expect(provider.hasUpdate, isFalse);
      expect(provider.hasLocalApk, isFalse);
    });

    test('handles malformed remote version envelope safely', () async {
      SharedPreferences.setMockInitialValues({});

      final provider = AppUpdateProvider(
        currentVersionLoader: () async => {
          'version': '1.2.15',
          'buildNumber': '1',
        },
        appVersionLoader: () async => {
          'data': ['unexpected'],
        },
      );
      addTearDown(provider.dispose);

      await provider.checkForUpdate();

      expect(provider.error, '获取版本信息失败');
      expect(provider.hasUpdate, isFalse);
      expect(provider.hasLocalApk, isFalse);
    });
  });
  for (final rejection in [null, '簽名不符', 'CPU 架構不支援']) {
    test('validates APK before installation: ' + (rejection ?? 'valid'),
        () async {
      final dir = await Directory.systemTemp.createTemp('iboard_update');
      addTearDown(() => dir.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.add([1, 2, 3]);
        await request.response.close();
      });
      var permissions = 0;
      var installs = 0;
      var allowed = false;
      final provider = AppUpdateProvider(
        isAndroid: true,
        currentVersionLoader: () async =>
            {'version': '1.2.16', 'buildNumber': '1'},
        appVersionLoader: () async =>
            _offer('http://127.0.0.1:${server.port}/app.apk'),
        cacheDirectory: () async => dir,
        validateApk: (path, code) async {
          if (rejection != null)
            throw PlatformException(code: 'bad_apk', message: rejection);
          if (code != 2 || (await File(path).length()) != 3)
            throw StateError('wrong download');
        },
        requestInstallPermission: () async {
          permissions++;
          return allowed;
        },
        launchInstaller: (_) async {
          installs++;
        },
      );
      addTearDown(provider.dispose);
      await provider.checkForUpdate();
      await provider.downloadApk();
      expect(permissions, 0);
      expect(installs, 0);
      if (rejection != null) {
        expect(provider.error, rejection);
        expect(provider.hasLocalApk, isFalse);
        return;
      }
      expect(provider.hasLocalApk, isTrue);
      await provider.installApk();
      expect(permissions, 1);
      expect(installs, 0);
      expect(provider.hasLocalApk, isTrue);
      allowed = true;
      await provider.installApk();
      expect(installs, 1);
      expect(provider.hasUpdate, isTrue,
          reason: 'handoff does not confirm installation');
    });
  }
}

Map<String, dynamic> _offer(String url, {int build = 2}) => {
      'data': {
        'currentVersion': {
          'versionNumber': '1.2.17',
          'buildNumber': build,
          'downloadUrl': url,
          'description': 'Changed release notes',
        }
      },
    };
