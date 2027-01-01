import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'eski.dart' show CycleStore, RoleScreen, HomeScreen;

class Me extends ChangeNotifier {
  String name = '', theme = 'mor';
  String? photo;
  DateTime? birth;
  bool tutorialDone = false;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    name = p.getString('me_name') ?? '';
    theme = p.getString('me_theme') ?? 'mor';
    photo = p.getString('me_photo');
    birth = DateTime.tryParse(p.getString('me_birth') ?? '');
    tutorialDone = p.getBool('me_tutorial') ?? false;
  }

  Future<void> save() async {
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString('me_name', name);
    await p.setString('me_theme', theme);
    await p.setBool('me_tutorial', tutorialDone);
    if (photo != null) await p.setString('me_photo', photo!);
    if (birth != null) {
      await p.setString('me_birth', birth!.toIso8601String());
    } else {
      await p.remove('me_birth');
    }
  }

  bool get isBirthday =>
      birth?.month == DateTime.now().month && birth?.day == DateTime.now().day;
}

final me = Me();

// Tema: tüm ekranın rengini döndürür. "counter" profil resmini doğal tutar.
ColorFilter themeFilter({bool counter = false}) {
  final dark = me.theme == 'koyu';
  var deg = {'pembe': 30.0, 'mavi': -85.0, 'koyu': 180.0}[me.theme] ?? 0.0;
  if (counter && !dark) deg = -deg;
  final c = cos(deg * pi / 180), s = sin(deg * pi / 180);
  final k = dark ? -1.0 : 1.0, o = dark ? 255.0 : 0.0;
  return ColorFilter.matrix([
    k * (.213 + c * .787 - s * .213), k * (.715 - c * .715 - s * .715), k * (.072 - c * .072 + s * .928), 0, o,
    k * (.213 - c * .213 + s * .143), k * (.715 + c * .285 + s * .140), k * (.072 - c * .072 - s * .283), 0, o,
    k * (.213 - c * .213 - s * .787), k * (.715 - c * .715 + s * .715), k * (.072 + c * .928 + s * .072), 0, o,
    0, 0, 0, 1, 0,
  ]);
}

Widget avatar(double r) => ColorFiltered(
      colorFilter: themeFilter(counter: true),
      child: CircleAvatar(
        radius: r,
        backgroundImage: me.photo == null ? null : MemoryImage(base64Decode(me.photo!)),
        child: me.photo == null ? Icon(Icons.person, size: r) : null,
      ),
    );

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Intl.defaultLocale = 'tr_TR';
  final store = CycleStore();
  await store.load();
  await me.load();
  runApp(AnimatedBuilder(
    animation: Listenable.merge([store, me]),
    builder: (_, __) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Lunara',
      locale: const Locale('tr', 'TR'),
      supportedLocales: const [Locale('tr', 'TR')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFFD77BCF),
        scaffoldBackgroundColor: const Color(0xFFFFF8FC),
      ),
      builder: (_, child) => ColorFiltered(colorFilter: themeFilter(), child: child),
      home: store.role == null
          ? RoleScreen(store: store)
          : me.name.isEmpty
              ? const ProfileScreen(first: true)
              : !me.tutorialDone
                  ? const Tutorial()
                  : Shell(store: store),
    ),
  ));
}

class ProfileScreen extends StatefulWidget {
  final bool first;
  const ProfileScreen({super.key, this.first = false});
  @override
  State<ProfileScreen> createState() => _ProfileState();
}

class _ProfileState extends State<ProfileScreen> {
  late final name = TextEditingController(text: me.name);

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> pickPhoto() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 400, imageQuality: 80);
    if (x == null) return;
    final bytes = await x.readAsBytes();
    if (!mounted) return;
    setState(() => me.photo = base64Encode(bytes));
  }

  Future<void> pickBirth() async {
    final d = await showDatePicker(
        context: context, initialDate: me.birth ?? DateTime(2000),
        firstDate: DateTime(1930), lastDate: DateTime.now());
    if (d != null && mounted) setState(() => me.birth = d);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.first ? 'Seni tanıyalım' : 'Profilim')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          Center(child: GestureDetector(onTap: pickPhoto, child: avatar(52))),
          TextButton(onPressed: pickPhoto, child: const Text('Profil resmi seç')),
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Adın')),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Doğum tarihi (isteğe bağlı)'),
            subtitle: Text(me.birth == null ? 'Seçilmedi' : DateFormat('d MMMM yyyy', 'tr_TR').format(me.birth!)),
            trailing: me.birth == null
                ? const Icon(Icons.cake_outlined)
                : IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => me.birth = null)),
            onTap: pickBirth,
          ),
          const Text('Tema'),
          Wrap(spacing: 8, children: [
            for (final t in ['mor', 'pembe', 'mavi', 'koyu'])
              ChoiceChip(
                label: Text('${t[0].toUpperCase()}${t.substring(1)}'),
                selected: me.theme == t,
                onSelected: (_) {
                  me.theme = t;
                  me.save();
                  setState(() {});
                },
              ),
          ]),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: () async {
              final n = name.text.trim();
              if (n.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Lütfen adını yaz.')));
                return;
              }
              me.name = n;
              final nav = Navigator.of(context);
              await me.save();
              if (!widget.first) nav.pop();
            },
            child: Text(widget.first ? 'Devam' : 'Kaydet'),
          ),
        ]),
      );
}

