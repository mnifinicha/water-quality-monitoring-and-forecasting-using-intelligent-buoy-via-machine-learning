import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import '../navigation/custom_bottom_nav.dart';

class SensorGraphsPage extends StatefulWidget {
  final String buoyId;

  const SensorGraphsPage({
    super.key,
    this.buoyId = 'buoy_001',
  });

  @override
  State<SensorGraphsPage> createState() => _SensorGraphsPageState();
}

class _SensorGraphsPageState extends State<SensorGraphsPage> {
  String selectedPeriod = 'Day';

  // วันที่ที่เลือกของแต่ละ sensor
  final Map<String, DateTime?> selectedDates = {
    'temperature': null,
    'ph': null,
    'turbidity': null,
    'ec': null,
    'rainfall': null,
    'tds': null,
  };

  // เก็บข้อมูลจาก Firestore (raw)
  Map<String, List<SensorData>> sensorHistory = {
    'temperature': [],
    'ph': [],
    'turbidity': [],
    'ec': [],
    'rainfall': [],
    'tds': [],
  };

  bool isLoading = true;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  // ✅ ช่วงค่าคงที่ของแต่ละ sensor (min/max)
  final Map<String, _SensorRange> sensorRanges = const {
    'ph': _SensorRange(0, 14),
    'tds': _SensorRange(0, 1500),
    'ec': _SensorRange(0, 2240),
    'turbidity': _SensorRange(0, 1000),
    'temperature': _SensorRange(-20, 105),
    'rainfall': _SensorRange(0, 1023),
  };

  @override
  void initState() {
    super.initState();
    _fetchSensorData();
  }

  // ---------- Formatting helpers ----------
  int _yDecimals(String key) {
    switch (key) {
      case 'ph':
      case 'temperature':
        return 2; // pH / Temp แสดง 2 ตำแหน่ง
      default:
        return 0; // ที่เหลือจำนวนเต็ม
    }
  }

