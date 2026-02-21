import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'models.dart';
import 'storage.dart';

void main() {
  runApp(const MainApp());
}

class MainApp extends StatelessWidget {
  const MainApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Trader Timer',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.amber, brightness: Brightness.dark),
        useMaterial3: true,
      ),
      home: const TimerScreen(),
    );
  }
}

// ---------- Free vs Paid constants ----------

const int minTotalSecondsFree = 60; // 1 minute minimum for free
const int minTotalSecondsPaid = 15;
const int maxTotalSeconds = 59940;

const List<int> freePresetSeconds = [60, 120, 300, 600, 900, 1200, 1800, 3600];
const List<int> paidPresetSeconds = [
  15, 30, 45, 60, 120, 300, 600, 900, 1200, 1800, 3600,
];

// ---------- Helpers ----------

String formatIntervalLabel(int totalSeconds) {
  final m = totalSeconds ~/ 60;
  final s = totalSeconds % 60;
  if (m == 0) return '$s sec';
  if (s == 0) return '$m min';
  return '$m min $s sec';
}

String formatCountdown(int totalSeconds) {
  final m = totalSeconds ~/ 60;
  final s = totalSeconds % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

Future<List<String>> getWindowsVoices() async {
  if (!Platform.isWindows) return [];
  try {
    final result = await Process.run(
      'powershell',
      [
        '-NoProfile',
        '-Command',
        r"Add-Type -AssemblyName System.Speech; $s = New-Object System.Speech.Synthesis.SpeechSynthesizer; $s.GetInstalledVoices() | ForEach-Object { $_.VoiceInfo.Name }",
      ],
      runInShell: false,
    );
    if (result.exitCode != 0) return [];
    final out = (result.stdout as String).trim();
    if (out.isEmpty) return [];
    return out.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  } catch (_) {
    return [];
  }
}

Future<void> beepThenSpeakWindows(String phrase, {String? voiceName}) async {
  if (!Platform.isWindows) return;
  await Process.run(
    'powershell',
    ['-NoProfile', '-Command', '[Console]::Beep(800, 300)'],
    runInShell: false,
  );
  await Future<void>.delayed(const Duration(milliseconds: 400));
  final escaped = phrase.replaceAll("'", "''");
  final script = voiceName != null && voiceName.isNotEmpty
      ? "Add-Type -AssemblyName System.Speech; \$s = New-Object System.Speech.Synthesis.SpeechSynthesizer; \$s.SelectVoice('${voiceName.replaceAll("'", "''")}'); \$s.Speak('$escaped')"
      : "Add-Type -AssemblyName System.Speech; \$s = New-Object System.Speech.Synthesis.SpeechSynthesizer; \$s.Speak('$escaped')";
  Process.run(
    'powershell',
    ['-NoProfile', '-Command', script],
    runInShell: false,
  );
}

// ---------- TimerScreen ----------

class TimerScreen extends StatefulWidget {
  const TimerScreen({super.key});

  @override
  State<TimerScreen> createState() => _TimerScreenState();
}

class _TimerScreenState extends State<TimerScreen> with WidgetsBindingObserver {
  bool _isPaid = false;

  // Free mode: single timer (minutes only)
  Timer? _timer;
  Timer? _countdownTimer;
  int _intervalTotalSecondsFree = 300;
  int _intervalCountFree = 0;
  DateTime? _nextAlertAtFree;

