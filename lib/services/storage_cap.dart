import 'package:shared_preferences/shared_preferences.dart';

/// Personal build: an optional limit on how much space downloads may use.
///
/// Kept in SharedPreferences rather than Finamp's settings model so no generated code changes are needed.
/// The check runs before a new download starts: once downloads already use the cap or more, new downloads
/// are refused. It doesn't know a download's size in advance, so the last download allowed can go over a little.
class StorageCap {
  static const _key = "homeplay_download_cap_gb";

  /// Choices offered in settings. 0 means no limit.
  static const options = [0, 4, 8, 16, 32, 64, 128];

  static Future<int> getCapGb() async {
    try {
      return await SharedPreferencesAsync().getInt(_key) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> setCapGb(int gb) => SharedPreferencesAsync().setInt(_key, gb);

  static String label(int gb) => gb == 0 ? "No limit" : "$gb GB";

  static int gbToBytes(int gb) => gb * 1024 * 1024 * 1024;
}
