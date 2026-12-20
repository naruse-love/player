import 'dart:math' as math;

import 'package:coriander_player/app_paths.dart' as app_paths;
import 'package:coriander_player/library/online_music_service.dart';
import 'package:coriander_player/page/page_scaffold.dart';
import 'package:coriander_player/play_service/statistics_service.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// 日期范围选项
enum DateRangePreset {
  today("今天"),
  thisWeek("本周"),
  thisMonth("本月"),
  lastMonth("上月"),
  allTime("全部"),
  custom("自定义");

  final String label;
  const DateRangePreset(this.label);
}

/// 直方图分辨率
enum _ChartGranularity { hourly, daily, monthly }

class StatisticsPage extends StatefulWidget {
  const StatisticsPage({super.key});

  @override
  State<StatisticsPage> createState() => _StatisticsPageState();
}

class _StatisticsPageState extends State<StatisticsPage> {
  DateRangePreset _selectedPreset = DateRangePreset.today;
  DateTime? _customStart;
  DateTime? _customEnd;
  int? _selectedBinIndex;

  @override
  void initState() {
    super.initState();
    StatisticsService.instance.addListener(_onStatsChanged);
    OnlineMusicService.instance.addListener(_onStatsChanged);
    if (!OnlineMusicService.instance.isReady) {
      OnlineMusicService.instance.init();
    }
  }

  @override
  void dispose() {
    StatisticsService.instance.removeListener(_onStatsChanged);
    OnlineMusicService.instance.removeListener(_onStatsChanged);
    super.dispose();
  }

  void _onStatsChanged() => setState(() {});

  // ─── 日期范围计算 ───────────────────────────────────

  /// 时段开始（闭区间起点，当天 00:00:00）
  DateTime get _rangeStart {
    final now = DateTime.now();
    switch (_selectedPreset) {
      case DateRangePreset.today:
        return DateTime(now.year, now.month, now.day);
      case DateRangePreset.thisWeek:
        // 周一为周起始，取周一 00:00:00
        final monday = now.subtract(Duration(days: now.weekday - 1));
        return DateTime(monday.year, monday.month, monday.day);
      case DateRangePreset.thisMonth:
        return DateTime(now.year, now.month, 1);
      case DateRangePreset.lastMonth:
        final firstOfThis = DateTime(now.year, now.month, 1);
        return DateTime(firstOfThis.year, firstOfThis.month - 1, 1);
      case DateRangePreset.allTime:
        return DateTime(2000);
      case DateRangePreset.custom:
        final start = _customStart ?? DateTime(now.year, now.month, 1);
        return DateTime(start.year, start.month, start.day);
    }
  }

  /// 时段结束（半开区间终点，不包含该时刻）
  DateTime get _rangeEndExclusive {
    final now = DateTime.now();
    switch (_selectedPreset) {
      case DateRangePreset.today:
        return DateTime(now.year, now.month, now.day + 1);
      case DateRangePreset.thisWeek:
        // 下周一 00:00:00
        final nextMonday = now.add(Duration(days: 8 - now.weekday));
        return DateTime(nextMonday.year, nextMonday.month, nextMonday.day);
      case DateRangePreset.thisMonth:
        return DateTime(now.year, now.month + 1, 1);
      case DateRangePreset.lastMonth:
        return DateTime(now.year, now.month, 1);
      case DateRangePreset.allTime:
        return now.add(const Duration(seconds: 1));
      case DateRangePreset.custom:
        final end = _customEnd ?? now;
        return DateTime(end.year, end.month, end.day + 1);
    }
  }

  static int _calendarDayDiff(DateTime start, DateTime endExclusive) {
    final s = DateTime.utc(start.year, start.month, start.day);
    final e = DateTime.utc(endExclusive.year, endExclusive.month, endExclusive.day);
    return e.difference(s).inDays;
  }

  _ChartGranularity get _granularity {
    switch (_selectedPreset) {
      case DateRangePreset.today:
        return _ChartGranularity.hourly;
      case DateRangePreset.thisWeek:
        return _ChartGranularity.daily;
      case DateRangePreset.thisMonth:
      case DateRangePreset.lastMonth:
        return _ChartGranularity.daily;
      case DateRangePreset.allTime:
        return _ChartGranularity.monthly;
      case DateRangePreset.custom:
        final days = _calendarDayDiff(_rangeStart, _rangeEndExclusive);
        if (days <= 1) return _ChartGranularity.hourly;
        if (days <= 31) return _ChartGranularity.daily;
        return _ChartGranularity.monthly;
    }
  }

