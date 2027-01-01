import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Intl.defaultLocale = 'tr_TR';
  final store = CycleStore();
  await store.load();
  runApp(LunaraApp(store: store));
}


class CycleEntry {
  final DateTime start;
  final DateTime? end;
  final int? flow; // 1 light, 2 medium, 3 heavy
  final String note;
  CycleEntry({required this.start, this.end, this.flow, this.note = ''});
  Map<String, dynamic> toJson() => {
    'start': start.toIso8601String(),
    'end': end?.toIso8601String(),
    'flow': flow,
    'note': note,
  };
  factory CycleEntry.fromJson(Map<String, dynamic> j) => CycleEntry(
    start: DateTime.parse(j['start']),
    end: j['end'] == null ? null : DateTime.parse(j['end']),
    flow: j['flow'],
    note: j['note'] ?? '',
  );
}

class Prediction {
  final DateTime nextStart;
  final int average;
  final int low;
  final int high;
  final int confidence;
  final String explanation;
  Prediction(this.nextStart, this.average, this.low, this.high,
      this.confidence, this.explanation);
}

class CycleStore extends ChangeNotifier {
  final List<CycleEntry> entries = [];
  bool remindersEnabled = false;
  String? role; // 'kadin' veya 'erkek'
  String? inviteCode;
  final List<String> partners = [];
  bool shareCycleWithPartner = false;
  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('lunara_cycles');
    if (raw != null) {
      try {
        entries.addAll((jsonDecode(raw) as List)
            .map((e) => CycleEntry.fromJson(e)));
      } catch (_) {}
    }
    remindersEnabled = p.getBool('lunara_reminders') ?? false;
    role = p.getString('lunara_role');
    inviteCode = p.getString('lunara_invite_code');
    partners.addAll(p.getStringList('lunara_partners') ?? <String>[]);
    shareCycleWithPartner = p.getBool('lunara_share_cycle') ?? false;
    entries.sort((a, b) => a.start.compareTo(b.start));
  }
  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('lunara_cycles',
        jsonEncode(entries.map((e) => e.toJson()).toList()));
    await p.setBool('lunara_reminders', remindersEnabled);
    if (role != null) await p.setString('lunara_role', role!);
    if (inviteCode != null) await p.setString('lunara_invite_code', inviteCode!);
    await p.setStringList('lunara_partners', partners);
    await p.setBool('lunara_share_cycle', shareCycleWithPartner);
    notifyListeners();
  }
  Future<void> add(DateTime start, DateTime? end, int flow, String note) async {
    entries.removeWhere((e) => sameDay(e.start, start));
    entries.add(CycleEntry(start: DateTime(start.year, start.month, start.day),
      end: end, flow: flow, note: note));
    entries.sort((a, b) => a.start.compareTo(b.start));
    await save();
  }
  Future<void> remove(CycleEntry e) async { entries.remove(e); await save(); }

  List<int> get lengths {
    final sorted = [...entries]..sort((a,b)=>a.start.compareTo(b.start));
    final out = <int>[];
    for (var i=1; i<sorted.length; i++) {
      final d = sorted[i].start.difference(sorted[i-1].start).inDays;
      if (d >= 15 && d <= 60) out.add(d);
    }
    return out;
  }

  Prediction? get prediction {
    if (entries.isEmpty) return null;
    final sorted = [...entries]..sort((a,b)=>a.start.compareTo(b.start));
    final lens = lengths;
    // Robust weighted estimate: recent intervals receive more weight; extreme
    // values are softened by a median-centered winsorization.
    int estimate;
    int confidence;
    int spread;
    if (lens.isEmpty) {
      estimate = 28; confidence = 20; spread = 7;
    } else {
      final sortedLens = [...lens]..sort();
      final median = sortedLens[sortedLens.length ~/ 2];
      final clipped = lens.map((v) => v.clamp(median-8, median+8)).toList();
      double weighted = 0, weights = 0;
      for (var i=0; i<clipped.length; i++) {
        final w = (i + 1).toDouble();
        weighted += clipped[i] * w; weights += w;
      }
      estimate = (weighted / weights).round().clamp(18, 45).toInt();
      final mean = lens.reduce((a,b)=>a+b) / lens.length;
      final variance = lens.map((x)=>(x-mean)*(x-mean)).reduce((a,b)=>a+b) / lens.length;
      spread = variance.sqrtRound().clamp(1, 10).toInt();
      confidence = (25 + lens.length * 9 - spread * 5).round().clamp(20, 92).toInt();
      if (lens.length >= 5 && spread <= 2) confidence = confidence.clamp(75, 96).toInt();
    }
    final next = sorted.last.start.add(Duration(days: estimate));
    final low = (estimate - spread).clamp(18, 45).toInt();
    final high = (estimate + spread).clamp(18, 45).toInt();
    final explanation = lens.length < 2
      ? 'Daha kişisel bir tahmin için en az 3 regl başlangıç tarihi kaydet.'
      : 'Son ${lens.length} döngünün uzunluğu ve son kayıtlara verilen ağırlık kullanıldı.';
    return Prediction(next, estimate, low, high, confidence, explanation);
  }
  bool isPeriodDay(DateTime day) {
    for (final e in entries) {
      final end = e.end ?? e.start.add(const Duration(days: 4));
      if (!day.isBefore(e.start) && !day.isAfter(end)) return true;
    }
    final p = prediction;
    if (p != null) {
      final d = day.difference(p.nextStart).inDays;
      return d >= 0 && d < 5;
    }
    return false;
  }
  bool isPredicted(DateTime day) {
    final p = prediction;
    if (p == null) return false;
    final d = day.difference(p.nextStart).inDays;
    return d >= 0 && d < 5;
  }
}

