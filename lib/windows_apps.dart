import 'dart:convert';
import 'dart:io';
import 'file_guard.dart';

/// Installation hints are for attribution, never authority for file operations.
/// Probe both registry views and the user's PATH without launching any app.
class WindowsApps {
  WindowsApps(this.names, this.steam);
  final String names;
  final String? steam;
  static const _products = {
    'Google Chrome': 'google chrome|chrome.exe',
    'Microsoft Edge': 'microsoft edge|msedge.exe',
    'Brave': 'brave',
    'Mozilla Firefox': 'firefox',
    'Visual Studio Code': 'visual studio code|code.exe',
    'Epic Games Launcher': 'epic games launcher',
    'Steam': 'steam',
    'EA app': 'ea app|ea desktop',
    'Ubisoft Connect': 'ubisoft',
    'Python': 'python|pip.exe',
    'Conda': 'conda',
    'Node.js / npm': 'node.js|node.exe',
    'Android / Gradle': 'android studio|gradle',
  };
  bool possibleLeftover(String app) {
    final pattern = _products[app];
    return pattern != null &&
        !RegExp(pattern, caseSensitive: false).hasMatch(names);
  }

  static Future<WindowsApps> load() async {
    const script = r'''
[Console]::OutputEncoding=[Text.Encoding]::UTF8
$keys=@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
$names=@(foreach($key in $keys){Get-ChildItem -LiteralPath $key -ErrorAction SilentlyContinue | ForEach-Object {$_.GetValue('DisplayName')}})
$names+=@(Get-Command -CommandType Application -Name python.exe,pip.exe,conda.exe,node.exe,gradle.bat,code.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
$steam=Get-ItemPropertyValue -LiteralPath 'HKCU:\Software\Valve\Steam' -Name SteamPath -ErrorAction SilentlyContinue
@{names=$names -join "`n"; steam=$steam} | ConvertTo-Json -Compress
''';
    final result = await Process.run(
        windowsTool(r'System32\WindowsPowerShell\v1.0\powershell.exe'),
        ['-NoProfile', '-NonInteractive', '-Command', script],
        stdoutEncoding: utf8);
    if (result.exitCode != 0)
      throw const FormatException('Installation inventory unavailable');
    final data = jsonDecode(result.stdout as String) as Map;
    final names = data['names'] as String;
    if (names.isEmpty) throw const FormatException('Empty inventory');
    final steam = data['steam'];
    return WindowsApps(
        names, steam is String && localWindowsPath(steam) ? steam : null);
  }
}
