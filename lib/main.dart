import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runApp(const FeedHopperApp());
}

class FeedHopperApp extends StatelessWidget {
  const FeedHopperApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'خزانات العلف',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF10B981),
          secondary: Color(0xFF3B82F6),
          surface: Color(0xFF1E293B),
        ),
        cardTheme: CardThemeData(
          color: const Color(0xFF1E293B),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFF334155)),
          ),
        ),
      ),
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: HomeScreen(),
      ),
    );
  }
}

class MealSlot {
  bool enabled;
  int hour;
  int minute;
  int d1;
  bool r2;
  int dl;
  int d2;
  MealSlot(this.enabled, this.hour, this.minute, this.d1, this.r2, this.dl, this.d2);
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const List<String> stateNames = [
    'مغلق', 'يفتح', 'ينزل علف', 'يغلق', 'فتح يدوي',
    'إغلاق يدوي', 'خطأ/مهلة', 'معايرة الصفر', 'تثبيت', 'تصحيح دقيق'
  ];

  int _tab = 0;
  MqttServerClient? _client;
  bool _brokerConnected = false;
  bool _deviceOnline = false;
  String _connText = 'غير متصل بـ Mosquitto';

  // Live Status
  String _rtcTime = '--:--:--';
  String _rtcDate = '----/--/--';
  String _lastEvt = 'افتح تبويب الاتصال وأدخل كلمة المرور';
  int _cycToday = 0;
  int _h1St = 0, _h1Enc = 0, _h1Tgt = 50;
  int _h2St = 0, _h2Enc = 0, _h2Tgt = 50, _h2Seen = -1;
  String _devIp = '';

  // Config
  bool _useEnc = true, _autoHome = true, _useLim = false;
  bool _h1PwmInv = false, _h1DirInv = false, _h2PwmInv = false, _h2DirInv = false;
  double _spd1 = 80, _spd2 = 80;

  final _stCtrl = TextEditingController(text: '180');
  final _tolCtrl = TextEditingController(text: '2');
  final _h1TgtCtrl = TextEditingController(text: '50');
  final _h2TgtCtrl = TextEditingController(text: '50');
  final _o1mCtrl = TextEditingController(text: '200');
  final _c1mCtrl = TextEditingController(text: '220');
  final _o2mCtrl = TextEditingController(text: '200');
  final _c2mCtrl = TextEditingController(text: '220');
  final _toCtrl = TextEditingController(text: '12');
  final _dtCtrl = TextEditingController(text: '350');

  // Connection settings (Native MQTT TCP/TLS)
  final _hostCtrl = TextEditingController(text: 'mqtt.nexusnature.com');
  final _portCtrl = TextEditingController(text: '1883');
  final _userCtrl = TextEditingController(text: 'BYnxGAJ');
  final _passCtrl = TextEditingController(text: '');
  final _pfxCtrl = TextEditingController(text: 'feedhopper');
  bool _useTls = false;

  final List<MealSlot> _meals = [
    MealSlot(true, 7, 0, 10, true, 2, 10),
    MealSlot(false, 13, 0, 10, true, 2, 10),
    MealSlot(false, 19, 0, 10, true, 2, 10),
  ];

  @override
  void initState() {
    super.initState();
    _loadSavedConn();
  }

  Future<void> _loadSavedConn() async {
    final p = await SharedPreferences.getInstance();
    setState(() {
      _hostCtrl.text = p.getString('host') ?? 'mqtt.nexusnature.com';
      _portCtrl.text = (p.getInt('port') ?? 1883).toString();
      _userCtrl.text = p.getString('user') ?? 'BYnxGAJ';
      _passCtrl.text = p.getString('pass') ?? '';
      _pfxCtrl.text = p.getString('pfx') ?? 'feedhopper';
      _useTls = p.getBool('tls') ?? false;
    });
    if ((p.getString('host') ?? '').isNotEmpty && (p.getString('pass') ?? '').isNotEmpty) {
      _connectMqtt();
    }
  }

  Future<void> _saveAndConnect() async {
    final p = await SharedPreferences.getInstance();
    final port = int.tryParse(_portCtrl.text.trim()) ?? (_useTls ? 8883 : 1883);
    await p.setString('host', _hostCtrl.text.trim());
    await p.setInt('port', port);
    await p.setString('user', _userCtrl.text.trim());
    await p.setString('pass', _passCtrl.text);
    await p.setString('pfx', _pfxCtrl.text.trim().isEmpty ? 'feedhopper' : _pfxCtrl.text.trim());
    await p.setBool('tls', _useTls);
    await _connectMqtt();
  }

