/// 音频保存器发布渠道。
///
/// 保存器的安装包（APK / Windows MSI）由本仓库的 Release 发布；原版
/// MD3Music 的更新检查仍指向旧上游，两者不能混用。
const String saverReleaseOwner = 'JunRutey';
const String saverReleaseRepo = 'md3Music';

/// 浏览器中查看最新版本与下载资产的地址。
const String saverReleaseLatestUrl =
    'https://github.com/$saverReleaseOwner/$saverReleaseRepo/releases/latest';

/// CI 通过 --dart-define=APP_VERSION 注入的构建版本号。
const String kSaverBuildVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '',
);
