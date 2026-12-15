import 'package:package_info_plus/package_info_plus.dart';

/// Reads the version of this installed build, independently of remote content.
/// Returns null when the platform cannot provide a version.
Future<String?> loadInstalledAppVersion({
  Future<PackageInfo> Function()? loadPackageInfo,
}) async {
  try {
    final info = await (loadPackageInfo ?? PackageInfo.fromPlatform)();
    final version = info.version.trim();
    if (version.isEmpty) return null;
    return 'v$version';
  } catch (_) {
    return null;
  }
}
