import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/repositories/settings_repository.dart';
import 'github_release_client.dart';
import 'release_info.dart';
import 'release_version.dart';

/// Windows x64 MSI Release 检查与更新安装。
class WindowsUpdateService {
  WindowsUpdateService({
    GithubReleaseClient? releases,
    SettingsRepository? settings,
    Dio? dio,
  }) : _releases = releases ?? GithubReleaseClient(),
       _settings = settings ?? SettingsRepository(),
       _dio = dio ?? Dio();

  static final WindowsUpdateService instance = WindowsUpdateService();
  static const List<String> downloadMirrorPrefixes = [
    'https://gh.monlor.com/',
    'https://gh-proxy.com/',
    'https://fastgit.cc/',
  ];

  static List<Uri> mirrorDownloadUris(String downloadUrl) {
    final uri = Uri.parse(downloadUrl);
    if (uri.scheme != 'https' || uri.host != 'github.com') {
      throw StateError('更新包下载地址无效');
    }
    return downloadMirrorPrefixes
        .map((prefix) => Uri.parse('$prefix$downloadUrl'))
        .toList(growable: false);
  }

  final GithubReleaseClient _releases;
  final SettingsRepository _settings;
  final Dio _dio;
  bool _checking = false;

  Future<ReleaseInfo?> checkForUpdate({bool manual = false}) async {
    if (_checking) return null;
    _checking = true;
    try {
      if (!manual && !await _settings.getUpdateReminderEnabled()) return null;

      final release = await _releases.fetchLatestDetails();
      if (release == null || release.windowsMsiUrl == null) return null;

      final current = (await PackageInfo.fromPlatform()).version;
      if (!isNewerRelease(release.version, current)) return null;
      // Windows 每次启动都允许提示尚未安装的版本；不沿用 Android 的
      // 12 小时节流和跨启动「已提醒」标记，否则点过稍后就再也看不到弹窗。
      return release;
    } catch (error, stack) {
      debugPrint('[WindowsUpdate] 检查更新失败：$error\n$stack');
      return null;
    } finally {
      _checking = false;
    }
  }

  Future<File> download(
    ReleaseInfo release, {
    required void Function(int received, int total) onProgress,
    CancelToken? cancelToken,
  }) async {
    final downloadUrl = release.windowsMsiUrl;
    if (downloadUrl == null) throw StateError('Release 没有 Windows MSI 资产');
    final mirrorUris = mirrorDownloadUris(downloadUrl);

    final tempDir = await getTemporaryDirectory();
    final updateDir = await Directory(
      '${tempDir.path}${Platform.pathSeparator}md3music-update-${release.version}',
    ).create(recursive: true);
    final archive = File(
      '${updateDir.path}${Platform.pathSeparator}md3music-windows-${release.version}.msi',
    );
    Object? lastError;
    for (final uri in mirrorUris) {
      final cancelError = cancelToken?.cancelError;
      if (cancelError != null) throw cancelError;
      if (await archive.exists()) await archive.delete();
      final stopwatch = Stopwatch()..start();
      debugPrint('[WindowsUpdate] 开始下载镜像 ${uri.host}');
      try {
        await _dio.download(
          uri.toString(),
          archive.path,
          cancelToken: cancelToken,
          onReceiveProgress: onProgress,
          options: Options(
            headers: const {'User-Agent': GithubReleaseClient.userAgent},
            receiveTimeout: const Duration(minutes: 10),
          ),
        );

        if (release.windowsMsiSize != null &&
            await archive.length() != release.windowsMsiSize) {
          throw StateError('更新包大小校验失败');
        }

        final expectedDigest = release.windowsMsiDigest;
        if (expectedDigest != null && expectedDigest.startsWith('sha256:')) {
          final actual = await sha256.bind(archive.openRead()).first;
          if (actual.toString().toLowerCase() !=
              expectedDigest.substring('sha256:'.length).toLowerCase()) {
            throw StateError('更新包校验失败');
          }
        }
        final bytes = await archive.length();
        final seconds = stopwatch.elapsedMilliseconds / 1000;
        debugPrint(
          '[WindowsUpdate] 镜像 ${uri.host} 下载完成：$bytes bytes，'
          '${seconds.toStringAsFixed(1)}s，'
          '${(bytes / (seconds <= 0 ? 1 : seconds) / (1024 * 1024)).toStringAsFixed(2)} MB/s',
        );
        return archive;
      } catch (error) {
        if ((error is DioException && CancelToken.isCancel(error)) ||
            (cancelToken?.isCancelled ?? false)) {
          if (await archive.exists()) await archive.delete();
          rethrow;
        }
        lastError = error;
        debugPrint(
          '[WindowsUpdate] 镜像 ${uri.host} 失败（${stopwatch.elapsedMilliseconds}ms）：$error',
        );
        if (await archive.exists()) await archive.delete();
      }
    }
    throw StateError('所有更新镜像均下载失败或校验未通过：$lastError');
  }

