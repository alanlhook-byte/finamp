import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _logger = Logger("HomeplayDefaults");

/// Personal build: applies Homeplay's preferred settings once, including on installs that already
/// had Finamp settings saved. After that, anything changed in Settings sticks.
Future<void> applyHomeplayDefaultsOnce() async {
  const key = "homeplay_defaults_v1";
  try {
    final prefs = SharedPreferencesAsync();
    if (await prefs.getBool(key) == true) return;
    FinampSetters.setThemeMode(ThemeMode.dark);
    FinampSetters.setAutoOffline(AutoOfflineOption.unreachable);
    await prefs.setBool(key, true);
    _logger.info("Applied Homeplay defaults");
  } catch (e) {
    _logger.warning("Couldn't apply Homeplay defaults: $e");
  }
}
