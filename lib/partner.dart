import 'dart:convert';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'eski.dart' show CycleStore;
import 'main.dart' show me;

final sync = Sync();
final _notes = FlutterLocalNotificationsPlugin();
const _details = NotificationDetails(android: AndroidNotificationDetails('lunara', 'Lunara', importance: Importance.high, priority: Priority.high));

int? daysLeft(DateTime? d) {
  if (d == null) return null;
  final n = DateTime.now();
  return DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(n.year, n.month, n.day)).inDays;
}

String leftText(int d) => d > 0 ? '$d gün kaldı' : d == 0 ? 'bugün bekleniyor' : '${-d} gün gecikti';

// Reglden 1 gün önce saat 09:00
Future<void> _remind(int id, DateTime? next, String body) async {
  await _notes.cancel(id);
  if (next == null) return;
  final at = DateTime(next.year, next.month, next.day - 1, 9);
  if (!at.isAfter(DateTime.now())) return;
  await _notes.zonedSchedule(id, 'Lunara', body, tz.TZDateTime.from(at, tz.UTC), _details,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
}

class Sync extends ChangeNotifier {
  late final FirebaseFirestore db;
  late String uid;
  late CycleStore store;
  String code = '';
  String? error;
  bool needLogin = false;
  final Map<String, Map<String, dynamic>> partners = {};
  final Map<String, dynamic> _subs = {};

  DocumentReference<Map<String, dynamic>> user(String id) => db.collection('users').doc(id);
  String linkId(String other) => ([uid, other]..sort()).join('_');

  Future<void> start(CycleStore s) async {
    store = s;
    try {
      await _notes.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
      await _notes.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      db = FirebaseFirestore.instance;
      needLogin = FirebaseAuth.instance.currentUser == null;
      if (!needLogin) await _connect();
    } catch (e) {
      error = 'Bağlantı kurulamadı: $e';
    }
    notifyListeners();
  }

  // Google hesabındaki adı döndürür; vazgeçilirse null
  Future<String?> login() async {
    final g = await GoogleSignIn().signIn();
    if (g == null) return null;
    final a = await g.authentication;
    await FirebaseAuth.instance.signInWithCredential(GoogleAuthProvider.credential(accessToken: a.accessToken, idToken: a.idToken));
    needLogin = false;
    await _connect();
    notifyListeners();
    return g.displayName;
  }

  Future<void> _connect() async {
      uid = FirebaseAuth.instance.currentUser!.uid;
      final doc = await user(uid).get();
      code = doc.data()?['code'] ?? '';
      if (code.isEmpty) {
        const abc = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
        final r = Random.secure();
        code = List.generate(8, (_) => abc[r.nextInt(abc.length)]).join();
        await db.collection('codes').doc(code).set({'uid': uid});
        await user(uid).set({'code': code, 'partners': []});
      }
      store.addListener(push);
      me.addListener(push);
      await push();
      user(uid).snapshots().listen((d) => _watch(List<String>.from(d.data()?['partners'] ?? [])));
  }

  Future<void> push() async {
    final next = store.role == 'kadin' ? store.prediction?.nextStart : null;
    await _remind(1, next, 'Regl olmanıza 1 gün kaldı, hazırlanın.');
    // Çevrimdışıyken beklememek için await yok
    user(uid).update({
      'name': me.name,
      'next': store.shareCycleWithPartner ? next?.toIso8601String() : null,
    });
    notifyListeners();
  }

  void _watch(List<String> ids) {
    for (final id in _subs.keys.toList()) {
      if (!ids.contains(id)) _drop(id);
    }
    for (final id in ids) {
      _subs[id] ??= user(id).snapshots().listen((d) => _onPartner(id, d.data()), onError: (_) => _drop(id));
    }
    notifyListeners();
  }

  void _drop(String id) {
    _subs.remove(id)?.cancel();
    partners.remove(id);
    _notes.cancel(id.hashCode & 0x7fffffff);
    SharedPreferences.getInstance().then((p) => p.remove('seen_$id'));
    notifyListeners();
  }

  // Aldatma koruması: partnerin listesine yeni biri girdiyse haber ver
  Future<void> _onPartner(String id, Map<String, dynamic>? data) async {
    if (data == null) return;
    partners[id] = data;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    final seen = p.getStringList('seen_$id');
    final now = List<String>.from(data['partners'] ?? []);
    final fresh = now.where((x) => x != uid && !(seen ?? []).contains(x));
    final name = data['name'] ?? 'Partnerin';
    if (fresh.isNotEmpty) {
      await _notes.show((id.hashCode + 1) & 0x7fffffff, 'Lunara',
          seen == null ? '$name adlı partnerinin zaten başka partneri var.' : '$name adlı partnerin yeni partner ekledi.', _details);
    }
    await p.setStringList('seen_$id', now);
    final next = DateTime.tryParse(data['next'] ?? '');
    await _remind(id.hashCode & 0x7fffffff, next, '$name adlı partnerinin regl dönemine 1 gün kaldı.');
  }

  Future<String> join(String input) async {
    final c = input.trim().toUpperCase();
    if (c.isEmpty) return 'Davet kodunu yaz.';
    final other = (await db.collection('codes').doc(c).get()).data()?['uid'] as String?;
    if (other == null) return 'Kod bulunamadı.';
    if (other == uid) return 'Bu senin kendi kodun.';
    final b = db.batch();
    b.update(user(other), {'partners': FieldValue.arrayUnion([uid]), 'joinCode': '$c$uid'});
    b.update(user(uid), {'partners': FieldValue.arrayUnion([other])});
    b.set(db.collection('links').doc(linkId(other)), {'members': [uid, other]..sort()});
    await b.commit();
    return 'Partner eklendi.';
  }

  Future<void> unlink(String other) async {
    final b = db.batch();
    b.update(user(other), {'partners': FieldValue.arrayRemove([uid])});
    b.update(user(uid), {'partners': FieldValue.arrayRemove([other])});
    b.delete(db.collection('links').doc(linkId(other)));
    await b.commit();
  }
}

class PartnerPage extends StatefulWidget {
  const PartnerPage({super.key});
  @override
  State<PartnerPage> createState() => _PartnerState();
}

class _PartnerState extends State<PartnerPage> {
  final input = TextEditingController();

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void say(String s) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: sync,
      builder: (context, _) {
        if (sync.error != null) return Center(child: Text(sync.error!));
        if (sync.needLogin) {
          return Center(
            child: FilledButton.icon(
              icon: const Icon(Icons.login),
              label: const Text('Google ile giriş yap'),
              onPressed: () async {
                try {
                  final n = await sync.login();
                  if (n != null && me.name.isEmpty) {
                    me.name = n;
                    await me.save();
                  }
                } catch (e) {
                  say('Giriş yapılamadı: $e');
                }
              },
            ),
          );
        }
        if (sync.code.isEmpty) return const Center(child: CircularProgressIndicator());
        final woman = sync.store.role == 'kadin';
        final pr = woman ? sync.store.prediction : null;
        return ListView(padding: const EdgeInsets.all(20), children: [
          if (pr != null)
            Card(
              color: const Color(0xFFFFE1EF),
              child: ListTile(
                leading: const Text('🌸', style: TextStyle(fontSize: 30)),
                title: Text('Sonraki regl: ${leftText(daysLeft(pr.nextStart)!)}'),
                subtitle: Text('${DateFormat('d MMMM', 'tr_TR').format(pr.nextStart)} · döngü ${pr.low}-${pr.high} gün · güven %${pr.confidence}'),
              ),
            ),
          Card(
            child: ListTile(
              title: const Text('Davet kodun'),
              subtitle: SelectableText(sync.code, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            ),
          ),
          const Text('Bağlandığın kişiler adını ve yeni partner eklediğini görür.'),
          if (woman)
            SwitchListTile(
              title: const Text('Regl tahminimi partnerlerimle paylaş'),
              value: sync.store.shareCycleWithPartner,
              onChanged: (v) {
                sync.store.shareCycleWithPartner = v;
                sync.store.save();
              },
            ),
          TextField(controller: input, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Partnerinin davet kodu')),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: () async {
              try {
                say(await sync.join(input.text));
                input.clear();
              } catch (_) {
                say('Eklenemedi. Bağlantını kontrol et.');
              }
            },
            child: const Text('Partner ekle'),
          ),
          for (final e in sync.partners.entries) _tile(e.key, e.value),
        ]);
      });

  Widget _tile(String id, Map<String, dynamic> d) {
    final name = d['name'] ?? 'Partner';
    final left = daysLeft(DateTime.tryParse(d['next'] ?? ''));
    final others = (d['partners'] as List? ?? []).where((x) => x != sync.uid).length;
    return Card(
      child: ListTile(
        title: Text(name),
        subtitle: Text([
          if (left != null) 'Regl dönemine ${leftText(left)}',
          if (others > 0) '⚠️ $others başka partneri var',
          'Sohbet için dokun, kaldırmak için basılı tut',
        ].join('\n')),
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(id: id, name: name))),
        onLongPress: () async {
          final ok = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(title: Text('$name kaldırılsın mı?'), actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
                    TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Kaldır')),
                  ]));
          if (ok == true) await sync.unlink(id);
        },
      ),
    );
  }
}

