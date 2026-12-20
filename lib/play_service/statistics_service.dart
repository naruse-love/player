import 'dart:convert';
import 'dart:io';

import 'package:coriander_player/app_settings.dart';
import 'package:coriander_player/library/audio_library.dart';
import 'package:coriander_player/library/online_music_service.dart';
import 'package:coriander_player/utils.dart';
import 'package:flutter/foundation.dart';

/// 单次播放记录
class PlayRecord {
  final String path;
  final DateTime playedAt;

  /// 本次实际听了多少秒
  final int listenedSeconds;

  /// 是否超过曲目时长一半（计为一次完整播放）；
  /// 旧版本历史记录无此字段时为 null，查询时按曲目时长推断。
  final bool? isComplete;

  PlayRecord({
    required this.path,
    required this.playedAt,
    this.listenedSeconds = 0,
    this.isComplete,
  });

  Map<String, dynamic> toMap() => {
        "path": path,
        "played_at": playedAt.millisecondsSinceEpoch ~/ 1000,
        "listened_secs": listenedSeconds,
        if (isComplete != null) "is_complete": isComplete,
      };

  factory PlayRecord.fromMap(Map map) => PlayRecord(
        path: map["path"],
        playedAt:
            DateTime.fromMillisecondsSinceEpoch((map["played_at"] as int) * 1000),
        listenedSeconds: map["listened_secs"] ?? 0,
        isComplete: map["is_complete"] as bool?,
      );
}

/// 每首歌曲的统计汇总
class AudioStatistics {
  int playCount;

  /// secs since UNIX EPOCH, 上次播放时间
  int? lastPlayed;

  /// 累计听歌时长（秒）
  int totalListeningTime;

  /// 所有播放记录（含时间戳），按时间升序
  List<PlayRecord> playHistory;

  AudioStatistics({
    this.playCount = 0,
    this.lastPlayed,
    this.totalListeningTime = 0,
    List<PlayRecord>? playHistory,
  }) : playHistory = playHistory ?? [];

  Map<String, dynamic> toMap() => {
        "play_count": playCount,
        "last_played": lastPlayed,
        "total_listening_time": totalListeningTime,
        "play_history": playHistory.map((r) => r.toMap()).toList(),
      };

  factory AudioStatistics.fromMap(Map map) {
    final history = (map["play_history"] as List?)
            ?.map((e) => PlayRecord.fromMap(e))
            .toList() ??
        [];
    return AudioStatistics(
      playCount: map["play_count"] ?? 0,
      lastPlayed: map["last_played"],
      totalListeningTime: map["total_listening_time"] ?? 0,
      playHistory: history,
    );
  }
}

class StatisticsService extends ChangeNotifier {
  StatisticsService._();

  static StatisticsService? _instance;
  static StatisticsService get instance {
    _instance ??= StatisticsService._();
    return _instance!;
  }

  /// 单首歌曲保留的最大播放历史条数
  static const int maxHistoryPerTrack = 5000;

  /// path -> AudioStatistics
  final Map<String, AudioStatistics> _stats = {};

  /// 串行落盘状态
  bool _isSaving = false;
  bool _pendingSave = false;
  Future<void>? _activeSave;

  /// 所有播放记录（按时间降序）
  List<PlayRecord> get allRecords {
    final list = <PlayRecord>[];
    for (var stat in _stats.values) {
      list.addAll(stat.playHistory);
    }
    list.sort((a, b) => b.playedAt.compareTo(a.playedAt));
    return list;
  }

  /// 按播放次数降序
  List<MapEntry<String, AudioStatistics>> get sortedByPlayCount =>
      _stats.entries.toList()
        ..sort((a, b) => b.value.playCount.compareTo(a.value.playCount));

  /// 按累计听歌时长降序
  List<MapEntry<String, AudioStatistics>> get sortedByListeningTime =>
      _stats.entries.toList()
        ..sort(
            (a, b) => b.value.totalListeningTime.compareTo(a.value.totalListeningTime));

  /// 按最后播放时间降序
  List<MapEntry<String, AudioStatistics>> get sortedByLastPlayed =>
      _stats.entries.toList()
        ..sort((a, b) {
          if (a.value.lastPlayed == null && b.value.lastPlayed == null) return 0;
          if (a.value.lastPlayed == null) return 1;
          if (b.value.lastPlayed == null) return -1;
          return b.value.lastPlayed!.compareTo(a.value.lastPlayed!);
        });