  // Paid mode: multiple slots
  final List<TimerSlot> _slots = [];
  final Map<String, Timer> _periodicTimers = {};
  final Map<String, Timer> _countdownTimers = {};
  final Map<String, TextEditingController> _phraseControllers = {};
  List<String> _windowsVoices = [];
  static int _slotIdCounter = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSaved();
    if (Platform.isWindows) {
      getWindowsVoices().then((v) {
        if (mounted) setState(() => _windowsVoices = v);
      });
    }
    _ensureAtLeastOneSlot();
  }

  Future<void> _loadSaved() async {
    final data = await load();
    if (!mounted) return;
    setState(() {
      _isPaid = data.isPaid;
      _intervalTotalSecondsFree = data.freeIntervalSeconds;
      if (data.slots.isNotEmpty) {
        _slots.clear();
        _slots.addAll(data.slots);
        for (final s in _slots) {
          final match = RegExp(r'slot_(\d+)').firstMatch(s.id);
          if (match != null) {
            final n = int.tryParse(match.group(1)!);
            if (n != null && n >= _slotIdCounter) _slotIdCounter = n + 1;
          }
        }
      }
    });
  }

  void _ensureAtLeastOneSlot() {
    if (_isPaid && _slots.isEmpty) {
      setState(() {
        _slots.add(TimerSlot(id: 'slot_${_slotIdCounter++}', intervalTotalSeconds: 300));
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _countdownTimer?.cancel();
    for (final t in _periodicTimers.values) {
      t.cancel();
    }
    for (final t in _countdownTimers.values) {
      t.cancel();
    }
    for (final c in _phraseControllers.values) {
      c.dispose();
    }
    _phraseControllers.clear();
    super.dispose();
  }

  int _remainingSecondsFree() {
    if (_nextAlertAtFree == null) return 0;
    final d = _nextAlertAtFree!.difference(DateTime.now()).inSeconds;
    return d > 0 ? d : 0;
  }

  void _startFreeTimer() {
    setState(() {
      _nextAlertAtFree = DateTime.now().add(Duration(seconds: _intervalTotalSecondsFree));
    });
    _timer = Timer.periodic(Duration(seconds: _intervalTotalSecondsFree), (_) => _onTickFree());
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _onTickFree() {
    if (!mounted) return;
    setState(() {
      _intervalCountFree++;
      _nextAlertAtFree = DateTime.now().add(Duration(seconds: _intervalTotalSecondsFree));
    });
    _beepThenSpeakFree();
  }

  Future<void> _beepThenSpeakFree() async {
    if (Platform.isWindows) {
      await Process.run(
        'powershell',
        ['-NoProfile', '-Command', '[Console]::Beep(800, 300)'],
        runInShell: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
    } else {
      SystemSound.play(SystemSoundType.click);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      SystemSound.play(SystemSoundType.click);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    final m = _intervalTotalSecondsFree ~/ 60;
    final phrase = m == 1 ? '1 minute done' : '$m minutes done';
    if (Platform.isWindows) {
      final escaped = phrase.replaceAll("'", "''");
      Process.run(
        'powershell',
        [
          '-NoProfile',
          '-Command',
          "Add-Type -AssemblyName System.Speech; \$s = New-Object System.Speech.Synthesis.SpeechSynthesizer; \$s.Speak('$escaped')",
        ],
        runInShell: false,
      );
    }
  }

  void _stopFreeTimer() {
    _timer?.cancel();
    _timer = null;
    _countdownTimer?.cancel();
    _countdownTimer = null;
    setState(() {
      _intervalCountFree = 0;
      _nextAlertAtFree = null;
    });
  }

  void _startPaidTimer(TimerSlot slot) {
    final id = slot.id;
    _periodicTimers[id]?.cancel();
    _countdownTimers[id]?.cancel();
    setState(() {
      final idx = _slots.indexWhere((s) => s.id == id);
      if (idx >= 0) {
        _slots[idx] = _slots[idx].copyWith(
          isRunning: true,
          nextAlertAt: DateTime.now().add(Duration(seconds: slot.intervalTotalSeconds)),
        );
      }
    });
    final interval = slot.intervalTotalSeconds;
    _periodicTimers[id] = Timer.periodic(Duration(seconds: interval), (_) => _onTickPaid(id));
    _countdownTimers[id] = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _onTickPaid(String id) {
    final idx = _slots.indexWhere((s) => s.id == id);
    if (idx < 0 || !mounted) return;
    final slot = _slots[idx];
    setState(() {
      _slots[idx] = slot.copyWith(
        count: slot.count + 1,
        nextAlertAt: DateTime.now().add(Duration(seconds: slot.intervalTotalSeconds)),
      );
    });
    _beepThenSpeakPaid(_slots[idx]);
  }

  Future<void> _beepThenSpeakPaid(TimerSlot slot) async {
    if (Platform.isWindows) {
      await Process.run(
        'powershell',
        ['-NoProfile', '-Command', '[Console]::Beep(800, 300)'],
        runInShell: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
    } else {
      SystemSound.play(SystemSoundType.click);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      SystemSound.play(SystemSoundType.click);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    final phrase = slot.customPhrase?.trim().isNotEmpty == true
        ? slot.customPhrase!
        : _defaultPhraseForInterval(slot.intervalTotalSeconds);
    await beepThenSpeakWindows(phrase, voiceName: slot.voiceId);
  }

  String _defaultPhraseForInterval(int totalSeconds) {
    final m = totalSeconds ~/ 60;
    final s = totalSeconds % 60;
    if (m == 0) return s == 1 ? '1 second done' : '$s seconds done';
    if (s == 0) return m == 1 ? '1 minute done' : '$m minutes done';
    final parts = <String>[];
    if (m == 1) {
      parts.add('1 minute');
    } else if (m > 0) parts.add('$m minutes');
    if (s == 1) {
      parts.add('1 second');
    } else if (s > 0) parts.add('$s seconds');
    return '${parts.join(' ')} done';
  }

  void _stopPaidTimer(String id) {
    _periodicTimers[id]?.cancel();
    _periodicTimers.remove(id);
    _countdownTimers[id]?.cancel();
    _countdownTimers.remove(id);
    final idx = _slots.indexWhere((s) => s.id == id);
    if (idx >= 0) {
      setState(() {
        _slots[idx] = _slots[idx].copyWith(
          isRunning: false,
          count: 0,
          nextAlertAt: null,
        );
      });
    }
  }

  void _addPaidTimer() {
    setState(() {
      _slots.add(TimerSlot(id: 'slot_${_slotIdCounter++}', intervalTotalSeconds: 300));
    });
    saveSlots(_slots);
  }

  void _removePaidTimer(String id) {
    _stopPaidTimer(id);
    _phraseControllers[id]?.dispose();
    _phraseControllers.remove(id);
    setState(() => _slots.removeWhere((s) => s.id == id));
    _ensureAtLeastOneSlot();
    saveSlots(_slots);
  }

  static const _omit = Object();

  void _updatePaidSlot(String id, {int? intervalTotalSeconds, Object? customPhrase = _omit, Object? voiceId = _omit}) {
    final idx = _slots.indexWhere((s) => s.id == id);
    if (idx < 0) return;
    setState(() {
      var next = _slots[idx];
      if (intervalTotalSeconds != null) next = next.copyWith(intervalTotalSeconds: intervalTotalSeconds);
      if (!identical(customPhrase, _omit)) next = next.copyWith(customPhrase: customPhrase as String?);
      if (!identical(voiceId, _omit)) next = next.copyWith(voiceId: voiceId as String?);
      _slots[idx] = next;
    });
    saveSlots(_slots);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trader Timer', style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Free', style: TextStyle(color: _isPaid ? Colors.white54 : Colors.amber, fontSize: 14)),
                const SizedBox(width: 8),
                Switch(
                  value: _isPaid,
                  onChanged: (v) {
                    if (v && _slots.isEmpty) {
                      _slots.add(TimerSlot(id: 'slot_${_slotIdCounter++}', intervalTotalSeconds: 300));
                    }
                    setState(() => _isPaid = v);
                    saveIsPaid(v);
                    if (v) saveSlots(_slots);
                  },
                  activeThumbColor: Colors.amber,
                ),
                const SizedBox(width: 8),
                Text('Paid', style: TextStyle(color: _isPaid ? Colors.amber : Colors.white54, fontSize: 14)),
              ],
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: _isPaid ? _buildPaidContent() : _buildFreeContent(),
      ),
    );
  }

  Widget _buildFreeContent() {
    final running = _timer != null;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            'Beep + spoken alert every N minutes (minutes only)',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white70),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          if (!running) ...[
            Text(
              'How often? (min 1 min)',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white70),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: freePresetSeconds.map((sec) {
                final selected = _intervalTotalSecondsFree == sec;
                return FilterChip(
                  label: Text('${sec ~/ 60} min'),
                  selected: selected,
                  onSelected: (_) {
                    final next = sec.clamp(minTotalSecondsFree, maxTotalSeconds);
                    setState(() => _intervalTotalSecondsFree = next);
                    saveFreeInterval(next);
                  },
                  selectedColor: Colors.amber.withValues(alpha: 0.35),
                  checkmarkColor: Colors.amber,
                  labelStyle: TextStyle(fontWeight: selected ? FontWeight.w600 : FontWeight.normal, color: selected ? Colors.amber : null),
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton.filled(
                  onPressed: _intervalTotalSecondsFree <= minTotalSecondsFree
                      ? null
                      : () {
                          final next = (_intervalTotalSecondsFree - 60).clamp(minTotalSecondsFree, maxTotalSeconds);
                          setState(() => _intervalTotalSecondsFree = next);
                          saveFreeInterval(next);
                        },
                  icon: const Icon(Icons.remove),
                  style: IconButton.styleFrom(backgroundColor: Colors.white12, foregroundColor: Colors.white, minimumSize: const Size(48, 48)),
                ),
                const SizedBox(width: 16),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    '${_intervalTotalSecondsFree ~/ 60} min',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold, color: Colors.amber),
                  ),
                ),
                const SizedBox(width: 16),
                IconButton.filled(
                  onPressed: _intervalTotalSecondsFree >= maxTotalSeconds
                      ? null
                      : () {
                          final next = (_intervalTotalSecondsFree + 60).clamp(minTotalSecondsFree, maxTotalSeconds);
                          setState(() => _intervalTotalSecondsFree = next);
                          saveFreeInterval(next);
                        },
                  icon: const Icon(Icons.add),
                  style: IconButton.styleFrom(backgroundColor: Colors.white12, foregroundColor: Colors.white, minimumSize: const Size(48, 48)),
                ),
              ],
            ),
          ],
          if (running)
            Text(
              'Every ${_intervalTotalSecondsFree ~/ 60} min',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.amber.withValues(alpha: 0.9)),
            ),
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
            ),
            child: Column(
              children: [
                Text(
                  running ? 'Running' : 'Stopped',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: running ? Colors.green : Colors.grey,
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 16),
                if (running) ...[
                  Text(
                    '$_intervalCountFree × ${_intervalTotalSecondsFree ~/ 60} min done',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.amber, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  Text('Next alert in', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white70)),
                  const SizedBox(height: 4),
                  Text(
                    formatCountdown(_remainingSecondsFree()),
                    style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: Colors.amber,
                          fontFeatures: [const FontFeature.tabularFigures()],
                        ),
                  ),
                ] else
                  Text('Press Start to begin', style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.white54)),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: running ? null : _startFreeTimer,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Start'),
                style: FilledButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 20), textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 24),
              FilledButton.icon(
                onPressed: running ? _stopFreeTimer : null,
                icon: const Icon(Icons.stop),
                label: const Text('Stop'),
                style: FilledButton.styleFrom(backgroundColor: Colors.red, padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 20), textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPaidContent() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'Multiple timers • Seconds • Custom phrase • Voice',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white70),
            textAlign: TextAlign.center,
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            itemCount: _slots.length + 1,
            itemBuilder: (context, index) {
              if (index == _slots.length) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: OutlinedButton.icon(
                    onPressed: _addPaidTimer,
                    icon: const Icon(Icons.add),
                    label: const Text('Add timer'),
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.amber, side: const BorderSide(color: Colors.amber)),
                  ),
                );
              }
              return _buildPaidTimerCard(_slots[index]);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPaidTimerCard(TimerSlot slot) {
    final running = slot.isRunning;
    final remaining = slot.nextAlertAt == null
        ? 0
        : (slot.nextAlertAt!.difference(DateTime.now()).inSeconds).clamp(0, 99999);

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      color: Colors.white.withValues(alpha: 0.06),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Colors.amber.withValues(alpha: 0.3))),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!running) ...[
              Text('Interval (min 15 sec)', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Colors.white70)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: paidPresetSeconds.map((sec) {
                  final selected = slot.intervalTotalSeconds == sec;
                  return FilterChip(
                    label: Text(formatIntervalLabel(sec)),
                    selected: selected,
                    onSelected: (_) => _updatePaidSlot(slot.id, intervalTotalSeconds: sec.clamp(minTotalSecondsPaid, maxTotalSeconds)),
                    selectedColor: Colors.amber.withValues(alpha: 0.35),
                    checkmarkColor: Colors.amber,
                    labelStyle: TextStyle(fontWeight: selected ? FontWeight.w600 : FontWeight.normal, color: selected ? Colors.amber : null),
                  );
                }).toList(),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _stepper(context, 'min', slot.intervalMinutes, () {
                    _updatePaidSlot(slot.id, intervalTotalSeconds: (slot.intervalTotalSeconds - 60).clamp(minTotalSecondsPaid, maxTotalSeconds));
                  }, () {
                    _updatePaidSlot(slot.id, intervalTotalSeconds: (slot.intervalTotalSeconds + 60).clamp(minTotalSecondsPaid, maxTotalSeconds));
                  }, slot.intervalTotalSeconds >= 60 + minTotalSecondsPaid, slot.intervalTotalSeconds + 60 <= maxTotalSeconds),
                  const SizedBox(width: 16),
                  _stepper(context, 'sec', slot.intervalSeconds, () {
                    _updatePaidSlot(slot.id, intervalTotalSeconds: (slot.intervalTotalSeconds - 1).clamp(minTotalSecondsPaid, maxTotalSeconds));
                  }, () {
                    _updatePaidSlot(slot.id, intervalTotalSeconds: (slot.intervalTotalSeconds + 1).clamp(minTotalSecondsPaid, maxTotalSeconds));
                  }, slot.intervalTotalSeconds > minTotalSecondsPaid, slot.intervalTotalSeconds < maxTotalSeconds),
                ],
              ),
              const SizedBox(height: 16),
              Text('Say (optional)', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Colors.white70)),
              const SizedBox(height: 4),
              TextField(
                controller: _phraseControllers.putIfAbsent(slot.id, () {
                  final controller = TextEditingController(text: slot.customPhrase ?? '');
                  controller.addListener(() {
                    if (!mounted) return;
                    final id = slot.id;
                    final text = controller.text.trim();
                    _updatePaidSlot(id, customPhrase: text.isEmpty ? null : text);
                  });
                  return controller;
                }),
                decoration: InputDecoration(
                  hintText: 'e.g. Check charts',
                  hintStyle: TextStyle(color: Colors.white38),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.06),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                style: const TextStyle(color: Colors.white),
              ),
              const SizedBox(height: 8),
              if (_windowsVoices.isNotEmpty) ...[
                Text('Voice', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Colors.white70)),
                const SizedBox(height: 4),
                DropdownButtonFormField<String>(
                  initialValue: slot.voiceId != null && _windowsVoices.contains(slot.voiceId) ? slot.voiceId : null,
                  decoration: InputDecoration(
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.06),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  dropdownColor: const Color(0xFF1E1E1E),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('Default')),
                    ..._windowsVoices.map((v) => DropdownMenuItem(value: v, child: Text(v, overflow: TextOverflow.ellipsis))),
                  ],
                  onChanged: (v) => _updatePaidSlot(slot.id, voiceId: v),
                ),
                const SizedBox(height: 12),
              ],
            ],
            if (running) ...[
              Text(
                '${slot.count} × ${formatIntervalLabel(slot.intervalTotalSeconds)} done',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.amber, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Text('Next in ${formatCountdown(remaining)}', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white70)),
              const SizedBox(height: 12),
            ],
            Row(
              children: [
                FilledButton.icon(
                  onPressed: running ? null : () => _startPaidTimer(slot),
                  icon: const Icon(Icons.play_arrow, size: 20),
                  label: Text(running ? 'Running' : 'Start'),
                  style: FilledButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12)),
                ),
                const SizedBox(width: 12),
                if (running)
                  FilledButton.icon(
                    onPressed: () => _stopPaidTimer(slot.id),
                    icon: const Icon(Icons.stop, size: 20),
                    label: const Text('Stop'),
                    style: FilledButton.styleFrom(backgroundColor: Colors.red, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12)),
                  ),
                const Spacer(),
                if (_slots.length > 1)
                  IconButton(
                    onPressed: () => _removePaidTimer(slot.id),
                    icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                    tooltip: 'Remove timer',
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepper(BuildContext context, String label, int value, VoidCallback onMinus, VoidCallback onPlus, bool minusEnabled, bool plusEnabled) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filled(
          onPressed: minusEnabled ? onMinus : null,
          icon: const Icon(Icons.remove, size: 20),
          style: IconButton.styleFrom(backgroundColor: Colors.white12, foregroundColor: Colors.white, minimumSize: const Size(40, 40), padding: EdgeInsets.zero),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
          ),
          child: Text('$value', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold, color: Colors.amber)),
        ),
        const SizedBox(width: 8),
        IconButton.filled(
          onPressed: plusEnabled ? onPlus : null,
          icon: const Icon(Icons.add, size: 20),
          style: IconButton.styleFrom(backgroundColor: Colors.white12, foregroundColor: Colors.white, minimumSize: const Size(40, 40), padding: EdgeInsets.zero),
        ),
        const SizedBox(width: 4),
        Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54)),
      ],
    );
  }
}
