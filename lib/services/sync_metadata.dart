import 'package:shared_preferences/shared_preferences.dart';

class SyncMetadata {
  static const String _lastSyncKey = 'last_sync_time';
  static const String _syncStatusKey = 'sync_status';


  static Future<void> saveLastSyncTime(DateTime time) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastSyncKey, time.toIso8601String());
  }


  static Future<DateTime?> getLastSyncTime() async {
    final prefs = await SharedPreferences.getInstance();
    final timeString = prefs.getString(_lastSyncKey);
    if (timeString == null) return null;
    return DateTime.tryParse(timeString);
  }


  static Future<void> saveSyncStatus(String status) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_syncStatusKey, status);
  }


  static Future<String?> getSyncStatus() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_syncStatusKey);
  }


  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_lastSyncKey);
    await prefs.remove(_syncStatusKey);
  }
}