  void _toast(String msg, {bool err = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, textDirection: TextDirection.rtl),
      backgroundColor: err ? const Color(0xFFEF4444) : const Color(0xFF059669),
      duration: const Duration(seconds: 2),
    ));
  }

  Future<void> _connectMqtt() async {
    try { _client?.disconnect(); } catch (_) {}
    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim()) ?? (_useTls ? 8883 : 1883);
    final user = _userCtrl.text.trim();
    final pass = _passCtrl.text;
    final pfx = _pfxCtrl.text.trim().isEmpty ? 'feedhopper' : _pfxCtrl.text.trim();

    if (host.isEmpty) {
      _toast('أدخل عنوان الخادم أولاً', err: true);
      return;
    }

    setState(() {
      _brokerConnected = false;
      _connText = 'جاري الاتصال بـ $host:$port ...';
    });

    final cid = 'FeedApp_${DateTime.now().millisecondsSinceEpoch % 100000}';
    final client = MqttServerClient.withPort(host, cid, port);
    client.keepAlivePeriod = 30;
    client.connectTimeoutPeriod = 8000;
    client.autoReconnect = true;
    client.resubscribeOnAutoReconnect = true;
    client.logging(on: false);

    if (_useTls || port == 8883) {
      client.secure = true;
      client.onBadCertificate = (dynamic cert) => true;
    }

    client.onConnected = () {
      if (!mounted) return;
      setState(() {
        _brokerConnected = true;
        _connText = 'متصل بـ $host:$port (TCP${client.secure ? "/TLS" : ""})';
      });
      client.subscribe('$pfx/status', MqttQos.atLeastOnce);
      client.subscribe('$pfx/config', MqttQos.atLeastOnce);
      client.subscribe('$pfx/online', MqttQos.atLeastOnce);
      _pub('cmd', 'get_config');
      _toast('تم الاتصال بـ Mosquitto بنجاح');
    };

    client.onDisconnected = () {
      if (!mounted) return;
      setState(() {
        _brokerConnected = false;
        _connText = 'انقطع الاتصال — جاري إعادة المحاولة...';
      });
    };

    client.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(cid)
        .startClean()
        .withWillQos(MqttQos.atLeastOnce);

    _client = client;

    try {
      await client.connect(user.isEmpty ? null : user, pass.isEmpty ? null : pass);
      client.updates?.listen((List<MqttReceivedMessage<MqttMessage>> events) {
        if (events.isEmpty) return;
        final rec = events[0].payload as MqttPublishMessage;
        final text = utf8.decode(rec.payload.message, allowMalformed: true);
        final tp = events[0].topic;
        _handleMessage(tp, text, pfx);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _brokerConnected = false;
        _connText = 'فشل الاتصال: تأكد من المنفذ وكلمة المرور';
      });
      _toast('فشل الاتصال بـ Mosquitto', err: true);
    }
  }

  void _handleMessage(String tp, String text, String pfx) {
    if (!mounted) return;
    if (tp == '$pfx/online') {
      setState(() => _deviceOnline = text.trim() == '1');
    } else if (tp == '$pfx/status') {
      try {
        final d = jsonDecode(text) as Map<String, dynamic>;
        setState(() {
          _deviceOnline = true;
          _rtcTime = d['time']?.toString() ?? '--:--:--';
          _rtcDate = d['date']?.toString() ?? '----/--/--';
          _lastEvt = d['evt']?.toString() ?? '';
          _cycToday = (d['cyc'] ?? 0) as int;
          _devIp = d['ip']?.toString() ?? '';
          _h1St = (d['h1St'] ?? 0) as int;
          _h1Enc = (d['h1Enc'] ?? 0) as int;
          _h1Tgt = (d['h1Tgt'] ?? 50) as int;
          _h2St = (d['h2St'] ?? 0) as int;
          _h2Enc = (d['h2Enc'] ?? 0) as int;
          _h2Tgt = (d['h2Tgt'] ?? 50) as int;
          _h2Seen = (d['h2Seen'] ?? -1) as int;
        });
      } catch (_) {}
    } else if (tp == '$pfx/config') {
      try {
        final d = jsonDecode(text) as Map<String, dynamic>;
        setState(() {
          _useEnc = d['uEnc'] == true;
          _autoHome = d['aHm'] == true;
          _stCtrl.text = '${d['stM'] ?? 180}';
          _tolCtrl.text = '${d['tol'] ?? 2}';
          _o1mCtrl.text = '${d['o1m'] ?? 200}';
          _c1mCtrl.text = '${d['c1m'] ?? 220}';
          _o2mCtrl.text = '${d['o2m'] ?? 200}';
          _c2mCtrl.text = '${d['c2m'] ?? 220}';
          _h1TgtCtrl.text = '${d['h1Tgt'] ?? 50}';
          _h2TgtCtrl.text = '${d['h2Tgt'] ?? 50}';
          _spd1 = ((d['spd1'] ?? 80) as num).toDouble().clamp(30, 100);
          _spd2 = ((d['spd2'] ?? 80) as num).toDouble().clamp(30, 100);
          _h1PwmInv = d['h1PwmInv'] == true;
          _h1DirInv = d['h1DirInv'] == true;
          _h2PwmInv = d['h2PwmInv'] == true;
          _h2DirInv = d['h2DirInv'] == true;
          _useLim = d['useLim'] == true;
          _toCtrl.text = '${d['mvTo'] ?? 12}';
          _dtCtrl.text = '${d['dtMs'] ?? 350}';
          if (d['meals'] is List) {
            final ml = d['meals'] as List;
            for (int i = 0; i < 3 && i < ml.length; i++) {
              final m = ml[i] as Map<String, dynamic>;
              _meals[i] = MealSlot(
                m['en'] == true,
                (m['h'] ?? 7) as int,
                (m['m'] ?? 0) as int,
                (m['d1'] ?? 10) as int,
                m['r2'] == true,
                (m['dl'] ?? 2) as int,
                (m['d2'] ?? 10) as int,
              );
            }
          }
        });
      } catch (_) {}
    }
  }

  void _pub(String sub, String payload, [String? toastMsg]) {
    if (_client == null || _client!.connectionStatus?.state != MqttConnectionState.connected) {
      _toast('غير متصل بـ Mosquitto', err: true);
      return;
    }
    final pfx = _pfxCtrl.text.trim().isEmpty ? 'feedhopper' : _pfxCtrl.text.trim();
    final b = MqttClientPayloadBuilder();
    b.addUTF8String(payload);
    _client!.publishMessage('$pfx/$sub', MqttQos.atLeastOnce, b.payload!);
    if (toastMsg != null) _toast(toastMsg);
  }

  void _syncTime() {
    final n = DateTime.now();
    _pub('cmd', 'sync_time:${n.year},${n.month},${n.day},${n.hour},${n.minute},${n.second}', 'تم إرسال مزامنة الوقت');
  }

  void _saveMeals() {
    final parts = <String>[];
    for (int i = 0; i < 3; i++) {
      final m = _meals[i];
      parts.add('en$i=${m.enabled ? 1 : 0}&h$i=${m.hour}&m$i=${m.minute}&d1_$i=${m.d1}&r2_$i=${m.r2 ? 1 : 0}&dl_$i=${m.dl}&d2_$i=${m.d2}');
    }
    _pub('set_meals', parts.join('&'), 'تم حفظ المواعيد وإرسالها للجهاز');
  }

  void _saveCal() {
    final q = 'ue=${_useEnc ? 1 : 0}&ah=${_autoHome ? 1 : 0}&st=${_stCtrl.text}&tl=${_tolCtrl.text}'
        '&o1=${_o1mCtrl.text}&c1=${_c1mCtrl.text}&o2=${_o2mCtrl.text}&c2=${_c2mCtrl.text}'
        '&h1=${_h1TgtCtrl.text}&h2=${_h2TgtCtrl.text}';
    _pub('set_cal', q, 'تم حفظ المعايرة ومزامنة العقدة 2');
  }

  void _saveMotor() {
    final q = 's1=${_spd1.round()}&s2=${_spd2.round()}'
        '&p1=${_h1PwmInv ? 1 : 0}&d1=${_h1DirInv ? 1 : 0}'
        '&p2=${_h2PwmInv ? 1 : 0}&d2=${_h2DirInv ? 1 : 0}'
        '&lim=${_useLim ? 1 : 0}&to=${_toCtrl.text}&dt=${_dtCtrl.text}';
    _pub('set_motor', q, 'تم حفظ إعدادات المحركات');
  }

  String _stText(int s) => (s >= 0 && s < stateNames.length) ? stateNames[s] : '$s';

  Widget _badge(String text, Color bg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
        child: Text(text, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
      );

  Widget _btn(String label, Color bg, VoidCallback onTap, {Color fg = Colors.white}) =>
      Expanded(
        child: ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: bg, foregroundColor: fg,
            padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 6),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onPressed: onTap,
          child: Text(label, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
        ),
      );

  Widget _numField(String label, TextEditingController c) => Expanded(
        child: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: label, isDense: true, filled: true, fillColor: const Color(0xFF0F172A),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('خزانات العلف عن بُعد', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            Text(_connText, style: TextStyle(fontSize: 11, color: _brokerConnected ? const Color(0xFF10B981) : const Color(0xFFF59E0B))),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(_rtcTime, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF10B981))),
                Text(_rtcDate, style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8))),
              ],
            ),
          )
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF1E3A5F),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF3B82F6)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(child: Text(_lastEvt, style: const TextStyle(fontSize: 12.5, color: Color(0xFFBFDBFE)))),
                Text('اليوم: $_cycToday', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: [_buildDash(), _buildMeals(), _buildCal(), _buildMotor(), _buildConn()][_tab],
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        backgroundColor: const Color(0xFF1E293B),
        indicatorColor: const Color(0xFF10B981),
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard), label: 'الرئيسية'),
          NavigationDestination(icon: Icon(Icons.schedule), label: 'المواعيد'),
          NavigationDestination(icon: Icon(Icons.tune), label: 'المعايرة'),
          NavigationDestination(icon: Icon(Icons.settings_input_component), label: 'المحركات'),
          NavigationDestination(icon: Icon(Icons.cloud_done), label: 'الاتصال'),
        ],
      ),
    );
  }

  Widget _buildDash() {
    return Column(children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              const Text('حالة البوابات', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
              _badge(_deviceOnline ? 'الجهاز متصل' : 'الجهاز غير متصل', _deviceOnline ? const Color(0xFF065F46) : const Color(0xFF991B1B)),
            ]),
            const SizedBox(height: 10),
            ListTile(
              tileColor: const Color(0xFF263348),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              title: const Text('خزان العلف 1 (رئيسي)', style: TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text('الإنكودر: $_h1Enc / $_h1Tgt  ${_devIp.isNotEmpty ? "| $_devIp" : ""}'),
              trailing: _badge(_stText(_h1St), _h1St == 6 ? const Color(0xFF991B1B) : const Color(0xFF334155)),
            ),
            const SizedBox(height: 8),
            ListTile(
              tileColor: const Color(0xFF263348),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              title: const Text('خزان العلف 2 (ESP-NOW)', style: TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text('الإنكودر: $_h2Enc / $_h2Tgt | ${_h2Seen < 0 ? "بانتظار الإشارة" : (_h2Seen <= 12 ? "متصل" : "منقطع ${_h2Seen}ث")}'),
              trailing: _badge(_stText(_h2St), _h2St == 6 ? const Color(0xFF991B1B) : const Color(0xFF334155)),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(children: [
            const Align(alignment: Alignment.centerRight, child: Text('التشغيل السريع عن بُعد', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold))),
            const SizedBox(height: 10),
            Row(children: [
              _btn('تغذية كاملة (1 ثم 2)', const Color(0xFF10B981), () => _pub('cmd', 'test:both', 'بدأت دورة التغذية'), fg: const Color(0xFF042F2E)),
              const SizedBox(width: 8),
              _btn('إيقاف طارئ', const Color(0xFFEF4444), () => _pub('cmd', 'stop', 'تم الإيقاف الطارئ')),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              _btn('تجربة خزان 1', const Color(0xFF475569), () => _pub('cmd', 'test:1', 'تجربة خزان 1')),
              const SizedBox(width: 8),
              _btn('تجربة خزان 2', const Color(0xFF475569), () => _pub('cmd', 'test:2', 'تجربة خزان 2')),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              _btn('صدّادة 1', const Color(0xFFF59E0B), () => _pub('cmd', 'home:1', 'معايرة صدّادة 1'), fg: Colors.black),
              const SizedBox(width: 6),
              _btn('صدّادة 2', const Color(0xFFF59E0B), () => _pub('cmd', 'home:2', 'معايرة صدّادة 2'), fg: Colors.black),
              const SizedBox(width: 6),
              _btn('مزامنة الوقت', const Color(0xFF3B82F6), _syncTime),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              _btn('رفع سجل الحركات إلى GitHub الآن', const Color(0xFF334155), () => _pub('cmd', 'upload_log', 'جاري رفع السجل...')),
            ]),
          ]),
        ),
      ),
    ]);
  }

  Widget _buildMeals() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(children: [
          const Align(alignment: Alignment.centerRight, child: Text('الوجبات اليومية الثلاث', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold))),
          const SizedBox(height: 10),
          for (int i = 0; i < 3; i++) _mealCard(i),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF10B981), foregroundColor: const Color(0xFF042F2E), padding: const EdgeInsets.all(13)),
              onPressed: _saveMeals,
              child: const Text('حفظ المواعيد وإرسالها للجهاز', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          )
        ]),
      ),
    );
  }

  Widget _mealCard(int i) {
    final m = _meals[i];
    final tmStr = '${m.hour.toString().padLeft(2, '0')}:${m.minute.toString().padLeft(2, '0')}';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: const Color(0xFF263348), borderRadius: BorderRadius.circular(10)),
      child: Column(children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Row(children: [
            Switch(value: m.enabled, onChanged: (v) => setState(() => m.enabled = v)),
            Text('الوجبة ${i + 1}', style: const TextStyle(fontWeight: FontWeight.bold)),
          ]),
          OutlinedButton.icon(
            icon: const Icon(Icons.access_time, size: 16),
            label: Text(tmStr, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            onPressed: () async {
              final picked = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m.hour, minute: m.minute));
              if (picked != null) setState(() { m.hour = picked.hour; m.minute = picked.minute; });
            },
          ),
        ]),
        Row(children: [
          Expanded(
            child: TextFormField(
              key: ValueKey('d1_${i}_${m.d1}'), initialValue: '${m.d1}', keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'فتح 1 (ث)', isDense: true),
              onChanged: (v) => m.d1 = int.tryParse(v) ?? m.d1,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextFormField(
              key: ValueKey('dl_${i}_${m.dl}'), initialValue: '${m.dl}', keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'فاصل (ث)', isDense: true),
              onChanged: (v) => m.dl = int.tryParse(v) ?? m.dl,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextFormField(
              key: ValueKey('d2_${i}_${m.d2}'), initialValue: '${m.d2}', keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'فتح 2 (ث)', isDense: true),
              onChanged: (v) => m.d2 = int.tryParse(v) ?? m.d2,
            ),
          ),
        ]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero, dense: true,
          title: const Text('تشغيل خزان العلف 2 بعد خزان 1'),
          value: m.r2, onChanged: (v) => setState(() => m.r2 = v),
        ),
      ]),
    );
  }

  Widget _buildCal() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('استخدام الإنكودر (FG)'),
            subtitle: Text(_useEnc ? 'وضع الإنكودر الدقيق' : 'وضع الزمن (ms)'),
            value: _useEnc, onChanged: (v) => setState(() => _useEnc = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('معايرة الصدّادة تلقائياً عند التشغيل والإغلاق'),
            value: _autoHome, onChanged: (v) => setState(() => _autoHome = v),
          ),
          const SizedBox(height: 8),
          Row(children: [_numField('زمن الصدّادة (ms)', _stCtrl), const SizedBox(width: 8), _numField('الدقة (±نبضة)', _tolCtrl)]),
          const SizedBox(height: 10),
          Row(children: [_numField('هدف خزان 1 ($_h1Enc)', _h1TgtCtrl), const SizedBox(width: 8), _numField('هدف خزان 2 ($_h2Enc)', _h2TgtCtrl)]),
          const SizedBox(height: 10),
          Row(children: [
            _btn('فتح 1', const Color(0xFFF59E0B), () => _pub('cmd', 'jog:1:open'), fg: Colors.black),
            const SizedBox(width: 6),
            _btn('إغلاق 1', const Color(0xFFF59E0B), () => _pub('cmd', 'jog:1:close'), fg: Colors.black),
            const SizedBox(width: 6),
            _btn('قف', const Color(0xFFEF4444), () => _pub('cmd', 'stop')),
            const SizedBox(width: 6),
            _btn('اعتماد 1', const Color(0xFF10B981), () => _pub('cmd', 'cal:1:setopen', 'تم اعتماد فتح 1'), fg: Colors.black),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            _btn('فتح 2', const Color(0xFFF59E0B), () => _pub('cmd', 'jog:2:open'), fg: Colors.black),
            const SizedBox(width: 6),
            _btn('إغلاق 2', const Color(0xFFF59E0B), () => _pub('cmd', 'jog:2:close'), fg: Colors.black),
            const SizedBox(width: 6),
            _btn('قف', const Color(0xFFEF4444), () => _pub('cmd', 'stop')),
            const SizedBox(width: 6),
            _btn('اعتماد 2', const Color(0xFF10B981), () => _pub('cmd', 'cal:2:setopen', 'تم اعتماد فتح 2'), fg: Colors.black),
          ]),
          const SizedBox(height: 12),
          Row(children: [_numField('زمن فتح 1 (ms)', _o1mCtrl), const SizedBox(width: 8), _numField('زمن إغلاق 1 (ms)', _c1mCtrl)]),
          const SizedBox(height: 8),
          Row(children: [_numField('زمن فتح 2 (ms)', _o2mCtrl), const SizedBox(width: 8), _numField('زمن إغلاق 2 (ms)', _c2mCtrl)]),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF10B981), foregroundColor: const Color(0xFF042F2E), padding: const EdgeInsets.all(13)),
              onPressed: _saveCal,
              child: const Text('حفظ المعايرة وإرسالها للجهاز', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          )
        ]),
      ),
    );
  }

  Widget _buildMotor() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(children: [
          Text('سرعة محرك خزان 1: ${_spd1.round()}%', style: const TextStyle(fontWeight: FontWeight.bold)),
          Slider(value: _spd1, min: 30, max: 100, divisions: 70, onChanged: (v) => setState(() => _spd1 = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('عكس PWM (خزان 1)'), value: _h1PwmInv, onChanged: (v) => setState(() => _h1PwmInv = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('عكس اتجاه الفتح/الإغلاق (خزان 1)'), value: _h1DirInv, onChanged: (v) => setState(() => _h1DirInv = v)),
          const Divider(),
          Text('سرعة محرك خزان 2: ${_spd2.round()}%', style: const TextStyle(fontWeight: FontWeight.bold)),
          Slider(value: _spd2, min: 30, max: 100, divisions: 70, onChanged: (v) => setState(() => _spd2 = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('عكس PWM (خزان 2)'), value: _h2PwmInv, onChanged: (v) => setState(() => _h2PwmInv = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('عكس اتجاه الفتح/الإغلاق (خزان 2)'), value: _h2DirInv, onChanged: (v) => setState(() => _h2DirInv = v)),
          const Divider(),
          Row(children: [_numField('مهلة الأمان (ث)', _toCtrl), const SizedBox(width: 8), _numField('توقف العكس (ms)', _dtCtrl)]),
          SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('تفعيل حساس الإغلاق (GPIO 33)'), value: _useLim, onChanged: (v) => setState(() => _useLim = v)),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF10B981), foregroundColor: const Color(0xFF042F2E), padding: const EdgeInsets.all(13)),
              onPressed: _saveMotor,
              child: const Text('حفظ إعدادات المحركات', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          )
        ]),
      ),
    );
  }

  Widget _buildConn() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(children: [
          const Align(alignment: Alignment.centerRight, child: Text('اتصال Mosquitto المباشر (TCP / TLS)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold))),
          const SizedBox(height: 12),
          TextField(controller: _hostCtrl, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'عنوان الخادم (Host)', filled: true, fillColor: Color(0xFF0F172A), border: OutlineInputBorder())),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: TextField(controller: _portCtrl, keyboardType: TextInputType.number, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'المنفذ (1883 / 8883)', filled: true, fillColor: Color(0xFF0F172A), border: OutlineInputBorder()))),
            const SizedBox(width: 10),
            Column(children: [
              const Text('تشفير TLS', style: TextStyle(fontSize: 12)),
              Switch(value: _useTls, onChanged: (v) => setState(() {
                _useTls = v;
                _portCtrl.text = v ? '8883' : '1883';
              })),
            ]),
          ]),
          const SizedBox(height: 10),
          TextField(controller: _userCtrl, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'اسم المستخدم (Username)', filled: true, fillColor: Color(0xFF0F172A), border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: _passCtrl, obscureText: true, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'كلمة المرور (Password)', filled: true, fillColor: Color(0xFF0F172A), border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: _pfxCtrl, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'بادئة المواضيع (Topic Prefix)', filled: true, fillColor: Color(0xFF0F172A), border: OutlineInputBorder())),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              icon: const Icon(Icons.link),
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF10B981), foregroundColor: const Color(0xFF042F2E), padding: const EdgeInsets.all(14)),
              onPressed: _saveAndConnect,
              label: const Text('حفظ والاتصال بـ Mosquitto', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            ),
          )
        ]),
      ),
    );
  }
}