class Tutorial extends StatefulWidget {
  final bool replay;
  const Tutorial({super.key, this.replay = false});
  @override
  State<Tutorial> createState() => _TutorialState();
}

class _TutorialState extends State<Tutorial> {
  final pages = PageController();
  int i = 0;

  void finish() {
    me.tutorialDone = true;
    me.save();
    if (widget.replay) Navigator.pop(context);
  }

  @override
  void dispose() {
    pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final kadin = CycleRole.current == 'kadin';
    final steps = kadin
        ? [
            ('➕', 'Regl ekle', 'Alttaki + düğmesine bas, tarihleri seç ve kaydet.'),
            ('📅', 'Takvim', 'Geçmiş ve tahmini günlerini Takvim sekmesinde gör.'),
            ('📊', 'Raporlar', 'Kayıt ekledikçe tahminler gelişir.'),
            ('👤', 'Profil', 'Üstteki resmine basıp adını, resmini ve temanı değiştir.'),
          ]
        : [
            ('🤝', 'Partner', 'Partnerinin adını ana ekrana yaz.'),
            ('💡', 'Destek', 'Ona nasıl destek olabileceğine dair önerileri oku.'),
            ('👤', 'Profil', 'Üstteki resmine basıp adını, resmini ve temanı değiştir.'),
          ];
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          Align(alignment: Alignment.centerRight, child: TextButton(onPressed: finish, child: const Text('Atla'))),
          Expanded(
            child: PageView(
              controller: pages,
              onPageChanged: (v) => setState(() => i = v),
              children: [
                for (final s in steps)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Text(s.$1, style: const TextStyle(fontSize: 60)),
                      Text(s.$2, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 12),
                      Text(s.$3, textAlign: TextAlign.center),
                    ]),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: FilledButton(
              onPressed: () => i == steps.length - 1
                  ? finish()
                  : pages.nextPage(duration: const Duration(milliseconds: 250), curve: Curves.ease),
              child: Text(i == steps.length - 1 ? 'Başla' : 'İleri'),
            ),
          ),
        ]),
      ),
    );
  }
}

class CycleRole {
  static String current = 'kadin';
}

class Shell extends StatelessWidget {
  final CycleStore store;
  const Shell({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    CycleRole.current = store.role!;
    return Scaffold(
      body: Column(children: [
        SafeArea(
          bottom: false,
          child: ListTile(
            leading: avatar(20),
            title: Text(me.isBirthday ? '🎉 İyi ki doğdun ${me.name}! 🎂' : 'Merhaba, ${me.name}'),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ProfileScreen())),
            trailing: IconButton(
              icon: const Icon(Icons.help_outline),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const Tutorial(replay: true))),
            ),
          ),
        ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: store.role == 'erkek' ? PartnerHome(store: store) : HomeScreen(store: store),
          ),
        ),
      ]),
    );
  }
}

class PartnerHome extends StatelessWidget {
  final CycleStore store;
  const PartnerHome({super.key, required this.store});

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(20), children: [
        TextFormField(
          initialValue: store.partners.isEmpty ? '' : store.partners.first,
          decoration: const InputDecoration(labelText: 'Partnerinin adı', helperText: 'Yazıp klavyeden onayla'),
          onFieldSubmitted: (v) {
            store.partners.clear();
            if (v.trim().isNotEmpty) store.partners.add(v.trim());
            store.save();
          },
        ),
        const SizedBox(height: 16),
        for (final t in [
          ('💬', 'Neye ihtiyacı olduğunu sor.'),
          ('🍵', 'Sıcak bir içecek veya sıcak su torbası hazırla.'),
          ('🧹', 'Ev işlerinde yükünü hafiflet.'),
        ])
          Card(child: ListTile(leading: Text(t.$1, style: const TextStyle(fontSize: 24)), title: Text(t.$2))),
        const SizedBox(height: 12),
        const Text('Partnerinin döngü bilgileri henüz telefonlar arasında aktarılmıyor.'),
      ]);
}