  // ดึงข้อมูลทั้งหมดจาก Firestore ตาม period (Day/Week/Month)
  Future<void> _fetchSensorData() async {
    setState(() {
      isLoading = true;
    });

    try {
      final DateTime startDate = _getStartDate(selectedPeriod);

      final querySnapshot = await _firestore
          .collection('sensor_timeseries')
          .where('buoy_id', isEqualTo: widget.buoyId)
          // .orderBy('timestamp_ms', descending: false)
          .orderBy('timestamp_ms', descending: true)
          .limit(50)
          .get();

      final filteredDocs = querySnapshot.docs.where((doc) {
        final ts = doc['timestamp_ms'];
        if (ts is int) {
          final time = DateTime.fromMillisecondsSinceEpoch(ts);
          return time.isAfter(startDate);
        }
        return false;
      }).toList();

      if (querySnapshot.docs.isNotEmpty) {
        final Map<String, List<SensorData>> tempData = {
          'temperature': [],
          'ph': [],
          'turbidity': [],
          'ec': [],
          'rainfall': [],
          'tds': [],
        };

        for (final doc in filteredDocs) {
          final data = doc.data();
          final parameter = (data['parameter'] as String?)?.toLowerCase();
          final value = data['value'];

          if (data['timestamp_ms'] == null) continue;
          final timestamp =
              DateTime.fromMillisecondsSinceEpoch(data['timestamp_ms'] as int);

          if (parameter != null &&
              value != null &&
              tempData.containsKey(parameter)) {
            tempData[parameter]!.add(
              SensorData(
                value: (value as num).toDouble(),
                timestamp: timestamp,
              ),
            );
          }
        }

        setState(() {
          sensorHistory = tempData;
          isLoading = false;
        });
      } else {
        setState(() {
          isLoading = false;
        });
      }
    } catch (e) {
      setState(() {
        isLoading = false;
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error loading data: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  DateTime _getStartDate(String period) {
    final now = DateTime.now();
    switch (period) {
      case 'Week':
        return now.subtract(const Duration(days: 7));
      case 'Month':
        return now.subtract(const Duration(days: 30));
      default:
        return now.subtract(const Duration(hours: 24));
    }
  }

  // ดึงข้อมูลของวันนั้น ๆ สำหรับ sensor เดียว
  Future<void> _fetchDataByDate(String sensorKey, DateTime date) async {
    try {
      final startOfDay = DateTime(date.year, date.month, date.day, 0, 0, 0);
      final endOfDay = DateTime(date.year, date.month, date.day, 23, 59, 59);

      final querySnapshot = await _firestore
          .collection('sensor_timeseries')
          .where('buoy_id', isEqualTo: widget.buoyId)
          .where('parameter', isEqualTo: sensorKey)
          .where('timestamp_ms',
              isGreaterThanOrEqualTo: startOfDay.millisecondsSinceEpoch)
          .orderBy('timestamp_ms', descending: true)
          .get();

      final List<SensorData> data = [];
      for (final doc in querySnapshot.docs) {
        final d = doc.data();
        final value = d['value'];
        if (d['timestamp_ms'] == null) continue;
        final timestamp =
            DateTime.fromMillisecondsSinceEpoch(d['timestamp_ms'] as int);

        if (value != null &&
            timestamp.isAfter(startOfDay) &&
            timestamp.isBefore(endOfDay)) {
          data.add(SensorData(
            value: (value as num).toDouble(),
            timestamp: timestamp,
          ));
        }
      }

      data.sort((a, b) => a.timestamp.compareTo(b.timestamp));

      setState(() {
        sensorHistory[sensorKey] = data;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error loading date: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  /// -------- Helpers for pretty chart --------

  int _bucketMinutes(String period) {
    switch (period) {
      case 'Week':
        return 60; // 1 ชม.
      case 'Month':
        return 720; // 12 ชม.
      case 'Day':
      default:
        return 10; // 10 นาที
    }
  }

  List<SensorData> _prettifySeries(List<SensorData> raw, String period) {
    if (raw.isEmpty) return raw;

    final bucketMs = _bucketMinutes(period) * 60 * 1000;
    final Map<int, List<SensorData>> buckets = {};

    for (final d in raw) {
      final key = d.timestamp.millisecondsSinceEpoch ~/ bucketMs;
      buckets.putIfAbsent(key, () => []).add(d);
    }

    final List<SensorData> out = [];
    final keys = buckets.keys.toList()..sort();
    for (final k in keys) {
      final list = buckets[k]!;
      final dt = DateTime.fromMillisecondsSinceEpoch(k * bucketMs);
      final avg =
          list.map((e) => e.value).reduce((a, b) => a + b) / list.length;
      out.add(SensorData(value: avg, timestamp: dt));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.black),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text(
          'Sensor Graphs',
          style: TextStyle(
            color: Colors.black,
            fontSize: 20,
            fontWeight: FontWeight.w600,
          ),
        ),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.black),
            onPressed: () {
              setState(() {
                selectedDates.updateAll((key, value) => null);
              });
              _fetchSensorData();
            },
          ),
        ],
      ),
      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  color: Colors.white,
                  child: Row(
                    children: [
                      _buildPeriodButton('Day'),
                      const SizedBox(width: 8),
                      _buildPeriodButton('Week'),
                      const SizedBox(width: 8),
                      _buildPeriodButton('Month'),
                    ],
                  ),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _fetchSensorData,
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        _buildSensorCard(
                            'Temperature Sensor', '°C', 'temperature'),
                        const SizedBox(height: 16),
                        _buildSensorCard('PH Sensor', '', 'ph'),
                        const SizedBox(height: 16),
                        _buildSensorCard(
                            'Turbidity Sensor', 'NTU', 'turbidity'),
                        const SizedBox(height: 16),
                        _buildSensorCard('EC Sensor', 'μS/cm', 'ec'),
                        const SizedBox(height: 16),
                        _buildSensorCard('Rain Sensor', 'mm', 'rainfall'),
                        const SizedBox(height: 16),
                        _buildSensorCard('TDS Sensor', 'ppm', 'tds'),
                      ],
                    ),
                  ),
                ),
              ],
            ),
      bottomNavigationBar: const CustomBottomNav(currentIndex: 1),
    );
  }

  Widget _buildPeriodButton(String period) {
    final isSelected = selectedPeriod == period;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() {
            selectedPeriod = period;
          });
          _fetchSensorData();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color:
                isSelected ? Colors.blue : Colors.blue.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            period,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: isSelected ? Colors.white : Colors.blue,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
              fontSize: 14,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSensorCard(String title, String unit, String sensorKey) {
    final List<SensorData> raw = sensorHistory[sensorKey] ?? [];
    final List<SensorData> data = _prettifySeries(raw, selectedPeriod);

    if (data.isEmpty) return _emptyCard(title, sensorKey);

    final _SensorRange? fixedRange = sensorRanges[sensorKey];

    final List<FlSpot> spots = [];
    for (int i = 0; i < data.length; i++) {
      double y = data[i].value;
      if (fixedRange != null) {
        if (y < fixedRange.min) y = fixedRange.min;
        if (y > fixedRange.max) y = fixedRange.max;
      }
      spots.add(FlSpot(i.toDouble(), y));
    }

    double minY;
    double maxY;
    if (fixedRange != null) {
      minY = fixedRange.min;
      maxY = fixedRange.max;
    } else {
      final values = data.map((e) => e.value).toList();
      final minValue = values.reduce((a, b) => a < b ? a : b);
      final maxValue = values.reduce((a, b) => a > b ? a : b);
      final range = (maxValue - minValue).abs();
      final padding = range < 1 ? 2.0 : range * 0.15;
      minY = minValue - padding;
      maxY = maxValue + padding;
    }

    double yInterval = _getHorizontalInterval(sensorKey, minY, maxY);

    if (fixedRange != null) {
      minY = fixedRange.min;
      maxY = fixedRange.max;
    }

    final double xInterval =
        data.length > 6 ? (data.length / 6).ceilToDouble() : 1.0;

    // ignore: unused_element
    String timeLabel(DateTime t) {
      if (selectedPeriod == 'Month') return DateFormat('dd/MM').format(t);
      if (selectedPeriod == 'Week') return DateFormat('MMMd HH:mm').format(t);
      return DateFormat('HH:mm').format(t);
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.black,
                ),
              ),
              _buildDateDropdown(sensorKey),
            ],
          ),
          if (unit.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                unit,
                style: TextStyle(fontSize: 11, color: Colors.grey[600]),
              ),
            ),
          const SizedBox(height: 16),
          SizedBox(
            height: 220,
            child: LineChart(
              LineChartData(
                minY: minY,
                maxY: maxY,
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: true,
                  horizontalInterval: yInterval,
                  verticalInterval:
                      data.length > 8 ? (data.length / 8).ceilToDouble() : 1.0,
                  getDrawingHorizontalLine: (value) => FlLine(
                    color: Colors.grey.withValues(alpha: 0.2),
                    strokeWidth: 1,
                  ),
                  getDrawingVerticalLine: (value) => FlLine(
                    color: Colors.grey.withValues(alpha: 0.10),
                    strokeWidth: 1,
                  ),
                ),
                extraLinesData: fixedRange != null
                    ? ExtraLinesData(
                        horizontalLines: [
                          HorizontalLine(
                            y: sensorRanges[sensorKey]!.max,
                            color: Colors.red.withValues(alpha: 0.4),
                            strokeWidth: 1.5,
                            dashArray: const [4, 4],
                            label: HorizontalLineLabel(
                              show: true,
                              alignment: Alignment.topRight,
                              labelResolver: (line) =>
                                  'max ${sensorRanges[sensorKey]!.max}',
                              style: const TextStyle(
                                  fontSize: 9, color: Colors.red),
                            ),
                          ),
                          HorizontalLine(
                            y: sensorRanges[sensorKey]!.min,
                            color: Colors.green.withValues(alpha: 0.4),
                            strokeWidth: 1.5,
                            dashArray: const [4, 4],
                            label: HorizontalLineLabel(
                              show: true,
                              alignment: Alignment.bottomRight,
                              labelResolver: (line) =>
                                  'min ${sensorRanges[sensorKey]!.min}',
                              style: const TextStyle(
                                  fontSize: 9, color: Colors.green),
                            ),
                          ),
                        ],
                      )
                    : const ExtraLinesData(),
                titlesData: FlTitlesData(
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 68, // เผื่อความกว้างตัวเลข
                      interval: yInterval,
                      getTitlesWidget: (value, meta) {
                        // ตำแหน่ง tick = minY + k*yInterval
                        final rel = (value - minY) / yInterval;
                        final diff = (rel - rel.roundToDouble()).abs();
                        if (diff > 0.1) return const SizedBox.shrink();

                        return Text(
                          value.toStringAsFixed(_yDecimals(sensorKey)),
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black87,
                          ),
                        );
                      },
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      interval: xInterval,
                      getTitlesWidget: (value, meta) {
                        final index = value.toInt();
                        if (index >= 0 && index < data.length) {
                          return Padding(
                            padding: const EdgeInsets.only(top: 6.0),
                            child: Text(
                              timeLabel(data[index].timestamp),
                              style: const TextStyle(
                                  fontSize: 10, color: Colors.grey),
                              textAlign: TextAlign.center,
                            ),
                          );
                        }
                        return const SizedBox.shrink();
                      },
                    ),
                  ),
                  rightTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false)),
                  topTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false)),
                ),
                borderData: FlBorderData(show: false),
                lineTouchData: LineTouchData(
                  enabled: true,
                  handleBuiltInTouches: true,
                  touchTooltipData: LineTouchTooltipData(
                    tooltipBgColor: Colors.black.withValues(alpha: 0.75),
                    getTooltipItems: (touchedSpots) {
                      return touchedSpots.map((barSpot) {
                        final index = barSpot.x.toInt();
                        if (index < 0 || index >= data.length) return null;
                        final d = data[index];
                        final timeStr =
                            DateFormat('dd/MM HH:mm').format(d.timestamp);
                        return LineTooltipItem(
                          '$timeStr\n${d.value.toStringAsFixed(_yDecimals(sensorKey))} $unit',
                          const TextStyle(color: Colors.white, fontSize: 11),
                        );
                      }).toList();
                    },
                  ),
                ),
                lineBarsData: [
                  LineChartBarData(
                    spots: spots,
                    isCurved: true,
                    preventCurveOverShooting: true,
                    isStrokeCapRound: true,
                    color: Colors.blue,
                    barWidth: 2,
                    dotData: const FlDotData(show: false),
                    belowBarData: BarAreaData(
                      show: true,
                      color: Colors.blue.withValues(alpha: 0.18),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyCard(String title, String sensorKey) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.black,
                ),
              ),
              _buildDateDropdown(sensorKey),
            ],
          ),
          const SizedBox(height: 80),
          const Center(
            child:
                Text('No data available', style: TextStyle(color: Colors.grey)),
          ),
          const SizedBox(height: 80),
        ],
      ),
    );
  }

  // ✅ interval “เข้าล็อก” กับ min/max
  double _getHorizontalInterval(String sensorKey, double minY, double maxY) {
    switch (sensorKey) {
      case 'temperature':
        return 21; // -20, 0, 20, 40, 60, 80, 100 (เลขไม่หาย)
      case 'ph':
        return 2; // 0..14 → แตะ 14 พอดี
      case 'tds':
        return 300; // 0..1500 → 5 ช่วง
      case 'ec':
        return 448; // 0..2240 → 5 ช่วง
      case 'turbidity':
        return 200; // 0..1000 → 5 ช่วง
      case 'rainfall':
        return 341; // 0..1023 → 3 ช่วง
      default:
        final range = (maxY - minY).abs();
        return range > 0 ? range / 3 : 5;
    }
  }

  Widget _buildDateDropdown(String sensorKey) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey[300]!),
        borderRadius: BorderRadius.circular(6),
      ),
      child: GestureDetector(
        onTap: () async {
          final DateTime? picked = await showDatePicker(
            context: context,
            initialDate: selectedDates[sensorKey] ?? DateTime.now(),
            firstDate: DateTime(2020),
            lastDate: DateTime.now(),
            builder: (context, child) {
              return Theme(
                data: Theme.of(context).copyWith(
                  colorScheme: const ColorScheme.light(primary: Colors.blue),
                ),
                child: child!,
              );
            },
          );
          if (picked != null) {
            setState(() {
              selectedDates[sensorKey] = picked;
            });
            _fetchDataByDate(sensorKey, picked);
          }
        },
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              selectedDates[sensorKey] != null
                  ? DateFormat('dd/MM/yy').format(selectedDates[sensorKey]!)
                  : 'Date',
              style: const TextStyle(fontSize: 12, color: Colors.black87),
            ),
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down, color: Colors.grey[600], size: 18),
          ],
        ),
      ),
    );
  }
}

class SensorData {
  final double value;
  final DateTime timestamp;

  SensorData({
    required this.value,
    required this.timestamp,
  });
}

class _SensorRange {
  final double min;
  final double max;
  const _SensorRange(this.min, this.max);
}
