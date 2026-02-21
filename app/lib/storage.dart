import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

const _keyIsPaid = 'is_paid';
const _keyFreeIntervalSeconds = 'free_interval_seconds';
const _slotsFileName = 'timer_slots.json';

/// Load all persisted app data.
Future<AppStorageData> load() async {
  final prefs = await SharedPreferences.getInstance();
  final isPaid = prefs.getBool(_keyIsPaid) ?? false;
  final freeIntervalSeconds = (prefs.getInt(_keyFreeIntervalSeconds) ?? 300).clamp(60, 59940);

  List<TimerSlot> slots = [];
  try {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$_slotsFileName');
    if (await file.exists()) {
      final content = await file.readAsString();
      final list = jsonDecode(content) as List<dynamic>?;
      if (list != null) {
        slots = list
            .map((e) => e as Map<String, dynamic>)
            .map(TimerSlot.fromJson)
            .toList();
      }
    }
  } catch (_) {}

  return AppStorageData(
    isPaid: isPaid,
    freeIntervalSeconds: freeIntervalSeconds,
    slots: slots,
  );
}

/// Save free/paid toggle.
Future<void> saveIsPaid(bool isPaid) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool(_keyIsPaid, isPaid);
}

/// Save free-mode interval (seconds).
Future<void> saveFreeInterval(int seconds) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setInt(_keyFreeIntervalSeconds, seconds);
}

/// Save paid timer slots (only persisted fields).
Future<void> saveSlots(List<TimerSlot> slots) async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$_slotsFileName');
    final list = slots.map((s) => s.toJson()).toList();
    await file.writeAsString(jsonEncode(list));
  } catch (_) {}
}

/// Result of loading persisted data.
class AppStorageData {
  const AppStorageData({
    required this.isPaid,
    required this.freeIntervalSeconds,
    required this.slots,
  });

  final bool isPaid;
  final int freeIntervalSeconds;
  final List<TimerSlot> slots;
}