extension on double {
  int sqrtRound() {
    if (this <= 0) return 0;
    var x = this;
    var y = (x + 1) / 2;
    while ((y-x).abs() > 0.0001) { x = y; y = (x + this/x) / 2; }
    return x.round();
  }
}

bool sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;


class LunaraApp extends StatelessWidget {
  final CycleStore store;
  const LunaraApp({super.key, required this.store});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: store,
    builder: (_,__) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Lunara',
      locale: const Locale('tr', 'TR'),
      supportedLocales: const [Locale('tr', 'TR')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      theme: ThemeData(
        useMaterial3: true, scaffoldBackgroundColor: const Color(0xFFFFF8FC),
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFD77BCF),
          primary: const Color(0xFFD77BCF), surface: const Color(0xFFFFF8FC)),
        fontFamily: 'Roboto',
      ),
      home: store.role == null ? RoleScreen(store: store) : HomeScreen(store: store),
    ),
  );
}

const ink = Color(0xFF393044);
const plum = Color(0xFFC86BC8);
const lavender = Color(0xFFE9D8F8);
const pink = Color(0xFFFFE1EF);
const mint = Color(0xFFDDF5EE);
const muted = Color(0xFF93899A);
const white = Colors.white;

class RoleScreen extends StatelessWidget {
  final CycleStore store;
  const RoleScreen({super.key, required this.store});

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFFFFF8FC),
    body: SafeArea(child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(26), child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Text('🌙', style: TextStyle(fontSize: 54)),
        const SizedBox(height: 14),
        const Text('Lunara', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: ink)),
        const SizedBox(height: 8),
        const Text('Sana ve partnerine özel döngü takibi', textAlign: TextAlign.center, style: TextStyle(color: muted, fontSize: 14)),
        const SizedBox(height: 34),
        const Text('Nasıl bir hesap oluşturmak istersin?', textAlign: TextAlign.center, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: ink)),
        const SizedBox(height: 20),
        _roleCard(context, 'Kadın hesabı', 'Regl takvimini yönet, istersen partnerinle paylaş.', Icons.favorite_rounded, 'kadin'),
        const SizedBox(height: 12),
        _roleCard(context, 'Erkek hesabı', 'Partnerinin seninle paylaştığı döngü bilgilerini takip et.', Icons.people_alt_rounded, 'erkek'),
        const SizedBox(height: 20),
        const Text('Paylaşım her zaman kullanıcının iznine bağlıdır. Sağlık bilgileri özeldir.', textAlign: TextAlign.center, style: TextStyle(color: muted, fontSize: 11, height: 1.5)),
      ],
    )))),
  );

  Widget _roleCard(BuildContext context, String title, String subtitle, IconData icon, String value) => SizedBox(width: double.infinity, child: Card(
    color: Colors.white, elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: const BorderSide(color: lavender)),
    child: InkWell(borderRadius: BorderRadius.circular(18), onTap: () async { store.role = value; await store.save(); }, child: Padding(padding: const EdgeInsets.all(18), child: Row(children: [
      CircleAvatar(backgroundColor: pink, child: Icon(icon, color: plum)), const SizedBox(width: 14), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(color: ink, fontWeight: FontWeight.w700, fontSize: 15)), const SizedBox(height: 4), Text(subtitle, style: const TextStyle(color: muted, fontSize: 11))])), const Icon(Icons.chevron_right, color: muted)
    ])))));
}

