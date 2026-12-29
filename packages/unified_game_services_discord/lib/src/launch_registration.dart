import 'dart:io';

import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

/// Runs a system tool; [Process.run] outside tests.
typedef ProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// Tells the operating system how to start the game when Discord opens
/// `discord-<application id>://`.
class LaunchRegistration {
  LaunchRegistration({
    String? operatingSystem,
    Map<String, String>? environment,
    String? executable,
    this._run = Process.run,
  }) : _os = operatingSystem ?? Platform.operatingSystem,
       _environment = environment ?? Platform.environment,
       _executable = executable ?? Platform.resolvedExecutable;

  final String _os;
  final Map<String, String> _environment;
  final String _executable;
  final ProcessRunner _run;

  /// Registers [command], a Steam game, or by default the running executable.
  Future<void> register(
    String applicationId, {
    String? command,
    int? steamAppId,
  }) async {
    if (command != null && steamAppId != null) {
      throw ArgumentError('Pass either command or steamAppId, not both');
    }
    if (command != null &&
        (command.trim().isEmpty || command.contains(RegExp(r'[\r\n\x00]')))) {
      throw ArgumentError.value(command, 'command', 'must be a single line');
    }
    switch (_os) {
      case 'linux':
        await _registerLinux(applicationId, command, steamAppId);
      case 'windows':
        await _registerWindows(applicationId, command, steamAppId);
      default:
        throw UnsupportedError(
          'On macOS, declare the URL scheme "discord-$applicationId" under '
          'CFBundleURLTypes in the Info.plist of the app.',
        );
    }
  }

  Future<void> _registerLinux(String id, String? command, int? steam) async {
    final home = _environment['HOME'];
    if (home == null || home.isEmpty) {
      throw const PlatformOperationException('HOME is not set');
    }
    final exec = steam != null
        ? 'xdg-open steam://rungameid/$steam'
        : '${command ?? _quoteForDesktopFile(_executable)} %u';
    final directory = Directory('$home/.local/share/applications');
    final name = 'discord-$id.desktop';
    try {
      await directory.create(recursive: true);
      await File('${directory.path}/$name').writeAsString(
        '[Desktop Entry]\n'
        'Type=Application\n'
        'Name=Game $id\n'
        'Exec=$exec\n'
        'NoDisplay=true\n'
        'Categories=Discord;Games;\n'
        'MimeType=x-scheme-handler/discord-$id;\n',
      );
    } on FileSystemException catch (e) {
      throw PlatformOperationException('Could not write $name', cause: e);
    }
    await _tool('xdg-mime', ['default', name, 'x-scheme-handler/discord-$id']);
  }

  Future<void> _registerWindows(String id, String? command, int? steam) async {
    final open = steam != null
        ? '"${await _steamExecutable()}" steam://rungameid/$steam'
        : command ?? '"$_executable"';
    final key = 'HKCU\\Software\\Classes\\discord-$id';
    Future<void> add(String key, List<String> name, String value) =>
        _tool('reg', ['add', key, ...name, '/d', value, '/f']);
    await add(key, ['/ve'], 'URL:Run game $id protocol');
    await add(key, ['/v', 'URL Protocol'], '');
    await add('$key\\shell\\open\\command', ['/ve'], open);
  }

  Future<String> _steamExecutable() async {
    final output = await _tool('reg', [
      'query',
      r'HKCU\Software\Valve\Steam',
      '/v',
      'SteamExe',
    ]);
    final path = RegExp(
      r'SteamExe\s+REG_SZ\s+(.+)',
    ).firstMatch(output)?.group(1)?.trim();
    if (path == null) {
      throw const PlatformOperationException('Steam is not installed');
    }
    return path.replaceAll('/', r'\');
  }

  Future<String> _tool(String executable, List<String> arguments) async {
    final ProcessResult result;
    try {
      result = await _run(executable, arguments);
    } on ProcessException catch (e) {
      throw PlatformOperationException('Could not run $executable', cause: e);
    }
    if (result.exitCode != 0) {
      throw PlatformOperationException(
        '$executable failed: ${'${result.stderr}'.trim()}',
        code: '${result.exitCode}',
      );
    }
    return '${result.stdout}';
  }

  /// Quotes a path for `Exec=`, where `%` starts a field code. The backslash
  /// is escaped twice: once for the quoting and once for the file format.
  static String _quoteForDesktopFile(String path) {
    final quoted = path
        .replaceAllMapped(RegExp(r'["`$\\]'), (m) => '\\${m[0]}')
        .replaceAll(r'\', r'\\')
        .replaceAll('%', '%%');
    return '"$quoted"';
  }
}