  /// 校验 MSI 后启动独立更新进程：交接就绪后由脚本等待本进程退出并运行 msiexec。
  Future<void> installAndExit(
    File installer, {
    required String expectedVersion,
  }) async {
    if (!await installer.exists() || !installer.path.toLowerCase().endsWith('.msi')) {
      throw StateError('更新安装包不是有效的 MSI 文件');
    }

    final tempDir = await getTemporaryDirectory();
    final statusFile = await _installStatusFile();
    final attempt = '$pid-${DateTime.now().microsecondsSinceEpoch}';
    final script = File(
      '${tempDir.path}${Platform.pathSeparator}md3music-updater-$attempt.ps1',
    );
    final ready = File('${script.path}.ready');
    final failed = File('${script.path}.failed');
    debugPrint(
      '[WindowsUpdate] 启动 MSI 更新器；更新日志：'
      '${tempDir.path}${Platform.pathSeparator}md3music-updater-$pid.log',
    );
    await script.writeAsBytes(utf8.encode('\uFEFF$_updaterScript'), flush: true);
    final updater = await Process.start(
      'powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        script.path,
        '-AppProcessId',
        '$pid',
        '-InstallerPath',
        installer.path,
        '-ExpectedVersion',
        expectedVersion,
        '-StatusPath',
        statusFile.path,
        '-ReadyPath',
        ready.path,
      ],
      workingDirectory: tempDir.path,
      mode: ProcessStartMode.normal,
    );
    final errors = StringBuffer();
    updater.stdout.transform(const Utf8Decoder(allowMalformed: true)).listen(
      (message) => debugPrint('[WindowsUpdate] $message'),
    );
    updater.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen(
      errors.write,
    );
    await updater.stdin.close();
    int? exitCode;
    updater.exitCode.then((value) => exitCode = value);
    final deadline = DateTime.now().add(const Duration(minutes: 2));
    try {
      while (DateTime.now().isBefore(deadline)) {
        if (await failed.exists()) {
          throw StateError('MSI 更新器准备失败，当前版本未退出。日志：'
              '${tempDir.path}${Platform.pathSeparator}md3music-updater-$pid.log');
        }
        if (await ready.exists()) return;
        if (exitCode != null) {
          throw StateError('更新程序未能就绪（退出码 $exitCode）：$errors');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      throw StateError('MSI 更新器准备超时，当前版本未退出、未安装，请重试');
    } catch (_) {
      updater.kill();
      rethrow;
    }
  }

  Future<File> _installStatusFile() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}windows-update-result.json');
  }

  /// 重启后核对实际版本再反馈，不将「已启动安装器」误报为更新成功。
  Future<String?> takeInstallResult() async {
    final file = await _installStatusFile();
    for (var attempt = 0; ; attempt++) {
      try {
        if (!await file.exists()) return null;
        final status = jsonDecode(
          (await file.readAsString()).replaceFirst('\uFEFF', ''),
        ) as Map;
        if (status['status'] != 'completed' && status['status'] != 'failed') {
          return null;
        }
        final current = (await PackageInfo.fromPlatform()).version;
        await file.delete();
        if (status['status'] == 'completed') {
          if (current == status['version']) return '更新成功，当前版本 v$current';
          return '更新未生效：当前仍为 v$current，目标为 v${status['version']}';
        }
        return '更新失败：${status['message']}；日志：${status['logPath']}';
      } on FileSystemException catch (error) {
        final code = error.osError?.errorCode;
        if ((code != 32 && code != 33) || attempt >= 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }

  static const String _updaterScript = r'''
param(
  [Parameter(Mandatory=$true)][int]$AppProcessId,
  [Parameter(Mandatory=$true)][string]$InstallerPath,
  [Parameter(Mandatory=$true)][string]$ExpectedVersion,
  [Parameter(Mandatory=$true)][string]$StatusPath,
  [Parameter(Mandatory=$true)][string]$ReadyPath
)
$ErrorActionPreference = 'Stop'
$ScriptPath = $PSCommandPath
$Token = [Guid]::NewGuid().ToString('N')
$LogPath = Join-Path $env:TEMP "md3music-updater-$AppProcessId.log"
$MsiLogPath = Join-Path $env:TEMP "md3music-msi-$AppProcessId.log"
$InstallDir = Join-Path $env:ProgramFiles 'MD3Music'
$InstalledExe = Join-Path $InstallDir 'md3Music.exe'
function Write-UpdateLog([string]$Message) {
  Add-Content -LiteralPath $LogPath -Value "$(Get-Date -Format o) $Message" -Encoding UTF8
}
function Write-UpdateStatus([string]$State, [string]$Message) {
  $Result = @{status=$State; message=$Message; version=$ExpectedVersion; logPath=$LogPath} | ConvertTo-Json -Compress
  for ($Attempt = 0; $Attempt -lt 30; $Attempt++) {
    try {
      $Result | Set-Content -LiteralPath "$StatusPath.$Token.tmp" -Encoding UTF8
      Move-Item -LiteralPath "$StatusPath.$Token.tmp" -Destination $StatusPath -Force
      return
    } catch { Start-Sleep -Milliseconds 100 }
  }
  Write-UpdateLog "结果文件暂不可写：$StatusPath；状态：$State；$Message"
}
function Show-UpdateResult([string]$Message, [bool]$Failed) {
  try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $Notice = New-Object System.Windows.Forms.NotifyIcon
    $Notice.Icon = if ($Failed) { [System.Drawing.SystemIcons]::Error } else { [System.Drawing.SystemIcons]::Information }
    $Notice.Visible = $true
    $Notice.ShowBalloonTip(5000, 'MD3Music 更新', $Message, [System.Windows.Forms.ToolTipIcon]::Info)
    Start-Sleep -Seconds 6
    $Notice.Dispose()
  } catch { Write-UpdateLog "系统通知不可用：$($_.Exception.Message)" }
}
try {
  Write-UpdateLog "开始校验 MSI：$InstallerPath"
  if (-not (Test-Path -LiteralPath $InstallerPath)) { throw 'MSI 更新包不存在' }
  # OLE Compound Document（MSI）文件头：D0 CF 11 E0 A1 B1 1A E1
  $Stream = [IO.File]::OpenRead($InstallerPath)
  try {
    $Header = New-Object byte[] 8
    $Read = $Stream.Read($Header, 0, 8)
  } finally { $Stream.Dispose() }
  $Magic = [Convert]::FromBase64String('0M8R4KGxGuE=')
  if ($Read -ne 8 -or [Convert]::ToBase64String($Header) -ne [Convert]::ToBase64String($Magic)) {
    throw '下载文件不是有效的 MSI 安装包'
  }
  [System.IO.File]::WriteAllText($ReadyPath, '')
  Write-UpdateLog 'MSI 校验通过并已通知应用退出，等待旧进程结束'
  $ExitDeadline = (Get-Date).AddSeconds(60)
  while (Get-Process -Id $AppProcessId -ErrorAction SilentlyContinue) {
    if ((Get-Date) -gt $ExitDeadline) { throw '当前程序未能退出，已取消 MSI 安装' }
    Start-Sleep -Milliseconds 200
  }
  Write-UpdateLog '旧进程已退出，调用 msiexec 安装 per-machine x64 MSI'
  # msiexec 是 GUI 子系统程序，必须用 Start-Process -Wait 阻塞等待真实安装结束。
  $MsiArgs = '/i "' + $InstallerPath + '" /passive REBOOT=ReallySuppress /L*v "' + $MsiLogPath + '"'
  $MsiProc = Start-Process -FilePath (Join-Path $env:WINDIR 'System32\msiexec.exe') -ArgumentList $MsiArgs -Wait -PassThru
  $MsiExitCode = $MsiProc.ExitCode
  Write-UpdateLog "msiexec 退出码：$MsiExitCode"
  if ($MsiExitCode -ne 0 -and $MsiExitCode -ne 3010) {
    throw "MSI 安装失败（退出码 $MsiExitCode，安装事务已由 Windows Installer 回滚）。日志：$MsiLogPath"
  }
  if (-not (Test-Path -LiteralPath $InstalledExe)) {
    throw "MSI 完成后未找到已安装程序：$InstalledExe"
  }
  $ActualVersion = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($InstalledExe).ProductVersion.Split('+')[0]
  if ($ActualVersion -ne $ExpectedVersion) { throw "已安装版本不匹配：预期 $ExpectedVersion，实际 $ActualVersion" }
  $UpdatedProcess = Start-Process -FilePath $InstalledExe -WorkingDirectory $InstallDir -PassThru
  Start-Sleep -Seconds 2
  if ($UpdatedProcess.HasExited) { throw "更新后的程序启动失败（退出码 $($UpdatedProcess.ExitCode)）" }
  Write-UpdateStatus 'completed' "已通过 MSI 安装 v$ActualVersion 并启动应用"
  Show-UpdateResult "已成功更新至 v$ActualVersion，并重新打开应用。" $false
  exit 0
} catch {
  $FailureMessage = $_.Exception.Message
  Write-UpdateLog "更新失败：$($_ | Out-String)"
  Write-UpdateStatus 'failed' $FailureMessage
  if (-not (Test-Path -LiteralPath $ReadyPath)) {
    [System.IO.File]::WriteAllText(($ScriptPath + '.failed'), '')
  }
  Show-UpdateResult "更新失败：$FailureMessage" $true
  exit 1
} finally {
  Remove-Item -LiteralPath $ScriptPath -Force -ErrorAction SilentlyContinue
}
''';
}
