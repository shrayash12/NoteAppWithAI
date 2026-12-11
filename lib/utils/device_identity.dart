import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// Which phone this is, so the cloud can tell devices on one account apart.
class DeviceIdentity {
  DeviceIdentity._();

  static String? _id;

  /// A random id made the first time the app runs. It is not a hardware id and
  /// identifies nothing about the person.
  static Future<String> id() async {
    final cached = _id;
    if (cached != null) return cached;
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('device_id');
    if (id == null) {
      id = const Uuid().v4();
      await prefs.setString('device_id', id);
    }
    return _id = id;
  }

  /// The id if it is already known, else an empty string.
  static String get idOrEmpty => _id ?? '';

  /// "iOS" or "Android", for showing next to a version or conflict.
  static String get label {
    if (kIsWeb) return 'Web';
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return 'iOS';
      case TargetPlatform.android:
        return 'Android';
      case TargetPlatform.macOS:
        return 'macOS';
      default:
        return 'Device';
    }
  }
}