  AudioStatistics? operator [](String path) => _stats[path];
  int getPlayCount(String path) => _stats[path]?.playCount ?? 0;
  int getListeningTime(String path) => _stats[path]?.totalListeningTime ?? 0;

  /// 判断一条记录是否计为一次完整播放（播放时长大于曲目一半）
  bool isCompletePlay(PlayRecord record) {
    if (record.isComplete != null) return record.isComplete!;
    final audio = findAudioByPath(record.path);
    if (audio != null && audio.duration > 0) {
      return record.listenedSeconds > audio.duration / 2;
    }
    return true;
  }

  /// 增加播放次数并记录
  void incrementPlayCount(String path, {int listenedSeconds = 0}) {
    final now = DateTime.now();
    final stat = _stats.putIfAbsent(path, () => AudioStatistics());

    stat.playCount++;
    if (listenedSeconds > 0) {
      stat.totalListeningTime += listenedSeconds;
      stat.lastPlayed = now.millisecondsSinceEpoch ~/ 1000;
      stat.playHistory.add(PlayRecord(
        path: path,
        playedAt: now,
        listenedSeconds: listenedSeconds,
        isComplete: true,
      ));
    }

    if (stat.playHistory.length > maxHistoryPerTrack) {
      stat.playHistory =
          stat.playHistory.sublist(stat.playHistory.length - maxHistoryPerTrack);
    }

    notifyListeners();
    _save();
  }

  /// 记录一次未超过半程的部分收听（只增时长，不增播放次数）
  void recordPartialListen(String path, {int listenedSeconds = 0}) {
    if (listenedSeconds <= 0) return;
    final now = DateTime.now();
    final stat = _stats.putIfAbsent(path, () => AudioStatistics());

    stat.totalListeningTime += listenedSeconds;
    stat.lastPlayed = now.millisecondsSinceEpoch ~/ 1000;
    stat.playHistory.add(PlayRecord(
      path: path,
      playedAt: now,
      listenedSeconds: listenedSeconds,
      isComplete: false,
    ));

    if (stat.playHistory.length > maxHistoryPerTrack) {
      stat.playHistory =
          stat.playHistory.sublist(stat.playHistory.length - maxHistoryPerTrack);
    }

    notifyListeners();
    _save();
  }

  // ─── 日期范围查询 ───────────────────────────────────────

  /// 查询闭区间 [start, end] 内的播放记录
  List<PlayRecord> queryByDateRange(DateTime start, DateTime end) {
    return allRecords.where((r) {
      return !r.playedAt.isBefore(start) && !r.playedAt.isAfter(end);
    }).toList();
  }

  /// 查询半开区间 [start, endExclusive) 内的播放记录
  List<PlayRecord> queryByHalfOpenRange(DateTime start, DateTime endExclusive) {
    return allRecords.where((r) {
      return !r.playedAt.isBefore(start) && r.playedAt.isBefore(endExclusive);
    }).toList();
  }

  List<PlayRecord> queryByDate(DateTime date) {
    final dayStart = DateTime(date.year, date.month, date.day);
    final dayEnd = dayStart.add(const Duration(days: 1));
    return queryByHalfOpenRange(dayStart, dayEnd);
  }

  /// 获取按天分组的播放记录（日期降序）
  Map<String, List<PlayRecord>> getGroupedByDay() {
    final map = <String, List<PlayRecord>>{};
    for (var record in allRecords) {
      final key = _dateKey(record.playedAt);
      map.putIfAbsent(key, () => []).add(record);
    }
    final sortedKeys = map.keys.toList()..sort((a, b) => b.compareTo(a));
    final sortedMap = <String, List<PlayRecord>>{};
    for (var key in sortedKeys) {
      sortedMap[key] = map[key]!;
    }
    return sortedMap;
  }

  /// 获取指定日期范围内的完整播放次数统计（仅计超过曲目一半的记录）
  Map<String, int> getCountByDateRange(DateTime start, DateTime end) {
    final map = <String, int>{};
    for (var record in queryByDateRange(start, end)) {
      if (!isCompletePlay(record)) continue;
      map[record.path] = (map[record.path] ?? 0) + 1;
    }
    return map;
  }

