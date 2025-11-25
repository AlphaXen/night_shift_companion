import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:url_launcher/url_launcher.dart';

void main() {
  runApp(const UltimateNightShiftApp());
}

class UltimateNightShiftApp extends StatelessWidget {
  const UltimateNightShiftApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Night Shift Companion Pro',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.blue,
        brightness: Brightness.light,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.blue,
        brightness: Brightness.dark,
      ),
      themeMode: ThemeMode.system,
      home: const MainScreen(),
    );
  }
}

// ===================== MODELS =====================

class PhoneRule {
  final int? id;
  final String phone;
  final String message;

  PhoneRule({this.id, required this.phone, required this.message});

  Map<String, dynamic> toMap() => {
        'id': id,
        'phone': phone,
        'message': message,
      };

  factory PhoneRule.fromMap(Map<String, dynamic> map) => PhoneRule(
        id: map['id'] as int?,
        phone: map['phone'] as String,
        message: map['message'] as String,
      );
}

class SleepEntry {
  final DateTime sleepTime;
  final DateTime wakeTime;
  final bool isNightShift;

  SleepEntry({
    required this.sleepTime,
    required this.wakeTime,
    required this.isNightShift,
  });

  Duration get duration => wakeTime.difference(sleepTime);

  String get formattedDuration {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    return '${hours}h ${minutes}m';
  }

  Map<String, dynamic> toMap() => {
        'sleepTime': sleepTime.toIso8601String(),
        'wakeTime': wakeTime.toIso8601String(),
        'isNightShift': isNightShift,
      };

  factory SleepEntry.fromMap(Map<String, dynamic> map) => SleepEntry(
        sleepTime: DateTime.parse(map['sleepTime']),
        wakeTime: DateTime.parse(map['wakeTime']),
        isNightShift: map['isNightShift'] as bool,
      );
}

// ===================== DATABASE =====================

class RulesDb {
  static final RulesDb instance = RulesDb._internal();
  RulesDb._internal();

  Database? _db;

  Future<Database> get db async {
    if (_db != null) return _db!;
    _db = await _open();
    return _db!;
  }

