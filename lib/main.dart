import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:windchime/src/rust/api/g0_spike.dart';
import 'package:windchime/src/rust/api/simple.dart';
import 'package:windchime/src/rust/frb_generated.dart';

const Color _kSakuraPink = Color(0xFFF4C6CE);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '铃音 · WindChime G0',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: _kSakuraPink,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const G0SpikeScreen(),
    );
  }
}

class G0SpikeScreen extends StatefulWidget {
  const G0SpikeScreen({super.key});

  @override
  State<G0SpikeScreen> createState() => _G0SpikeScreenState();
}

class _G0SpikeScreenState extends State<G0SpikeScreen> {
  String _greeting = '';
  SqliteProbeReport? _sqliteReport;
  String? _sqliteError;
  bool _loadingSqlite = false;

  StreamSubscription<HeartbeatTick>? _heartbeatSub;
  HeartbeatTick? _latestTick;
  String? _streamError;
  bool _streamRunning = false;

  @override
  void initState() {
    super.initState();
    _greeting = greet(name: 'Tom');
    _runSqliteProbe();
    _startHeartbeat();
  }

  @override
  void dispose() {
    _stopHeartbeat();
    super.dispose();
  }

  Future<void> _runSqliteProbe() async {
    setState(() {
      _loadingSqlite = true;
      _sqliteError = null;
    });
    try {
      final dir = await getApplicationSupportDirectory();
      final dbPath = '${dir.path}/g0_probe.db';
      final report = await runSqliteProbe(dbPath: dbPath);
      if (!mounted) return;
      setState(() {
        _sqliteReport = report;
        _loadingSqlite = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sqliteError = e.toString();
        _loadingSqlite = false;
      });
    }
  }

  void _startHeartbeat() {
    _heartbeatSub?.cancel();
    setState(() {
      _streamError = null;
      _streamRunning = true;
    });
    _heartbeatSub = startHeartbeatStream(intervalMs: BigInt.from(100)).listen(
      (tick) {
        if (!mounted) return;
        setState(() {
          _latestTick = tick;
        });
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _streamError = error.toString();
          _streamRunning = false;
        });
      },
      onDone: () {
        if (!mounted) return;
        setState(() {
          _streamRunning = false;
        });
      },
    );
  }

  void _stopHeartbeat() {
    _heartbeatSub?.cancel();
    _heartbeatSub = null;
    stopHeartbeatStream();
    if (mounted) {
      setState(() {
        _streamRunning = false;
      });
    }
  }

  String _formatSampleRate(int hz) {
    if (hz >= 1_000_000) {
      return '${(hz / 1_000_000).toStringAsFixed(4)} MHz';
    }
    return '${(hz / 1_000).toStringAsFixed(1)} kHz';
  }

  @override
  Widget build(BuildContext context) {
    final tick = _latestTick;
    final elapsedSec = tick == null ? 0.0 : tick.elapsedMs.toDouble() / 1000.0;
    final observedHz = (tick != null && elapsedSec > 0.2)
        ? (tick.seq.toDouble() / elapsedSec)
        : 0.0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('铃音 · G0 骨架与桥验证台'),
        backgroundColor: Colors.black26,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'FRB Bridge Sync Check',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: _kSakuraPink,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text('Result: `$_greeting`'),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'G0 Spike 2 · 10Hz StreamSink',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: _kSakuraPink,
                            ),
                          ),
                        ),
                        FilledButton.tonal(
                          onPressed: _streamRunning
                              ? _stopHeartbeat
                              : _startHeartbeat,
                          child: Text(_streamRunning ? '停止' : '启动'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_streamError != null)
                      Text(
                        'Stream Error: $_streamError',
                        style: const TextStyle(color: Colors.redAccent),
                      )
                    else
                      Text(
                        '状态: ${_streamRunning ? "运行中" : "已停止"}  |  '
                        'Ticks: ${tick?.seq ?? 0}  |  '
                        'Elapsed: ${elapsedSec.toStringAsFixed(1)}s  |  '
                        'Rate: ${observedHz.toStringAsFixed(2)} Hz',
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'G0 Spike 1 · Rust SQLite (bundled WAL)',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: _kSakuraPink,
                            ),
                          ),
                        ),
                        FilledButton.tonal(
                          onPressed: _loadingSqlite ? null : _runSqliteProbe,
                          child: const Text('重测'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_loadingSqlite)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (_sqliteError != null)
                      Text(
                        'SQLite Error: $_sqliteError',
                        style: const TextStyle(color: Colors.redAccent),
                      )
                    else if (_sqliteReport != null) ...[
                      Text(
                        'SQLite ${_sqliteReport!.sqliteVersion}  |  '
                        'journal_mode=${_sqliteReport!.journalMode}  |  '
                        'rows=${_sqliteReport!.rows.length}',
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _sqliteReport!.dbPath,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const Divider(height: 18),
                      for (final row in _sqliteReport!.rows)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            radius: 14,
                            backgroundColor: _kSakuraPink.withValues(
                              alpha: 0.25,
                            ),
                            child: Text(
                              '${row.id}',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          title: Text(row.title),
                          trailing: Text(
                            '${row.format.toUpperCase()} · ${_formatSampleRate(row.sampleRate)}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                    ],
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