  /// 获取指定日期范围内的听歌时长统计（秒）
  Map<String, int> getListeningTimeByDateRange(DateTime start, DateTime end) {
    final map = <String, int>{};
    for (var record in queryByDateRange(start, end)) {
      map[record.path] = (map[record.path] ?? 0) + record.listenedSeconds;
    }
    return map;
  }

  /// 获取指定日期范围内的总听歌时长（秒）
  int getTotalListeningTime(DateTime start, DateTime end) {
    var total = 0;
    for (var record in queryByDateRange(start, end)) {
      total += record.listenedSeconds;
    }
    return total;
  }

  static String _dateKey(DateTime dt) =>
      "${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}";

  static String formatDateKey(DateTime dt) => _dateKey(dt);

  static DateTime? parseDateKey(String key) {
    try {
      final parts = key.split("-");
      return DateTime(
          int.parse(parts[0]), int.parse(parts[1]), int.parse(parts[2]));
    } catch (_) {
      return null;
    }
  }

  // ─── 持久化 ───────────────────────────────────────────

  Future<void> load() async {
    final supportPath = (await getAppDataDir()).path;
    final file = File("$supportPath\\statistics.json");
    if (!await file.exists()) return;

    try {
      final jsonStr = await file.readAsString();
      final Map data = json.decode(jsonStr);
      _stats.clear();
      for (var entry in data.entries) {
        _stats[entry.key] = AudioStatistics.fromMap(entry.value);
      }
    } catch (err, trace) {
      LOGGER.e("[statistics] load failed: $err", stackTrace: trace);
      try {
        final backup = File(
          "$supportPath\\statistics.corrupt.${DateTime.now().millisecondsSinceEpoch}.json",
        );
        await file.copy(backup.path);
      } catch (copyErr, copyTrace) {
        LOGGER.e(
          "[statistics] backup corrupt file failed: $copyErr",
          stackTrace: copyTrace,
        );
      }
    }
  }

  void _save() {
    _pendingSave = true;
    if (_isSaving) return;
    _activeSave = _drainSaveQueue();
  }

  /// 等待所有挂起的统计写入完成（用于退出应用前落盘）
  Future<void> flush() async {
    while (_activeSave != null) {
      await _activeSave;
    }
    if (_pendingSave) {
      _activeSave = _drainSaveQueue();
      await _activeSave;
    }
  }

  Future<void> _drainSaveQueue() async {
    _isSaving = true;
    try {
      while (_pendingSave) {
        _pendingSave = false;
        await _writeAtomically();
      }
    } finally {
      _isSaving = false;
      _activeSave = null;
    }
  }

  Future<void> _writeAtomically() async {
    try {
      final supportPath = (await getAppDataDir()).path;
      final dir = Directory(supportPath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final file = File("$supportPath\\statistics.json");
      final tmpFile = File("$supportPath\\statistics.json.tmp");
      final Map<String, dynamic> data = {};
      for (var entry in _stats.entries) {
        data[entry.key] = entry.value.toMap();
      }
      await tmpFile.writeAsString(json.encode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (err, trace) {
      LOGGER.e("[statistics] save failed: $err", stackTrace: trace);
    }
  }

  // ─── 工具 ─────────────────────────────────────────────

  static Audio? findAudioByPath(String path) {
    for (var audio in AudioLibrary.instance.audioCollection) {
      if (audio.path == path) return audio;
    }
    for (var audio in OnlineMusicService.instance.allTracks) {
      if (audio.path == path) return audio;
    }
    return null;
  }

  /// 格式化时长（秒 → "X 小时 Y 分钟" 或 "X 分钟" 或 "X 秒"）
  static String formatDuration(int totalSeconds) {
    if (totalSeconds < 60) return "${totalSeconds} 秒";
    final minutes = totalSeconds ~/ 60;
    if (minutes < 60) return "${minutes} 分钟";
    final hours = minutes ~/ 60;
    final remainMin = minutes % 60;
    if (remainMin == 0) return "${hours} 小时";
    return "${hours} 小时 ${remainMin} 分钟";
  }
}
