/// Data for one timer slot (paid: multiple; free: single, minutes-only).
class TimerSlot {
  TimerSlot({
    required this.id,
    this.intervalTotalSeconds = 300,
    this.customPhrase,
    this.voiceId,
    this.isRunning = false,
    this.count = 0,
    this.nextAlertAt,
  });

  final String id;
  int intervalTotalSeconds;
  String? customPhrase;
  String? voiceId;
  bool isRunning;
  int count;
  DateTime? nextAlertAt;

  int get intervalMinutes => intervalTotalSeconds ~/ 60;
  int get intervalSeconds => intervalTotalSeconds % 60;

  static const _omit = Object();

  /// For persistence: only id, interval, phrase, voice (no running state).
  Map<String, dynamic> toJson() => {
        'id': id,
        'intervalTotalSeconds': intervalTotalSeconds,
        'customPhrase': customPhrase,
        'voiceId': voiceId,
      };

  static TimerSlot fromJson(Map<String, dynamic> json) {
    return TimerSlot(
      id: json['id'] as String,
      intervalTotalSeconds: (json['intervalTotalSeconds'] as num?)?.toInt() ?? 300,
      customPhrase: json['customPhrase'] as String?,
      voiceId: json['voiceId'] as String?,
      isRunning: false,
      count: 0,
      nextAlertAt: null,
    );
  }

  TimerSlot copyWith({
    String? id,
    int? intervalTotalSeconds,
    Object? customPhrase = _omit,
    Object? voiceId = _omit,
    bool? isRunning,
    int? count,
    DateTime? nextAlertAt,
  }) {
    return TimerSlot(
      id: id ?? this.id,
      intervalTotalSeconds: intervalTotalSeconds ?? this.intervalTotalSeconds,
      customPhrase: identical(customPhrase, _omit) ? this.customPhrase : customPhrase as String?,
      voiceId: identical(voiceId, _omit) ? this.voiceId : voiceId as String?,
      isRunning: isRunning ?? this.isRunning,
      count: count ?? this.count,
      nextAlertAt: nextAlertAt ?? this.nextAlertAt,
    );
  }
}