class ChatPage extends StatefulWidget {
  final String id, name;
  const ChatPage({super.key, required this.id, required this.name});
  @override
  State<ChatPage> createState() => _ChatState();
}

class _ChatState extends State<ChatPage> {
  final text = TextEditingController();
  late final ref = sync.db.collection('links').doc(sync.linkId(widget.id)).collection('messages');
  late final stream = ref.orderBy('at', descending: true).limit(50).snapshots();

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void send({String? img}) {
    final t = text.text.trim();
    if (img == null && t.isEmpty) return;
    ref.add({'from': sync.uid, 'text': img == null ? t : '', 'img': img, 'at': Timestamp.now()});
    if (img == null) text.clear();
  }

  Future<void> photo() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 800, maxHeight: 800, imageQuality: 60);
    if (x != null) send(img: base64Encode(await x.readAsBytes()));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.name)),
        body: SafeArea(
          child: Column(children: [
            Expanded(
              child: StreamBuilder(
                stream: stream,
                builder: (_, s) => ListView(reverse: true, padding: const EdgeInsets.all(12), children: [
                  for (final m in s.data?.docs ?? [])
                    Align(
                      alignment: m['from'] == sync.uid ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 3),
                        padding: const EdgeInsets.all(10),
                        constraints: const BoxConstraints(maxWidth: 260),
                        decoration: BoxDecoration(color: m['from'] == sync.uid ? const Color(0xFFE9D8F8) : const Color(0xFFFFE1EF), borderRadius: BorderRadius.circular(14)),
                        child: m['img'] == null ? Text(m['text']) : Image.memory(base64Decode(m['img']), gaplessPlayback: true),
                      ),
                    ),
                ]),
              ),
            ),
            Wrap(spacing: 6, children: [
              for (final q in ['Nasılsın?', 'Bir şeye ihtiyacın var mı?', 'Ağrın var mı?'])
                ActionChip(label: Text(q), onPressed: () => text.text = q),
            ]),
            Row(children: [
              IconButton(icon: const Icon(Icons.photo), onPressed: photo),
              Expanded(child: TextField(controller: text, decoration: const InputDecoration(hintText: 'Mesaj yaz'))),
              IconButton(icon: const Icon(Icons.send), onPressed: send),
            ]),
          ]),
        ),
      );
}