class HomeScreen extends StatefulWidget {
  final CycleStore store;
  const HomeScreen({super.key, required this.store});
  @override State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int tab = 0;
  DateTime month = DateTime(DateTime.now().year, DateTime.now().month);
  int flow = 2;
  String mood = 'Dalgın';
  final Set<String> symptoms = {'Cramp'};
  final TextEditingController symptomNote = TextEditingController();

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFFFFF8FC),
    body: SafeArea(child: IndexedStack(index: tab, children: [
      cyclePage(), calendarPage(), reportsPage(), symptomsPage()
    ])),
    bottomNavigationBar: bottomBar(),
  );

  Widget bottomBar() => Container(
    decoration: BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(
      color: const Color(0xFF76517C).withOpacity(.08), blurRadius: 16, offset: const Offset(0,-4))]),
    child: SafeArea(top: false, child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 5, 12, 5),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
        navItem(Icons.favorite_outline_rounded, 'Döngü', 0),
        navItem(Icons.calendar_month_outlined, 'Takvim', 1),
        GestureDetector(onTap: addPeriod, child: Container(width: 48, height: 48,
          decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(
            colors: [Color(0xFFE7A0DF), Color(0xFFBBA0F1)])),
          child: const Icon(Icons.add, color: Colors.white, size: 28))),
        navItem(Icons.auto_graph_rounded, 'Raporlar', 2),
        navItem(Icons.menu_book_outlined, 'Rehber', 3),
      ]),
    )),
  );

  Widget navItem(IconData icon, String label, int index) => InkWell(
    onTap: () => setState(() => tab = index),
    child: Padding(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 20, color: tab == index ? const Color(0xFFC66CC7) : const Color(0xFFAAA1B0)),
        const SizedBox(height: 3),
        Text(label, style: TextStyle(fontSize: 9, color: tab == index ? const Color(0xFFC66CC7) : const Color(0xFF958C9B), fontWeight: tab == index ? FontWeight.w700 : FontWeight.w400)),
      ])),
  );

  Widget header(String title, {String? subtitle, bool back = false}) => Row(children: [
    if (back) IconButton(onPressed: () => setState(() => tab = 0), icon: const Icon(Icons.arrow_back_ios_new, size: 17, color: Color(0xFF5D5264))),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (subtitle != null) Text(subtitle, style: const TextStyle(color: Color(0xFF968A9B), fontSize: 10)),
      Text(title, style: const TextStyle(color: Color(0xFF393044), fontSize: 19, fontWeight: FontWeight.w700)),
    ])),
    IconButton(onPressed: partnerSheet, icon: const Icon(Icons.people_outline, color: Color(0xFF6D6174)), tooltip: 'Partnerlerim'),
    IconButton(onPressed: () => showAboutDialog(context: context, applicationName: 'Lunara', children: const [Text('Bu önizleme sürümünde bilgiler cihazında saklanır. Gerçek partner bağlantısı için bulut hesabı kurulmalıdır. Lunara tıbbi tanı aracı değildir.')]), icon: const Icon(Icons.info_outline, color: Color(0xFF6D6174))),
  ]);

  Widget cyclePage() {
    final p = widget.store.prediction;
    final last = widget.store.entries.isEmpty ? null : widget.store.entries.last;
    final cycleDay = last == null ? 5 : DateTime.now().difference(last.start).inDays + 1;
    return ListView(padding: const EdgeInsets.fromLTRB(18, 14, 18, 22), children: [
      header('Lunara', subtitle: 'Merhaba, hoş geldin'),
      const SizedBox(height: 13),
      Container(padding: const EdgeInsets.fromLTRB(17, 16, 17, 15), decoration: BoxDecoration(
        color: Colors.white, borderRadius: BorderRadius.circular(22),
        boxShadow: [BoxShadow(color: const Color(0xFFD6B8D8).withOpacity(.16), blurRadius: 15, offset: const Offset(0,5))]),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [const Text('🌷', style: TextStyle(fontSize: 17)), const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(last == null ? 'Döngün' : 'Reglinin $cycleDay. günü', style: const TextStyle(color: Color(0xFF393044), fontSize: 14, fontWeight: FontWeight.w700)),
              Text(last == null ? 'Regl tarihini ekle' : DateFormat('d MMM', 'tr_TR').format(last.start), style: const TextStyle(color: Color(0xFF9B91A0), fontSize: 10)),
            ]), const Spacer(), pill(last == null ? 'BAŞLA' : 'TAKİPTE', const Color(0xFF393044), Colors.white)]),
          const SizedBox(height: 13),
          SizedBox(height: 112, child: Row(crossAxisAlignment: CrossAxisAlignment.end, mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: List.generate(7, (i) {
              final heights = [27.0, 40.0, 34.0, 48.0, 55.0, 63.0, 84.0];
              final labels = ['Tem','Ağu','Eyl','Eki','Kas','Ara','Oca'];
              return Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                Text(i == 6 ? '5 gün' : '${i+2} gün', style: const TextStyle(fontSize: 8, color: Color(0xFF8E8494))),
                const SizedBox(height: 3),
                Container(width: 20, height: heights[i], decoration: BoxDecoration(
                  color: i == 6 ? const Color(0xFFD879D7) : const Color(0xFFF0E5F5),
                  borderRadius: BorderRadius.circular(10))),
                const SizedBox(height: 5), Text(labels[i], style: const TextStyle(fontSize: 8, color: Color(0xFF9B91A0))),
              ]);
            }))),
          const SizedBox(height: 12),
          InkWell(onTap: addPeriod, child: Container(width: double.infinity, padding: const EdgeInsets.symmetric(vertical: 11),
            decoration: BoxDecoration(border: Border.all(color: const Color(0xFFF0E7F1)), borderRadius: BorderRadius.circular(12)),
            child: const Center(child: Text('Regl kaydını düzenle  ✎', style: TextStyle(color: Color(0xFF6D6174), fontSize: 11, fontWeight: FontWeight.w600))))),
          if (p != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Sonraki regl tahmini: ${DateFormat('d MMMM', 'tr_TR').format(p.nextStart)}  •  ${p.confidence}% tahmin güveni', style: const TextStyle(color: Color(0xFF9B91A0), fontSize: 9))),
        ])),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(child: featureTile('🌺', 'Döngü', last == null ? 'Döngünü ekle' : 'Sonraki: ${p == null ? '—' : DateFormat('d MMM', 'tr_TR').format(p.nextStart)}', const Color(0xFFDDF5EE), () => setState(() => tab = 1))),
        const SizedBox(width: 10),
        Expanded(child: featureTile('🔮', 'Günü kaydet', 'Nasıl hissettiğini kaydet', const Color(0xFFEEDBFA), () => setState(() => tab = 3))),
      ]),
      const SizedBox(height: 14),
      const Text('Döngün', style: TextStyle(color: Color(0xFF393044), fontSize: 15, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      calendarMonth(month, compact: true),
    ]);
  }

  Widget pill(String text, Color bg, Color fg) => Container(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5), decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)), child: Text(text, style: TextStyle(color: fg, fontSize: 9, fontWeight: FontWeight.w700)));
  Widget featureTile(String emoji, String title, String sub, Color color, VoidCallback tap) => InkWell(onTap: tap, child: Container(height: 108, padding: const EdgeInsets.all(13), decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(19)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(emoji, style: const TextStyle(fontSize: 16)), const SizedBox(height: 4), Text(title, style: const TextStyle(color: Color(0xFF393044), fontWeight: FontWeight.w700, fontSize: 13)), const SizedBox(height: 3), Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFF766C7C), fontSize: 9))])));

  Widget calendarPage() => ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 20), children: [
    header('Takvim', subtitle: 'Döngü takvimin', back: true), const SizedBox(height: 9),
    calendarMonth(month, compact: false), const SizedBox(height: 10),
    calendarMonth(DateTime(month.year, month.month + 1), compact: false),
    const SizedBox(height: 10),
    Row(children: [legend(const Color(0xFFEAA6D7), 'Regl'), legend(const Color(0xFFEADCF7), 'Tahmini'), legend(const Color(0xFFDDF5EE), 'Bugün')]),
    const SizedBox(height: 12),
    OutlinedButton(onPressed: addPeriod, child: const Text('Tarihleri düzenle')),
  ]);

  Widget calendarMonth(DateTime m, {required bool compact}) {
    final first = DateTime(m.year, m.month, 1);
    final count = DateTime(m.year, m.month + 1, 0).day;
    final offset = (first.weekday + 6) % 7;
    return Container(padding: EdgeInsets.all(compact ? 11 : 14), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(19), boxShadow: [BoxShadow(color: const Color(0xFFD6B8D8).withOpacity(.10), blurRadius: 10)]), child: Column(children: [
      Row(children: [
        if (!compact) IconButton(onPressed: () => setState(() => month = DateTime(month.year, month.month - 1)), icon: const Icon(Icons.chevron_left, size: 18)),
        Expanded(child: Text(DateFormat('MMMM', 'tr_TR').format(m), textAlign: compact ? TextAlign.left : TextAlign.center, style: const TextStyle(color: Color(0xFF393044), fontSize: 12, fontWeight: FontWeight.w700))),
        Text('${m.year}', style: const TextStyle(color: Color(0xFF9B91A0), fontSize: 9)),
        if (!compact) IconButton(onPressed: () => setState(() => month = DateTime(month.year, month.month + 1)), icon: const Icon(Icons.chevron_right, size: 18)),
      ]),
      Row(children: ['PZT','SAL','ÇAR','PER','CUM','CMT','PAZ'].map((d) => Expanded(child: Center(child: Text(d, style: const TextStyle(color: Color(0xFF9B91A0), fontSize: 7, fontWeight: FontWeight.w600))))).toList()),
      const SizedBox(height: 6),
      GridView.builder(shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), itemCount: offset + count, gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 7, mainAxisSpacing: 3, crossAxisSpacing: 3), itemBuilder: (_, i) {
        if (i < offset) return const SizedBox();
        final d = DateTime(m.year, m.month, i - offset + 1);
        final actual = widget.store.entries.any((e) { final end = e.end ?? e.start.add(const Duration(days: 4)); return !d.isBefore(e.start) && !d.isAfter(end); });
        final predicted = widget.store.isPredicted(d) && !actual;
        final today = sameDay(d, DateTime.now());
        return Container(decoration: BoxDecoration(color: actual ? const Color(0xFFECA8D7) : predicted ? const Color(0xFFEADCF7) : today ? const Color(0xFFDDF5EE) : Colors.transparent, shape: BoxShape.circle), child: Center(child: Text('${d.day}', style: TextStyle(color: actual || predicted ? const Color(0xFF71466F) : const Color(0xFF51485A), fontSize: compact ? 9 : 10, fontWeight: actual || predicted || today ? FontWeight.w700 : FontWeight.w400))));
      }),
    ]));
  }

  Widget legend(Color c, String t) => Padding(padding: const EdgeInsets.only(right: 12), child: Row(mainAxisSize: MainAxisSize.min, children: [Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)), const SizedBox(width: 4), Text(t, style: const TextStyle(color: Color(0xFF93899A), fontSize: 9))]));

  Widget symptomsPage() => ListView(padding: const EdgeInsets.fromLTRB(18, 16, 18, 20), children: [
    header('Belirtiler', subtitle: 'Bedenini ve ruh hâlini takip et', back: true), const SizedBox(height: 12),
    symptomPanel('Kanama yoğunluğu', ['Hafif','Orta','Yoğun'], flow, (i) => setState(() => flow = i + 1), ['water_drop_outlined','water_drop','water_drop']),
    symptomPanel('Ruh hâli', ['Sakin','Mutlu','Endişeli','Dalgın','Kafası karışık','Üzgün','Öfkeli','Uykulu'], -1, (_) {}, null, selected: mood, onSelect: (s) => setState(() => mood = s)),
    Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Belirtiler', style: TextStyle(color: Color(0xFF393044), fontWeight: FontWeight.w700, fontSize: 12)), const SizedBox(height: 10),
      Wrap(
  spacing: 7,
  runSpacing: 8,
  children: [
    'Her şey yolunda',
    'Kramp',
    'Baş ağrısı',
    'Şişkinlik',
    'Yorgunluk',
    'Akne',
  ].map((s) {
    return ChoiceChip(
      label: Text(
        s,
        style: const TextStyle(fontSize: 9),
      ),
      selected: symptoms.contains(s),
      selectedColor: const Color(0xFFE9D8F8),
      backgroundColor: const Color(0xFFFFF9FC),
      onSelected: (v) {
        setState(() {
          if (v) {
            symptoms.add(s);
          } else {
            symptoms.remove(s);
          }
        });
      },
    );
  }).toList(),
),
      const SizedBox(height: 14),
      Center(child: SizedBox(width: 170, height: 170, child: Stack(alignment: Alignment.center, children: [
        Container(width: 145, height: 145, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: const Color(0xFFF0E6F2), width: 15))),
        Container(width: 115, height: 115, decoration: BoxDecoration(shape: BoxShape.circle, color: const Color(0xFFFFF7FC), border: Border.all(color: const Color(0xFFE8D9F1), width: 1))),
        const Column(mainAxisSize: MainAxisSize.min, children: [Text('7', style: TextStyle(color: Color(0xFF393044), fontSize: 28, fontWeight: FontWeight.w800)), Text('Bugün', style: TextStyle(color: Color(0xFF93899A), fontSize: 10))]),
        const Positioned(top: 2, child: Icon(Icons.arrow_drop_down, color: Color(0xFFD77BCF), size: 38)),
      ]))),
      Center(child: TextButton.icon(onPressed: () => setState(() => tab = 0), icon: const Icon(Icons.check_circle_outline, size: 15), label: const Text('Günü kaydet', style: TextStyle(fontSize: 10))))
    ])),
  ]);

  Widget symptomPanel(String title, List<String> options, int selectedIndex, ValueChanged<int> onIndex, List<String>? icons, {String? selected, ValueChanged<String>? onSelect}) => Container(margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(color: Color(0xFF393044), fontWeight: FontWeight.w700, fontSize: 12)), const SizedBox(height: 10), Wrap(spacing: 7, runSpacing: 8, children: options.asMap().entries.map((e) { final isOn = selected != null ? selected == e.value : selectedIndex == e.key + 1; return ChoiceChip(label: Text(e.value, style: const TextStyle(fontSize: 9)), selected: isOn, selectedColor: const Color(0xFFDDF5EE), backgroundColor: const Color(0xFFFFF8FC), onSelected: (_) { if (onSelect != null) onSelect(e.value); else onIndex(e.key + 1); }); }).toList())]));

  Widget reportsPage() { final lens = widget.store.lengths; final p = widget.store.prediction; return ListView(padding: const EdgeInsets.fromLTRB(18,16,18,20), children: [header('Raporlar', subtitle: 'Döngü istatistiklerin', back: true), const SizedBox(height: 15), reportCard('Ortalama döngü', lens.isEmpty ? '—' : '${lens.reduce((a,b)=>a+b) ~/ lens.length} gün', Icons.sync, const Color(0xFFDDF5EE)), reportCard('Döngü geçmişi', '${lens.length} döngü', Icons.auto_graph, const Color(0xFFEADCF7)), reportCard('Sonraki regl', p == null ? 'Yeterli veri yok' : DateFormat('d MMM yyyy','tr_TR').format(p.nextStart), Icons.water_drop_outlined, const Color(0xFFFFE1EF)), const SizedBox(height: 12), const Text('Daha fazla regl başlangıç tarihi kaydettikçe tahminler gelişir. Tahminler kesin değildir ve tıbbi öneri yerine geçmez.', style: TextStyle(color: Color(0xFF93899A), fontSize: 11, height: 1.5))]); }
  Widget reportCard(String title, String value, IconData icon, Color color) => Container(margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(15), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(17)), child: Row(children: [CircleAvatar(backgroundColor: color, child: Icon(icon, color: const Color(0xFFC66CC7))), const SizedBox(width: 12), Expanded(child: Text(title, style: const TextStyle(color: Color(0xFF93899A), fontSize: 11))), Text(value, style: const TextStyle(color: Color(0xFF393044), fontWeight: FontWeight.w700, fontSize: 13))]));

  Future<void> partnerSheet() async {
    final nameController = TextEditingController();
    widget.store.inviteCode ??= List.generate(8, (_) => 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'[Random().nextInt(32)]).join();
    await widget.store.save();
    if (!mounted) return;
    await showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: const Color(0xFFFFF8FC), shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))), builder: (ctx) => StatefulBuilder(builder: (ctx, setModal) => Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Partnerlerim', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: ink)),
        const SizedBox(height: 6),
        Text(widget.store.role == 'kadin' ? 'Döngü bilgilerini yalnızca izin verdiğin kişilerle paylaş.' : 'Partnerinin paylaştığı bilgileri burada takip edebilirsin.', style: const TextStyle(color: muted, fontSize: 12)),
        const SizedBox(height: 16),
        Container(width: double.infinity, padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Davet kodun', style: TextStyle(color: muted, fontSize: 11)),
          const SizedBox(height: 5),
          Row(children: [Expanded(child: SelectableText(widget.store.inviteCode!, style: const TextStyle(color: ink, fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: 3))), IconButton(onPressed: () { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Davet kodunu kopyalamak için kodu seçip kopyalayabilirsin.'))); }, icon: const Icon(Icons.copy, color: plum))]),
          const Text('Bu örnek sürümde kod cihazlar arasında henüz eşleştirme yapmaz.', style: TextStyle(color: muted, fontSize: 10)),
        ])),
        const SizedBox(height: 14),
        Text(widget.store.role == 'kadin' ? 'Partner ekle' : 'Partner bağlantısı ekle', style: const TextStyle(color: ink, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        TextField(controller: nameController, decoration: InputDecoration(hintText: 'Partner adı', filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none))),
        const SizedBox(height: 8),
        SwitchListTile(contentPadding: EdgeInsets.zero, activeColor: plum, title: const Text('Döngü bilgilerimi partnerimle paylaş', style: TextStyle(color: ink, fontSize: 12)), subtitle: const Text('İstediğin zaman kapatabilirsin.', style: TextStyle(color: muted, fontSize: 10)), value: widget.store.shareCycleWithPartner, onChanged: (v) async { widget.store.shareCycleWithPartner = v; await widget.store.save(); setModal(() {}); }),
        SizedBox(width: double.infinity, child: FilledButton(onPressed: () async { final n = nameController.text.trim(); if (n.isEmpty) return; widget.store.partners.add(n); await widget.store.save(); nameController.clear(); setModal(() {}); }, child: const Text('Partneri listeye ekle'))),
        if (widget.store.partners.isNotEmpty) ...[
          const SizedBox(height: 12), const Text('Bağlantı listesi', style: TextStyle(color: ink, fontWeight: FontWeight.w700)),
          ...widget.store.partners.asMap().entries.map((e) => ListTile(contentPadding: EdgeInsets.zero, leading: const CircleAvatar(backgroundColor: pink, child: Icon(Icons.person, color: plum)), title: Text(e.value), trailing: IconButton(icon: const Icon(Icons.delete_outline, color: muted), onPressed: () async { widget.store.partners.removeAt(e.key); await widget.store.save(); setModal(() {}); }))),
        ],
        if (widget.store.partners.length > 1) Container(width: double.infinity, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFFFFF0D9), borderRadius: BorderRadius.circular(12)), child: const Text('Bilgilendirme: Bu hesapta birden fazla partner kaydı bulunuyor. Bağlantıların karşılıklı rıza ile yapıldığından emin olun. Bu durum tek başına sadakatsizlik kanıtı değildir.', style: TextStyle(color: Color(0xFF76552B), fontSize: 11))),
      ])),
    )));
    nameController.dispose();
  }

  Future<void> addPeriod() async {
    DateTime start = DateTime.now(), end = DateTime.now().add(const Duration(days: 4)); int selectedFlow = 2; bool hasEnd = true; final note = TextEditingController();
    await showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: const Color(0xFFFFF8FC), shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(25))), builder: (ctx) => StatefulBuilder(builder: (ctx, setModal) => Padding(padding: EdgeInsets.fromLTRB(20,20,20,MediaQuery.of(ctx).viewInsets.bottom+20), child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Regl kaydını düzenle', style: TextStyle(color: Color(0xFF393044), fontSize: 21, fontWeight: FontWeight.w800)), const SizedBox(height: 14),
      ListTile(contentPadding: EdgeInsets.zero, title: const Text('Başlangıç tarihi'), subtitle: Text(DateFormat('d MMMM yyyy','tr_TR').format(start)), trailing: const Icon(Icons.calendar_today_outlined), onTap: () async { final d = await showDatePicker(context: ctx, initialDate: start, firstDate: DateTime(2000), lastDate: DateTime.now().add(const Duration(days:365)), locale: const Locale('tr','TR')); if (d != null) setModal(() => start = d); }),
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Bitiş tarihi ekle'), value: hasEnd, onChanged: (v) => setModal(() => hasEnd = v)),
      if (hasEnd) ListTile(contentPadding: EdgeInsets.zero, title: const Text('Bitiş tarihi'), subtitle: Text(DateFormat('d MMMM yyyy','tr_TR').format(end.isBefore(start) ? start : end)), trailing: const Icon(Icons.calendar_today_outlined), onTap: () async { final d = await showDatePicker(context: ctx, initialDate: end.isBefore(start) ? start : end, firstDate: start, lastDate: start.add(const Duration(days:15)), locale: const Locale('tr','TR')); if (d != null) setModal(() => end = d); }),
      const Text('Kanama yoğunluğu', style: TextStyle(color: Color(0xFF93899A), fontWeight: FontWeight.w600)), const SizedBox(height: 8), SegmentedButton<int>(segments: const [ButtonSegment(value:1,label:Text('Hafif')),ButtonSegment(value:2,label:Text('Orta')),ButtonSegment(value:3,label:Text('Yoğun'))], selected: {selectedFlow}, onSelectionChanged: (v) => setModal(() => selectedFlow = v.first)),
      const SizedBox(height: 12), TextField(controller: note, decoration: InputDecoration(hintText: 'Not (isteğe bağlı)', filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(13), borderSide: BorderSide.none))), const SizedBox(height: 15),
      SizedBox(width: double.infinity, child: FilledButton(style: FilledButton.styleFrom(backgroundColor: const Color(0xFFC66CC7)), onPressed: () async { if (hasEnd && end.isBefore(start)) end = start; await widget.store.add(start, hasEnd ? end : null, selectedFlow, note.text.trim()); if (ctx.mounted) Navigator.pop(ctx); }, child: const Text('Regl kaydını kaydet')))
    ])))));
  }
}