  Future<Database> _open() async {
    final dbPath = await getDatabasesPath();
    final path = p.join(dbPath, 'night_shift_app.db');
    return openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE phone_rules (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            phone TEXT NOT NULL,
            message TEXT NOT NULL
          )
        ''');
      },
    );
  }

  Future<List<PhoneRule>> getRules() async {
    final database = await db;
    final maps = await database.query('phone_rules', orderBy: 'id DESC');
    return maps.map((m) => PhoneRule.fromMap(m)).toList();
  }

  Future<int> insertRule(PhoneRule rule) async {
    final database = await db;
    return database.insert('phone_rules', rule.toMap());
  }

  Future<int> updateRule(PhoneRule rule) async {
    final database = await db;
    return database.update(
      'phone_rules',
      rule.toMap(),
      where: 'id = ?',
      whereArgs: [rule.id],
    );
  }

  Future<int> deleteRule(int id) async {
    final database = await db;
    return database.delete(
      'phone_rules',
      where: 'id = ?',
      whereArgs: [id],
    );
  }
}

// ===================== SLEEP MANAGER =====================

class SleepManager {
  static final SleepManager instance = SleepManager._internal();
  SleepManager._internal();

  List<SleepEntry> _entries = [];
  int _dailyTargetHours = 7;
  bool _isNightShiftWorker = true;

  List<SleepEntry> get entries => List.unmodifiable(_entries);
  int get dailyTargetHours => _dailyTargetHours;
  bool get isNightShiftWorker => _isNightShiftWorker;

  Future<void> loadData() async {
    final prefs = await SharedPreferences.getInstance();
    final entriesJson = prefs.getString('sleepEntries');
    if (entriesJson != null) {
      final list = jsonDecode(entriesJson) as List;
      _entries = list.map((e) => SleepEntry.fromMap(e)).toList();
    }
    _dailyTargetHours = prefs.getInt('dailyTargetHours') ?? 7;
    _isNightShiftWorker = prefs.getBool('isNightShiftWorker') ?? true;
  }

  Future<void> saveData() async {
    final prefs = await SharedPreferences.getInstance();
    final entriesJson = jsonEncode(_entries.map((e) => e.toMap()).toList());
    await prefs.setString('sleepEntries', entriesJson);
    await prefs.setInt('dailyTargetHours', _dailyTargetHours);
    await prefs.setBool('isNightShiftWorker', _isNightShiftWorker);
  }

  void setDailyTarget(int hours) {
    _dailyTargetHours = hours;
    saveData();
  }

  void setNightShiftWorker(bool value) {
    _isNightShiftWorker = value;
    saveData();
  }

  void addEntry(SleepEntry entry) {
    _entries.add(entry);
    saveData();
  }

  Duration get todaySleepDuration {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    Duration total = Duration.zero;

    for (final e in _entries) {
      final day =
          DateTime(e.sleepTime.year, e.sleepTime.month, e.sleepTime.day);
      if (day == today) {
        total += e.duration;
      }
    }
    return total;
  }

  double get todayProgress {
    final targetMinutes = _dailyTargetHours * 60;
    final sleptMinutes = todaySleepDuration.inMinutes;
    if (targetMinutes == 0) return 0;
    return (sleptMinutes / targetMinutes).clamp(0, 1);
  }
}

// ===================== MAIN NAVIGATION =====================

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _selectedIndex = 0;

  final List<Widget> _screens = const [
    AutoReplyRulesScreen(),
    ShiftScheduleScreen(),
    BreakTimerScreen(),
    EnhancedSleepTrackerScreen(),
    ContactListScreen(),
    HealthTipsScreen(),
    QuickNotesScreen(),
    SleepPlannerScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('🌙 Night Shift Companion Pro'),
        centerTitle: true,
      ),
      body: _screens[_selectedIndex],
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: (index) => setState(() => _selectedIndex = index),
        type: BottomNavigationBarType.fixed,
        selectedFontSize: 11,
        unselectedFontSize: 10,
        items: const [
          BottomNavigationBarItem(
              icon: Icon(Icons.message), label: 'Auto-Reply'),
          BottomNavigationBarItem(
              icon: Icon(Icons.calendar_today), label: 'Schedule'),
          BottomNavigationBarItem(icon: Icon(Icons.timer), label: 'Timer'),
          BottomNavigationBarItem(
              icon: Icon(Icons.nightlight), label: 'Sleep Log'),
          BottomNavigationBarItem(
              icon: Icon(Icons.contacts), label: 'Contacts'),
          BottomNavigationBarItem(icon: Icon(Icons.favorite), label: 'Health'),
          BottomNavigationBarItem(icon: Icon(Icons.note), label: 'Notes'),
          BottomNavigationBarItem(
              icon: Icon(Icons.analytics), label: 'Planner'),
        ],
      ),
    );
  }
}

// ===================== AUTO-REPLY RULES SCREEN =====================

class AutoReplyRulesScreen extends StatefulWidget {
  const AutoReplyRulesScreen({super.key});

  @override
  State<AutoReplyRulesScreen> createState() => _AutoReplyRulesScreenState();
}

class _AutoReplyRulesScreenState extends State<AutoReplyRulesScreen> {
  static const platform = MethodChannel('com.example.call/autoreply');

  List<PhoneRule> _rules = [];
  bool _isServiceRunning = false;

  @override
  void initState() {
    super.initState();
    _loadRules();
  }

  Future<void> _loadRules() async {
    final rules = await RulesDb.instance.getRules();
    setState(() => _rules = rules);
  }

  Future<void> _syncRulesToPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final list = _rules
        .map((r) => {'phone': r.phone.trim(), 'message': r.message.trim()})
        .toList();
    await prefs.setString('rulesJson', jsonEncode(list));
  }

  Future<void> _addOrEditRule({PhoneRule? rule}) async {
    final phoneController = TextEditingController(text: rule?.phone ?? '');
    final msgController = TextEditingController(text: rule?.message ?? '');

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text(rule == null ? 'Add Rule' : 'Edit Rule'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: phoneController,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Phone Number',
                    hintText: 'e.g., 01012345678',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: msgController,
                  maxLines: 3,
                  decoration:
                      const InputDecoration(labelText: 'Auto-Reply Message'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Save')),
          ],
        );
      },
    );

    if (result != true) return;

    final phone = phoneController.text.trim();
    final msg = msgController.text.trim();
    if (phone.isEmpty || msg.isEmpty) return;

    if (rule == null) {
      await RulesDb.instance.insertRule(PhoneRule(phone: phone, message: msg));
    } else {
      await RulesDb.instance
          .updateRule(PhoneRule(id: rule.id, phone: phone, message: msg));
    }

    await _loadRules();
    await _syncRulesToPrefs();
  }

  Future<void> _deleteRule(PhoneRule rule) async {
    if (rule.id == null) return;
    await RulesDb.instance.deleteRule(rule.id!);
    await _loadRules();
    await _syncRulesToPrefs();
  }

  Future<void> _startService() async {
    try {
      await _syncRulesToPrefs();
      await platform.invokeMethod('startService');
      setState(() => _isServiceRunning = true);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Service started')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Failed: $e')));
    }
  }

  Future<void> _stopService() async {
    try {
      await platform.invokeMethod('stopService');
      setState(() => _isServiceRunning = false);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Service stopped')));
    } catch (e) {
      debugPrint('Service stop failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Column(
      children: [
        Expanded(
          child: _rules.isEmpty
              ? const Center(
                  child: Text('No rules.\nTap + to add.',
                      textAlign: TextAlign.center))
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: _rules.length,
                  itemBuilder: (context, index) {
                    final rule = _rules[index];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        title: Text(rule.phone,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(rule.message,
                            maxLines: 2, overflow: TextOverflow.ellipsis),
                        onTap: () => _addOrEditRule(rule: rule),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline),
                          color: cs.error,
                          onPressed: () => _deleteRule(rule),
                        ),
                      ),
                    );
                  },
                ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _isServiceRunning ? null : _startService,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Start'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _isServiceRunning ? _stopService : null,
                      icon: const Icon(Icons.stop),
                      label: const Text('Stop'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                      _isServiceRunning
                          ? Icons.check_circle
                          : Icons.cancel_outlined,
                      color: _isServiceRunning ? cs.primary : cs.error),
                  const SizedBox(width: 8),
                  Text(_isServiceRunning ? 'Running' : 'Stopped',
                      style: TextStyle(
                          color: _isServiceRunning ? cs.primary : cs.error)),
                ],
              ),
              const SizedBox(height: 8),
              ElevatedButton.icon(
                onPressed: () => _addOrEditRule(),
                icon: const Icon(Icons.add),
                label: const Text('Add Rule'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ===================== SHIFT SCHEDULE SCREEN =====================

class ShiftScheduleScreen extends StatefulWidget {
  const ShiftScheduleScreen({super.key});

  @override
  State<ShiftScheduleScreen> createState() => _ShiftScheduleScreenState();
}

class _ShiftScheduleScreenState extends State<ShiftScheduleScreen> {
  List<Map<String, dynamic>> shifts = [];
  final dateCtrl = TextEditingController();
  final startCtrl = TextEditingController();
  final endCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    dateCtrl.dispose();
    startCtrl.dispose();
    endCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final json = prefs.getString('shifts');
    if (json != null) {
      setState(
          () => shifts = List<Map<String, dynamic>>.from(jsonDecode(json)));
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('shifts', jsonEncode(shifts));
  }

  void _add() {
    if (dateCtrl.text.isNotEmpty &&
        startCtrl.text.isNotEmpty &&
        endCtrl.text.isNotEmpty) {
      setState(() {
        shifts.add({
          'id': DateTime.now().millisecondsSinceEpoch,
          'date': dateCtrl.text,
          'startTime': startCtrl.text,
          'endTime': endCtrl.text,
        });
      });
      _save();
      dateCtrl.clear();
      startCtrl.clear();
      endCtrl.clear();
    }
  }

  void _delete(int id) {
    setState(() => shifts.removeWhere((s) => s['id'] == id));
    _save();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Shift Schedule',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                TextField(
                    controller: dateCtrl,
                    decoration: const InputDecoration(
                        labelText: 'Date (YYYY-MM-DD)',
                        border: OutlineInputBorder())),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                        child: TextField(
                            controller: startCtrl,
                            decoration: const InputDecoration(
                                labelText: 'Start',
                                border: OutlineInputBorder()))),
                    const SizedBox(width: 12),
                    Expanded(
                        child: TextField(
                            controller: endCtrl,
                            decoration: const InputDecoration(
                                labelText: 'End',
                                border: OutlineInputBorder()))),
                  ],
                ),
                const SizedBox(height: 12),
                SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                        onPressed: _add, child: const Text('Add Shift'))),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ...shifts.map((s) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(s['date'].toString()),
                subtitle: Text('${s['startTime']} - ${s['endTime']}'),
                trailing: IconButton(
                    icon: const Icon(Icons.delete, color: Colors.red),
                    onPressed: () => _delete(s['id'] as int)),
              ),
            )),
      ],
    );
  }
}

// ===================== BREAK TIMER SCREEN =====================

class BreakTimerScreen extends StatefulWidget {
  const BreakTimerScreen({super.key});

  @override
  State<BreakTimerScreen> createState() => _BreakTimerScreenState();
}

class _BreakTimerScreenState extends State<BreakTimerScreen> {
  int minutes = 15;
  int seconds = 0;
  bool isActive = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _start() {
    setState(() => isActive = true);
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        if (seconds == 0) {
          if (minutes == 0) {
            isActive = false;
            timer.cancel();
            _alert();
          } else {
            minutes--;
            seconds = 59;
          }
        } else {
          seconds--;
        }
      });
    });
  }

  void _alert() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Break Time Over!'),
        content: const Text('Your break has ended.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('OK'))
        ],
      ),
    );
  }

  void _pause() {
    _timer?.cancel();
    setState(() => isActive = false);
  }

  void _reset() {
    _timer?.cancel();
    setState(() {
      isActive = false;
      minutes = 15;
      seconds = 0;
    });
  }

  void _set(int mins) {
    _timer?.cancel();
    setState(() {
      isActive = false;
      minutes = mins;
      seconds = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text('Break Timer',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 32),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  children: [
                    Text(
                        '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}',
                        style: const TextStyle(
                            fontSize: 72, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        ElevatedButton(
                          onPressed: isActive ? _pause : _start,
                          style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green),
                          child: Text(isActive ? 'Pause' : 'Start'),
                        ),
                        const SizedBox(width: 12),
                        ElevatedButton(
                          onPressed: _reset,
                          style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.red),
                          child: const Text('Reset'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        OutlinedButton(
                            onPressed: () => _set(5),
                            child: const Text('5 min')),
                        const SizedBox(width: 8),
                        OutlinedButton(
                            onPressed: () => _set(15),
                            child: const Text('15 min')),
                        const SizedBox(width: 8),
                        OutlinedButton(
                            onPressed: () => _set(30),
                            child: const Text('30 min')),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ===================== ENHANCED SLEEP TRACKER (Simple) =====================

class EnhancedSleepTrackerScreen extends StatefulWidget {
  const EnhancedSleepTrackerScreen({super.key});

  @override
  State<EnhancedSleepTrackerScreen> createState() =>
      _EnhancedSleepTrackerScreenState();
}

class _EnhancedSleepTrackerScreenState
    extends State<EnhancedSleepTrackerScreen> {
  List<Map<String, dynamic>> logs = [];
  final dateCtrl = TextEditingController();
  final hoursCtrl = TextEditingController();
  String quality = 'good';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    dateCtrl.dispose();
    hoursCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final json = prefs.getString('sleepLogs');
    if (json != null) {
      setState(() => logs = List<Map<String, dynamic>>.from(jsonDecode(json)));
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('sleepLogs', jsonEncode(logs));
  }

  void _add() {
    if (dateCtrl.text.isNotEmpty && hoursCtrl.text.isNotEmpty) {
      setState(() {
        logs.add({
          'id': DateTime.now().millisecondsSinceEpoch,
          'date': dateCtrl.text,
          'hours': hoursCtrl.text,
          'quality': quality,
        });
      });
      _save();
      dateCtrl.clear();
      hoursCtrl.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Sleep Tracker',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                TextField(
                    controller: dateCtrl,
                    decoration: const InputDecoration(
                        labelText: 'Date (YYYY-MM-DD)',
                        border: OutlineInputBorder())),
                const SizedBox(height: 12),
                TextField(
                    controller: hoursCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'Hours Slept',
                        border: OutlineInputBorder())),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: quality,
                  decoration: const InputDecoration(
                      labelText: 'Quality', border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(
                        value: 'excellent', child: Text('Excellent')),
                    DropdownMenuItem(value: 'good', child: Text('Good')),
                    DropdownMenuItem(value: 'fair', child: Text('Fair')),
                    DropdownMenuItem(value: 'poor', child: Text('Poor')),
                  ],
                  onChanged: (v) => setState(() => quality = v!),
                ),
                const SizedBox(height: 12),
                SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                        onPressed: _add, child: const Text('Log Sleep'))),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ...logs.map((log) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                  title: Text(log['date'].toString()),
                  subtitle: Text('${log['hours']} hours - ${log['quality']}')),
            )),
      ],
    );
  }
}

// ===================== CONTACT LIST SCREEN =====================

class ContactListScreen extends StatefulWidget {
  const ContactListScreen({super.key});

  @override
  State<ContactListScreen> createState() => _ContactListScreenState();
}

class _ContactListScreenState extends State<ContactListScreen> {
  List<Map<String, dynamic>> contacts = [];
  final nameCtrl = TextEditingController();
  final phoneCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    nameCtrl.dispose();
    phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final json = prefs.getString('contacts');
    if (json != null) {
      setState(
          () => contacts = List<Map<String, dynamic>>.from(jsonDecode(json)));
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('contacts', jsonEncode(contacts));
  }

  void _add() {
    if (nameCtrl.text.isNotEmpty && phoneCtrl.text.isNotEmpty) {
      setState(() {
        contacts.add({
          'id': DateTime.now().millisecondsSinceEpoch,
          'name': nameCtrl.text,
          'phone': phoneCtrl.text,
          'favorite': false
        });
      });
      _save();
      nameCtrl.clear();
      phoneCtrl.clear();
    }
  }

  void _toggle(int id) {
    setState(() {
      final idx = contacts.indexWhere((c) => c['id'] == id);
      if (idx != -1) contacts[idx]['favorite'] = !contacts[idx]['favorite'];
    });
    _save();
  }

  void _delete(int id) {
    setState(() => contacts.removeWhere((c) => c['id'] == id));
    _save();
  }

  Future<void> _call(String phone) async {
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  @override
  Widget build(BuildContext context) {
    final sorted = List<Map<String, dynamic>>.from(contacts)
      ..sort(
          (a, b) => (b['favorite'] ? 1 : 0).compareTo(a['favorite'] ? 1 : 0));

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Contacts',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                        labelText: 'Name', border: OutlineInputBorder())),
                const SizedBox(height: 12),
                TextField(
                    controller: phoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                        labelText: 'Phone', border: OutlineInputBorder())),
                const SizedBox(height: 12),
                SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                        onPressed: _add, child: const Text('Add Contact'))),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ...sorted.map((c) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(c['name'].toString()),
                subtitle: Text(c['phone'].toString()),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(
                          c['favorite'] == true
                              ? Icons.star
                              : Icons.star_border,
                          color: c['favorite'] == true
                              ? Colors.yellow
                              : Colors.grey),
                      onPressed: () => _toggle(c['id'] as int),
                    ),
                    IconButton(
                        icon: const Icon(Icons.phone, color: Colors.green),
                        onPressed: () => _call(c['phone'].toString())),
                    IconButton(
                        icon: const Icon(Icons.delete, color: Colors.red),
                        onPressed: () => _delete(c['id'] as int)),
                  ],
                ),
              ),
            )),
      ],
    );
  }
}

// ===================== HEALTH TIPS SCREEN =====================

class HealthTipsScreen extends StatelessWidget {
  const HealthTipsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Health Tips',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 16),
        _tip('💧', 'Stay Hydrated',
            'Drink water regularly throughout your shift.'),
        _tip('🥗', 'Healthy Snacks', 'Choose fruits, nuts over sugary snacks.'),
        _tip('🚶', 'Take Walks',
            'Walk 5-10 min every hour to boost circulation.'),
        _tip('☀️', 'Morning Sunlight', 'Get 15-30 min sunlight after shift.'),
        _tip('☕', 'Limit Caffeine', 'Avoid caffeine 4-6 hours before sleep.'),
        const SizedBox(height: 24),
        const Text('Sleep Tips',
            style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: Colors.purple)),
        const SizedBox(height: 16),
        _tip('🌑', 'Dark Environment', 'Use blackout curtains or eye masks.'),
        _tip('❄️', 'Cool Temperature', 'Keep bedroom at 60-67°F (15-19°C).'),
        _tip('⏰', 'Consistent Routine', 'Same sleep/wake times daily.'),
        _tip('📱', 'Screen-Free Time', 'Avoid screens 30-60 min before bed.'),
        _tip('🧘', 'Relaxation', 'Try deep breathing or meditation.'),
      ],
    );
  }

  Widget _tip(String emoji, String title, String desc) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 32)),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text(desc, style: const TextStyle(color: Colors.grey)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ===================== QUICK NOTES SCREEN =====================

class QuickNotesScreen extends StatefulWidget {
  const QuickNotesScreen({super.key});

  @override
  State<QuickNotesScreen> createState() => _QuickNotesScreenState();
}

class _QuickNotesScreenState extends State<QuickNotesScreen> {
  List<Map<String, dynamic>> notes = [];
  final noteCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final json = prefs.getString('notes');
    if (json != null) {
      setState(() => notes = List<Map<String, dynamic>>.from(jsonDecode(json)));
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('notes', jsonEncode(notes));
  }

  void _add() {
    if (noteCtrl.text.trim().isNotEmpty) {
      setState(() {
        notes.add({
          'id': DateTime.now().millisecondsSinceEpoch,
          'text': noteCtrl.text,
          'date': DateTime.now().toString().substring(0, 16)
        });
      });
      _save();
      noteCtrl.clear();
    }
  }

  void _delete(int id) {
    setState(() => notes.removeWhere((n) => n['id'] == id));
    _save();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Quick Notes',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                TextField(
                    controller: noteCtrl,
                    maxLines: 4,
                    decoration: const InputDecoration(
                        labelText: 'Write a note...',
                        border: OutlineInputBorder())),
                const SizedBox(height: 12),
                SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                        onPressed: _add, child: const Text('Add Note'))),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ...notes.map((n) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(n['date'].toString(),
                            style: const TextStyle(
                                fontSize: 12, color: Colors.grey)),
                        IconButton(
                            icon: const Icon(Icons.delete,
                                color: Colors.red, size: 20),
                            onPressed: () => _delete(n['id'] as int)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(n['text'].toString()),
                  ],
                ),
              ),
            )),
      ],
    );
  }
}

// ===================== SLEEP PLANNER SCREEN (Advanced) =====================

class SleepPlannerScreen extends StatefulWidget {
  const SleepPlannerScreen({super.key});

  @override
  State<SleepPlannerScreen> createState() => _SleepPlannerScreenState();
}

class _SleepPlannerScreenState extends State<SleepPlannerScreen> {
  final sleepMgr = SleepManager.instance;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await sleepMgr.loadData();
    setState(() => _loaded = true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator());

    final todayDuration = sleepMgr.todaySleepDuration;
    final progress = sleepMgr.todayProgress;
    final hours = todayDuration.inHours;
    final minutes = todayDuration.inMinutes.remainder(60);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Sleep Planner',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                SizedBox(
                  width: 80,
                  height: 80,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CircularProgressIndicator(
                          value: progress, strokeWidth: 8),
                      Center(
                          child: Text('${(progress * 100).round()}%',
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold))),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Today Sleep',
                          style: Theme.of(context).textTheme.titleLarge),
                      Text(
                          '$hours h $minutes m / ${sleepMgr.dailyTargetHours} h'),
                      const SizedBox(height: 8),
                      Text(
                          progress >= 1 ? 'Target reached! 😴' : 'Keep going!'),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Settings',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Night Shift Worker'),
                  value: sleepMgr.isNightShiftWorker,
                  onChanged: (v) {
                    sleepMgr.setNightShiftWorker(v);
                    setState(() {});
                  },
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Text('Daily Target: '),
                    const Spacer(),
                    DropdownButton<int>(
                      value: sleepMgr.dailyTargetHours,
                      items: List.generate(8, (i) => i + 5)
                          .map((h) => DropdownMenuItem(
                              value: h, child: Text('$h hours')))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) {
                          sleepMgr.setDailyTarget(v);
                          setState(() {});
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ElevatedButton.icon(
          onPressed: () => _showAddDialog(),
          icon: const Icon(Icons.add),
          label: const Text('Add Sleep Entry'),
        ),
        const SizedBox(height: 16),
        if (sleepMgr.entries.isEmpty)
          const Card(
              child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('No entries yet')))),
        ...sleepMgr.entries.map((e) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading:
                    Icon(e.isNightShift ? Icons.dark_mode : Icons.wb_sunny),
                title: Text('${_fmt(e.sleepTime)} → ${_fmt(e.wakeTime)}'),
                subtitle: Text('Duration: ${e.formattedDuration}'),
              ),
            )),
      ],
    );
  }

  Future<void> _showAddDialog() async {
    DateTime? sleepTime;
    DateTime? wakeTime;
    bool isNightShift = true;

    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDlg) => AlertDialog(
          title: const Text('Add Sleep Entry'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Sleep Time'),
                subtitle:
                    Text(sleepTime == null ? 'Select...' : _fmt(sleepTime)),
                trailing: const Icon(Icons.schedule),
                onTap: () async {
                  final date = await showDatePicker(
                    context: context,
                    initialDate: DateTime.now(),
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2030),
                  );
                  if (date == null || !context.mounted) return;
                  final time = await showTimePicker(
                      context: context, initialTime: TimeOfDay.now());
                  if (time == null) return;
                  setDlg(() => sleepTime = DateTime(
                      date.year, date.month, date.day, time.hour, time.minute));
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wake Time'),
                subtitle: Text(wakeTime == null ? 'Select...' : _fmt(wakeTime)),
                trailing: const Icon(Icons.schedule),
                onTap: () async {
                  final date = await showDatePicker(
                    context: context,
                    initialDate: DateTime.now(),
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2030),
                  );
                  if (date == null || !context.mounted) return;
                  final time = await showTimePicker(
                      context: context, initialTime: TimeOfDay.now());
                  if (time == null) return;
                  setDlg(() => wakeTime = DateTime(
                      date.year, date.month, date.day, time.hour, time.minute));
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Night Shift Sleep'),
                value: isNightShift,
                onChanged: (v) => setDlg(() => isNightShift = v),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (sleepTime == null ||
                    wakeTime == null ||
                    wakeTime!.isBefore(sleepTime!)) {
                  return;
                }
                sleepMgr.addEntry(SleepEntry(
                    sleepTime: sleepTime!,
                    wakeTime: wakeTime!,
                    isNightShift: isNightShift));
                setState(() {});
                Navigator.pop(context);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  String _fmt(DateTime? dt) {
    if (dt == null) return '';
    return '${dt.year}-${_p(dt.month)}-${_p(dt.day)} ${_p(dt.hour)}:${_p(dt.minute)}';
  }

  String _p(int v) => v.toString().padLeft(2, '0');
}