  String get _chartTitle {
    switch (_granularity) {
      case _ChartGranularity.hourly:
        return "按小时";
      case _ChartGranularity.daily:
        return "按天";
      case _ChartGranularity.monthly:
        return "按月";
    }
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final initialRange = DateTimeRange(
      start: _customStart ?? DateTime(now.year, now.month, 1),
      end: _customEnd ?? now,
    );
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: initialRange,
      firstDate: DateTime(2020),
      lastDate: now,
      locale: const Locale("zh"),
    );
    if (picked != null) {
      setState(() {
        _selectedPreset = DateRangePreset.custom;
        _customStart = picked.start;
        _customEnd = picked.end;
        _selectedBinIndex = null;
      });
    }
  }

  // ─── 直方图数据 ─────────────────────────────────────

  List<_ChartBin> _buildChartData(List<PlayRecord> records) {
    switch (_granularity) {
      case _ChartGranularity.hourly:
        return _buildHourlyBins(records);
      case _ChartGranularity.daily:
        return _buildDailyBins(records);
      case _ChartGranularity.monthly:
        return _buildMonthlyBins(records);
    }
  }

  List<_ChartBin> _buildHourlyBins(List<PlayRecord> records) {
    final bins = <_ChartBin>[];
    final start = _rangeStart;
    final dateStr = StatisticsService.formatDateKey(start);

    for (var h = 0; h < 24; h++) {
      final hourStart = DateTime(start.year, start.month, start.day, h);
      final hourEnd = hourStart.add(const Duration(hours: 1));
      final secs = records
          .where((r) =>
              !r.playedAt.isBefore(hourStart) && r.playedAt.isBefore(hourEnd))
          .fold(0, (sum, r) => sum + r.listenedSeconds);
      final hStr = h.toString().padLeft(2, '0');
      final nextHStr = (h + 1).toString().padLeft(2, '0');
      bins.add(_ChartBin(
        label: "$hStr:00",
        detailTitle: "$dateStr $hStr:00 - $nextHStr:00",
        seconds: secs,
        start: hourStart,
        endExclusive: hourEnd,
      ));
    }
    return bins;
  }

  List<_ChartBin> _buildDailyBins(List<PlayRecord> records) {
    final bins = <_ChartBin>[];
    final start = _rangeStart;
    final days = _calendarDayDiff(start, _rangeEndExclusive);

    for (var i = 0; i < days; i++) {
      final dayStart = DateTime(start.year, start.month, start.day + i);
      final dayEnd = DateTime(start.year, start.month, start.day + i + 1);
      final secs = records
          .where((r) =>
              !r.playedAt.isBefore(dayStart) && r.playedAt.isBefore(dayEnd))
          .fold(0, (sum, r) => sum + r.listenedSeconds);
      bins.add(_ChartBin(
        label: "${dayStart.month}/${dayStart.day}",
        detailTitle: StatisticsService.formatDateKey(dayStart),
        seconds: secs,
        start: dayStart,
        endExclusive: dayEnd,
      ));
    }
    return bins;
  }

  List<_ChartBin> _buildMonthlyBins(List<PlayRecord> records) {
    final bins = <_ChartBin>[];

    // 按补零后的年月分组，避免字符串排序时 "2026-10" 排在 "2026-2" 前面
    final monthSet = <String>{};
    for (var r in records) {
      monthSet.add(
          "${r.playedAt.year}-${r.playedAt.month.toString().padLeft(2, '0')}");
    }

    if (monthSet.isEmpty) return [];

    final sortedMonths = monthSet.toList()..sort();
    for (var ym in sortedMonths) {
      final parts = ym.split("-");
      final year = int.parse(parts[0]);
      final month = int.parse(parts[1]);
      final monthStart = DateTime(year, month, 1);
      final monthEnd = DateTime(year, month + 1, 1);
      final secs = records
          .where((r) =>
              !r.playedAt.isBefore(monthStart) && r.playedAt.isBefore(monthEnd))
          .fold(0, (sum, r) => sum + r.listenedSeconds);
      final mStr = month.toString().padLeft(2, '0');
      bins.add(_ChartBin(
        label: "$year/$mStr",
        detailTitle: "$year年$month月",
        seconds: secs,
        start: monthStart,
        endExclusive: monthEnd,
      ));
    }
    return bins;
  }

  Map<String, List<PlayRecord>> _groupByDay(List<PlayRecord> records) {
    final map = <String, List<PlayRecord>>{};
    for (var r in records) {
      final key = StatisticsService.formatDateKey(r.playedAt);
      map.putIfAbsent(key, () => []).add(r);
    }
    final sortedKeys = map.keys.toList()..sort((a, b) => b.compareTo(a));
    return {for (var k in sortedKeys) k: map[k]!};
  }

  void _onBarTap(int index) {
    setState(() {
      _selectedBinIndex = _selectedBinIndex == index ? null : index;
    });
  }

  @override
  Widget build(BuildContext context) {
    final stats = StatisticsService.instance;
    final rangeRecords =
        stats.queryByHalfOpenRange(_rangeStart, _rangeEndExclusive);
    final chartBins = _buildChartData(rangeRecords);
    final hasChartData = chartBins.any((b) => b.seconds > 0);

    final totalPlays = rangeRecords.where(stats.isCompletePlay).length;
    final totalUniqueSongs = rangeRecords.map((r) => r.path).toSet().length;
    final totalListening =
        rangeRecords.fold(0, (sum, r) => sum + r.listenedSeconds);

    final selectedBin = (hasChartData &&
            _selectedBinIndex != null &&
            _selectedBinIndex! >= 0 &&
            _selectedBinIndex! < chartBins.length)
        ? chartBins[_selectedBinIndex!]
        : null;

    // 选中某根柱子时，下方排行榜和详情联动过滤为对应时间段
    final detailRecords = selectedBin == null
        ? rangeRecords
        : rangeRecords
            .where((r) =>
                !r.playedAt.isBefore(selectedBin.start) &&
                r.playedAt.isBefore(selectedBin.endExclusive))
            .toList();

    final detailGrouped = _groupByDay(detailRecords);
    final songCounts = <String, int>{};
    final songListening = <String, int>{};
    var detailPlays = 0;
    var detailListening = 0;
    for (var r in detailRecords) {
      if (stats.isCompletePlay(r)) {
        songCounts[r.path] = (songCounts[r.path] ?? 0) + 1;
        detailPlays++;
      }
      songListening[r.path] = (songListening[r.path] ?? 0) + r.listenedSeconds;
      detailListening += r.listenedSeconds;
    }

    final topSongs = songCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topListening = songListening.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final detailScopeLabel = selectedBin?.detailTitle;

    return PageScaffold(
      title: "统计",
      actions: [
        _buildDateSelector(context),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 80),
        children: [
          // 日期选择器
          _buildDateChips(context),

          // 摘要卡片
          _buildSummaryCards(
              context, totalPlays, totalUniqueSongs, totalListening),

          // 直方图
          if (hasChartData) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 4),
              child: Row(
                children: [
                  Text(
                    _chartTitle,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    "点击柱条查看对应时段详情",
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            _PlayChart(
              bins: chartBins,
              selectedIndex: selectedBin == null ? null : _selectedBinIndex,
              onBarTap: _onBarTap,
            ),
          ],

          // 当前选中时段提示条
          if (selectedBin != null)
            _buildSelectedBinBanner(
              context,
              bin: selectedBin,
              playCount: detailPlays,
              uniqueSongs: songListening.length,
              totalSeconds: detailListening,
            ),

          // 时段内 Top 歌曲
          if (topSongs.isNotEmpty) ...[
            _SectionHeader(
              title: detailScopeLabel == null
                  ? "本时段热门"
                  : "$detailScopeLabel 热门",
            ),
            for (var i = 0; i < math.min(10, topSongs.length); i++)
              _StatTile(
                path: topSongs[i].key,
                playCount: topSongs[i].value,
                rank: i + 1,
              ),
          ],

          // 最多收听
          if (topListening.isNotEmpty) ...[
            _SectionHeader(
              title: detailScopeLabel == null
                  ? "最多收听"
                  : "$detailScopeLabel 最多收听",
            ),
            for (var i = 0; i < math.min(10, topListening.length); i++)
              _ListeningTile(
                path: topListening[i].key,
                totalSeconds: topListening[i].value,
                rank: i + 1,
              ),
          ],

          const SizedBox(height: 16),

          // 播放详情（先按范围过滤再分组，避免历史日期被提前截断）
          _SectionHeader(
            title: detailScopeLabel == null
                ? "每日播放详情"
                : "$detailScopeLabel 播放详情",
          ),
          if (detailRecords.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
              child: Center(
                child: Text(
                  detailScopeLabel == null
                      ? "该时段没有播放记录"
                      : "$detailScopeLabel 没有播放记录",
                  style: const TextStyle(color: Colors.grey),
                ),
              ),
            )
          else
            for (var dayEntry in detailGrouped.entries)
              _DayGroup(
                dateKey: dayEntry.key,
                records: dayEntry.value,
              ),
        ],
      ),
    );
  }

  Widget _buildSelectedBinBanner(
    BuildContext context, {
    required _ChartBin bin,
    required int playCount,
    required int uniqueSongs,
    required int totalSeconds,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.primaryContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: scheme.primary.withValues(alpha: 0.25),
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.filter_alt_outlined, size: 18, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                "已选时段：${bin.detailTitle}  ·  $playCount 次  ·  $uniqueSongs 首  ·  ${StatisticsService.formatDuration(totalSeconds)}",
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => setState(() => _selectedBinIndex = null),
              icon: const Icon(Icons.close, size: 16),
              label: const Text("显示全部"),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDateSelector(BuildContext context) {
    return PopupMenuButton<DateRangePreset>(
      icon: const Icon(Icons.date_range),
      tooltip: "选择时间范围",
      onSelected: (preset) async {
        if (preset == DateRangePreset.custom) {
          await _pickDateRange();
        } else {
          setState(() {
            _selectedPreset = preset;
            _customStart = null;
            _customEnd = null;
            _selectedBinIndex = null;
          });
        }
      },
      itemBuilder: (_) => [
        ...DateRangePreset.values.where((p) => p != DateRangePreset.custom).map(
              (p) => PopupMenuItem(
                value: p,
                child: Row(
                  children: [
                    if (_selectedPreset == p)
                      Icon(Icons.check, size: 18,
                          color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 8),
                    Text(p.label),
                  ],
                ),
              ),
            ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: DateRangePreset.custom,
          child: Row(
            children: [
              Icon(Icons.edit_calendar, size: 18),
              SizedBox(width: 8),
              Text("自定义..."),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDateChips(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    String dateLabel;
    if (_selectedPreset == DateRangePreset.custom) {
      final s = _customStart;
      final e = _customEnd;
      if (s != null && e != null) {
        dateLabel = "${s.month}/${s.day} - ${e.month}/${e.day}";
      } else {
        dateLabel = "自定义";
      }
    } else {
      dateLabel = _selectedPreset.label;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          Icon(Icons.calendar_today, size: 16, color: scheme.primary),
          const SizedBox(width: 8),
          Text(
            dateLabel,
            style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
          ),
          const Spacer(),
          TextButton.icon(
            onPressed: _pickDateRange,
            icon: const Icon(Icons.edit, size: 16),
            label: const Text("自定义"),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryCards(
      BuildContext context, int totalPlays, int uniqueSongs, int totalListening) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: _SummaryCard(
              icon: Icons.play_circle_outline,
              label: "播放次数",
              value: "$totalPlays",
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _SummaryCard(
              icon: Icons.music_note_outlined,
              label: "听过歌曲",
              value: "$uniqueSongs",
              color: scheme.tertiary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _SummaryCard(
              icon: Icons.timer_outlined,
              label: "听歌时长",
              value: StatisticsService.formatDuration(totalListening),
              color: scheme.secondary,
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════
// 直方图组件
// ═══════════════════════════════════════════════════════

class _ChartBin {
  final String label;
  final String detailTitle;
  /// 该时段内的听歌时长（秒）
  final int seconds;
  final DateTime start;
  final DateTime endExclusive;

  const _ChartBin({
    required this.label,
    required this.detailTitle,
    required this.seconds,
    required this.start,
    required this.endExclusive,
  });

  /// 格式化秒数为简洁文本（先按整数分钟/秒进位，避免出现 1h60m 或 60s）
  static String formatSeconds(int totalSeconds) {
    if (totalSeconds < 60) return '${totalSeconds}s';
    final totalMinutes = (totalSeconds / 60).round();
    if (totalMinutes < 60) return '${totalMinutes}min';
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    return m == 0 ? '${h}h' : '${h}h${m}m';
  }
}

class _PlayChart extends StatelessWidget {
  final List<_ChartBin> bins;
  final int? selectedIndex;
  final ValueChanged<int> onBarTap;

  const _PlayChart({
    required this.bins,
    required this.selectedIndex,
    required this.onBarTap,
  });

  static const double _chartTop = 26.0;
  static const double _chartHeight = 144.0;
  static const double _labelHeight = 26.0;
  static const double _totalHeight = _chartTop + _chartHeight + _labelHeight;
  static const double _yAxisWidth = 52.0;
  static const double _slotWidth = 42.0;
  static const double _barWidth = 30.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxSeconds =
        bins.fold(0, (prev, b) => b.seconds > prev ? b.seconds : prev);
    if (maxSeconds == 0) return const SizedBox.shrink();

    final gridColor = scheme.onSurfaceVariant.withValues(alpha: 0.16);
    final axisStyle = TextStyle(
      color: scheme.onSurfaceVariant,
      fontSize: 10,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SizedBox(
        height: _totalHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 固定左侧 Y 轴，避免滚动时消失或压住第一根柱子
            SizedBox(
              width: _yAxisWidth,
              height: _totalHeight,
              child: Stack(
                children: [
                  for (var i = 0; i <= 4; i++)
                    Positioned(
                      left: 0,
                      right: 6,
                      top: _chartTop + _chartHeight * i / 4 - 7,
                      height: 14,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          _ChartBin.formatSeconds(
                            (maxSeconds * (4 - i) / 4).round(),
                          ),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.visible,
                          style: i == 0
                              ? axisStyle.copyWith(fontWeight: FontWeight.w600)
                              : axisStyle,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // 右侧可横向滚动柱状图区域
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const sidePad = 6.0;
                  final contentWidth = bins.length * _slotWidth + sidePad * 2;
                  final chartWidth = math.max(constraints.maxWidth, contentWidth);
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: chartWidth,
                      height: _totalHeight,
                      child: Stack(
                        children: [
                          // 横向参考线
                          for (var i = 0; i <= 4; i++)
                            Positioned(
                              left: 0,
                              right: 0,
                              top: _chartTop + _chartHeight * i / 4,
                              child: Container(
                                height: 0.5,
                                color: gridColor,
                              ),
                            ),
                          // 柱列
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: sidePad),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                for (var i = 0; i < bins.length; i++)
                                  _ChartBarColumn(
                                    bin: bins[i],
                                    maxSeconds: maxSeconds,
                                    slotWidth: _slotWidth,
                                    barWidth: _barWidth,
                                    chartTop: _chartTop,
                                    chartHeight: _chartHeight,
                                    labelHeight: _labelHeight,
                                    isSelected: selectedIndex == i,
                                    hasSelection: selectedIndex != null,
                                    onTap: () => onBarTap(i),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChartBarColumn extends StatefulWidget {
  final _ChartBin bin;
  final int maxSeconds;
  final double slotWidth;
  final double barWidth;
  final double chartTop;
  final double chartHeight;
  final double labelHeight;
  final bool isSelected;
  final bool hasSelection;
  final VoidCallback onTap;

  const _ChartBarColumn({
    required this.bin,
    required this.maxSeconds,
    required this.slotWidth,
    required this.barWidth,
    required this.chartTop,
    required this.chartHeight,
    required this.labelHeight,
    required this.isSelected,
    required this.hasSelection,
    required this.onTap,
  });

  @override
  State<_ChartBarColumn> createState() => _ChartBarColumnState();
}

class _ChartBarColumnState extends State<_ChartBarColumn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bin = widget.bin;
    final totalHeight =
        widget.chartTop + widget.chartHeight + widget.labelHeight;
    final barHeight = bin.seconds <= 0
        ? 0.0
        : math.max(3.0, widget.chartHeight * bin.seconds / widget.maxSeconds);

    final Color barColor;
    if (widget.isSelected) {
      barColor = scheme.primary;
    } else if (widget.hasSelection) {
      barColor = scheme.primary.withValues(alpha: _hovered ? 0.72 : 0.42);
    } else {
      barColor = scheme.primary.withValues(alpha: _hovered ? 0.85 : 1.0);
    }

    final slotHighlight = widget.isSelected
        ? scheme.primaryContainer.withValues(alpha: 0.45)
        : _hovered
            ? scheme.surfaceContainerHigh.withValues(alpha: 0.65)
            : Colors.transparent;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: bin.seconds > 0
            ? "${bin.detailTitle}\n${StatisticsService.formatDuration(bin.seconds)}"
            : "${bin.detailTitle}\n无播放记录",
        waitDuration: const Duration(milliseconds: 300),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: widget.slotWidth,
            height: totalHeight,
            decoration: BoxDecoration(
              color: slotHighlight,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.bottomCenter,
              children: [
                // 零值槽背景
                if (bin.seconds == 0)
                  Positioned(
                    top: widget.chartTop,
                    height: widget.chartHeight,
                    width: widget.barWidth,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: widget.isSelected
                            ? scheme.primary.withValues(alpha: 0.14)
                            : scheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(4),
                        border: widget.isSelected
                            ? Border.all(
                                color: scheme.primary.withValues(alpha: 0.5),
                                width: 1,
                              )
                            : null,
                      ),
                    ),
                  ),
                // 柱体
                if (bin.seconds > 0)
                  Positioned(
                    bottom: widget.labelHeight,
                    height: barHeight,
                    width: widget.barWidth,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: barColor,
                        borderRadius: BorderRadius.circular(4),
                        border: widget.isSelected
                            ? Border.all(
                                color: scheme.onPrimary.withValues(alpha: 0.7),
                                width: 1,
                              )
                            : null,
                      ),
                    ),
                  ),
                // 柱顶数值标签
                if (bin.seconds > 0)
                  Positioned(
                    bottom: widget.labelHeight + barHeight + 3,
                    left: -6,
                    right: -6,
                    child: Text(
                      _ChartBin.formatSeconds(bin.seconds),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.visible,
                      style: TextStyle(
                        color: widget.isSelected || !widget.hasSelection
                            ? scheme.primary
                            : scheme.primary.withValues(alpha: 0.65),
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                // 底部 X 轴标签
                Positioned(
                  bottom: 0,
                  height: widget.labelHeight,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Text(
                      bin.label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.visible,
                      style: TextStyle(
                        color: widget.isSelected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                        fontSize: 9.5,
                        fontWeight: widget.isSelected
                            ? FontWeight.w700
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════
// 摘要卡片
// ═══════════════════════════════════════════════════════

class _SummaryCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _SummaryCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 6),
                Text(label,
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════
// 每日播放分组
// ═══════════════════════════════════════════════════════

String _fallbackAudioTitle(String path) {
  if (path.startsWith("http://") || path.startsWith("https://")) {
    final segment = path.split("/").last.split("?").first;
    try {
      return Uri.decodeFull(segment);
    } catch (_) {
      return segment;
    }
  }
  return path.split("\\").last;
}

class _DayGroup extends StatelessWidget {
  final String dateKey;
  final List<PlayRecord> records;

  const _DayGroup({required this.dateKey, required this.records});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final stats = StatisticsService.instance;
    final dt = StatisticsService.parseDateKey(dateKey);
    final now = DateTime.now();
    final isToday = dt != null &&
        dt.year == now.year &&
        dt.month == now.month &&
        dt.day == now.day;

    final songRecords = <String, List<PlayRecord>>{};
    var dayPlays = 0;
    var daySeconds = 0;
    for (var r in records) {
      songRecords.putIfAbsent(r.path, () => []).add(r);
      if (stats.isCompletePlay(r)) dayPlays++;
      daySeconds += r.listenedSeconds;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Row(
            children: [
              Text(
                isToday ? "今天" : dateKey,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: isToday ? scheme.primary : scheme.onSurface,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  "$dayPlays 次 · ${songRecords.length} 首 · ${StatisticsService.formatDuration(daySeconds)}",
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
        ...songRecords.entries.map((entry) {
          final itemRecords = entry.value;
          final playCount = itemRecords.where(stats.isCompletePlay).length;
          final totalSeconds =
              itemRecords.fold(0, (sum, r) => sum + r.listenedSeconds);
          final times = itemRecords
              .map((r) =>
                  "${r.playedAt.hour.toString().padLeft(2, '0')}:${r.playedAt.minute.toString().padLeft(2, '0')}")
              .toList();

          return _DailySongTile(
            path: entry.key,
            count: playCount,
            totalSeconds: totalSeconds,
            times: times,
          );
        }),
      ],
    );
  }
}

class _DailySongTile extends StatelessWidget {
  final String path;
  final int count;
  final int totalSeconds;
  final List<String> times;

  const _DailySongTile({
    required this.path,
    required this.count,
    required this.totalSeconds,
    required this.times,
  });

  @override
  Widget build(BuildContext context) {
    final audio = StatisticsService.findAudioByPath(path);
    final isRemote = audio?.isRemote ??
        (path.startsWith("http://") || path.startsWith("https://"));
    final scheme = Theme.of(context).colorScheme;

    return ListTile(
      dense: true,
      leading: SizedBox(
        width: 28,
        child: Center(
          child: Text(
            "$count",
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: count > 0
                  ? scheme.primary
                  : scheme.onSurfaceVariant.withValues(alpha: 0.55),
              fontSize: 13,
            ),
          ),
        ),
      ),
      title: Text(
        audio?.title ?? _fallbackAudioTitle(path),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14),
      ),
      subtitle: Row(
        children: [
          if (isRemote) ...[
            Text(
              "在线",
              style: TextStyle(
                fontSize: 10,
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
          ],
          if (audio != null) ...[
            Flexible(
              child: Text(
                audio.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              count == 0
                  ? "${times.join(" ")} · 未过半 (${StatisticsService.formatDuration(totalSeconds)})"
                  : "${times.join(" ")} · ${StatisticsService.formatDuration(totalSeconds)}",
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      // AudioDetailPage 仅支持本地曲库索引查询，在线曲目避免误跳空指针
      onTap: audio != null && !audio.isRemote
          ? () => context.push(
                "${app_paths.AUDIOS_PAGE}/detail",
                extra: audio,
              )
          : null,
    );
  }
}

// ═══════════════════════════════════════════════════════
// 通用组件
// ═══════════════════════════════════════════════════════

/// 最多收听条目
class _ListeningTile extends StatelessWidget {
  final String path;
  final int totalSeconds;
  final int? rank;

  const _ListeningTile({
    required this.path,
    required this.totalSeconds,
    this.rank,
  });

  @override
  Widget build(BuildContext context) {
    final audio = StatisticsService.findAudioByPath(path);
    final isRemote = audio?.isRemote ??
        (path.startsWith("http://") || path.startsWith("https://"));
    final scheme = Theme.of(context).colorScheme;

    return ListTile(
      leading: rank != null
          ? SizedBox(
              width: 32,
              child: Center(
                child: Text(
                  "#$rank",
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: rank! <= 3 ? scheme.primary : null,
                    fontSize: 14,
                  ),
                ),
              ),
            )
          : null,
      title: Text(
        audio?.title ?? _fallbackAudioTitle(path),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14),
      ),
      subtitle: Text(
        [
          if (isRemote) "在线",
          if (audio != null) audio.artist,
          StatisticsService.formatDuration(totalSeconds),
        ].join(" · "),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
      ),
      trailing: Text(
        StatisticsService.formatDuration(totalSeconds),
        style: TextStyle(
          fontWeight: FontWeight.bold,
          color: scheme.primary,
          fontSize: 13,
        ),
      ),
      onTap: audio != null && !audio.isRemote
          ? () => context.push(
                "${app_paths.AUDIOS_PAGE}/detail",
                extra: audio,
              )
          : null,
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  final String path;
  final int playCount;
  final int? rank;

  const _StatTile({
    required this.path,
    required this.playCount,
    this.rank,
  });

  @override
  Widget build(BuildContext context) {
    final audio = StatisticsService.findAudioByPath(path);
    final isRemote = audio?.isRemote ??
        (path.startsWith("http://") || path.startsWith("https://"));
    final scheme = Theme.of(context).colorScheme;

    return ListTile(
      leading: rank != null
          ? SizedBox(
              width: 32,
              child: Center(
                child: Text(
                  "#$rank",
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: rank! <= 3 ? scheme.primary : null,
                    fontSize: 14,
                  ),
                ),
              ),
            )
          : null,
      title: Text(
        audio?.title ?? _fallbackAudioTitle(path),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14),
      ),
      subtitle: Text(
        [
          if (isRemote) "在线",
          if (audio != null) audio.artist,
          "$playCount 次",
        ].join(" · "),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
      ),
      trailing: Text(
        "$playCount",
        style: TextStyle(
          fontWeight: FontWeight.bold,
          color: scheme.primary,
          fontSize: 16,
        ),
      ),
      onTap: audio != null && !audio.isRemote
          ? () => context.push(
                "${app_paths.AUDIOS_PAGE}/detail",
                extra: audio,
              )
          : null,
    );
  }
}
