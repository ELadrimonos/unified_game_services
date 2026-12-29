import 'dart:io';

import 'package:test/test.dart';
import 'package:unified_game_services_discord/src/launch_registration.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'fake_discord.dart';

void main() {
  late List<List<String>> runs;
  late Directory home;
  var exitCode = 0;
  var stdout = '';

  setUp(() {
    runs = [];
    exitCode = 0;
    stdout = '';
    home = Directory.systemTemp.createTempSync('ugs home');
  });
  tearDown(() => home.deleteSync(recursive: true));

  Future<void> register(String os, {String? command, int? steamAppId}) =>
      LaunchRegistration(
        operatingSystem: os,
        environment: {'HOME': home.path},
        executable: '/opt/My Game/game',
        run: (executable, arguments) async {
          runs.add([executable, ...arguments]);
          return ProcessResult(0, exitCode, stdout, 'denied');
        },
      ).register(appId, command: command, steamAppId: steamAppId);

  String desktopFile() => File(
    '${home.path}/.local/share/applications/discord-$appId.desktop',
  ).readAsStringSync();

  test(
    'Linux writes a .desktop file and makes it the default handler',
    () async {
      await register('linux');
      expect(
        desktopFile().split('\n'),
        containsAll([
          '[Desktop Entry]',
          'Type=Application',
          'Exec="/opt/My Game/game" %u',
          'NoDisplay=true',
          // A registered category; others fail desktop-file-validate.
          'Categories=Game;',
          'MimeType=x-scheme-handler/discord-$appId;',
        ]),
      );
      expect(runs, [
        [
          'xdg-mime',
          'default',
          'discord-$appId.desktop',
          'x-scheme-handler/discord-$appId',
        ],
      ]);
    },
  );

  test('Linux uses the given command as it is', () async {
    await register('linux', command: 'mygame --from-discord');
    expect(desktopFile(), contains('Exec=mygame --from-discord %u\n'));
  });

  test('Linux launches a Steam game through Steam', () async {
    await register('linux', steamAppId: 480);
    expect(desktopFile(), contains('Exec=xdg-open steam://rungameid/480\n'));
  });

  const key = r'HKCU\Software\Classes\discord-' + appId;

  test('Windows registers the protocol for the current user', () async {
    await register('windows');
    expect(runs, [
      ['reg', 'add', key, '/ve', '/d', 'URL:Run game $appId protocol', '/f'],
      ['reg', 'add', key, '/v', 'URL Protocol', '/d', '', '/f'],
      [
        'reg',
        'add',
        '$key\\shell\\open\\command',
        '/ve',
        '/d',
        '"/opt/My Game/game"',
        '/f',
      ],
    ]);
  });

  test('Windows finds Steam in the registry', () async {
    stdout =
        '\r\nHKEY_CURRENT_USER\\Software\\Valve\\Steam\r\n'
        '    SteamExe    REG_SZ    c:/program files (x86)/steam/steam.exe\r\n';
    await register('windows', steamAppId: 480);
    expect(runs.first, [
      'reg',
      'query',
      r'HKCU\Software\Valve\Steam',
      '/v',
      'SteamExe',
    ]);
    expect(
      runs.last,
      contains(
        r'"c:\program files (x86)\steam\steam.exe" steam://rungameid/480',
      ),
    );
  });

  test('a failing tool is a PlatformOperationException', () {
    exitCode = 1;
    expect(register('windows'), throwsA(isA<PlatformOperationException>()));
    expect(
      register('windows', steamAppId: 480),
      throwsA(isA<PlatformOperationException>()),
    );
    expect(register('linux'), throwsA(isA<PlatformOperationException>()));
  });

  test('macOS points to Info.plist', () {
    expect(
      register('macos'),
      throwsA(
        isA<UnsupportedError>().having(
          (e) => e.message,
          'message',
          contains('CFBundleURLTypes'),
        ),
      ),
    );
  });

  test('rejects both arguments, and commands with line breaks', () {
    expect(register('linux', command: 'x', steamAppId: 1), throwsArgumentError);
    expect(register('linux', command: 'x\nExec=y'), throwsArgumentError);
    expect(register('linux', command: ''), throwsArgumentError);
    expect(runs, isEmpty);
  });
}
