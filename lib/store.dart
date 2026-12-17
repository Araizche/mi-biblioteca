import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'secrets.dart';
import 'theme.dart';
export 'theme.dart';

// Colores pastel de fondo del lector y de subrayado
// Fondos del lector: Rosa, Lavanda, Menta, Durazno, Crema, Cielo y Noche
const bgs = [kBg, Color(0xFFF5F0FF), Color(0xFFF0FAF5), Color(0xFFFFF4EC), Color(0xFFFFFBF2), Color(0xFFEFF6FC), Color(0xFF2B2430)];
const hl = [Color(0xFFFFB3D1), Color(0xFFD7B8FF), Color(0xFFB5EAD7), Color(0xFFFFDAC1), Color(0xFFFFF3A8), Color(0xFFB5D8FF)];
const fonts = ['Literata', 'Lora', 'Merriweather', 'Crimson Pro', 'Source Serif 4', 'Fraunces', 'Playfair Display', 'Nunito', 'Atkinson Hyperlegible'];
const ink = Color(0xFF4A3442);

// Identificador estable del libro (igual en todos tus dispositivos si el libro se llama igual)
String makeSid(String title, String author) {
  int h(String t, int seed) { var x = seed; for (final u in utf8.encode(t)) { x = ((x ^ u) * 16777619) & 0xFFFFFFFF; } return x; }
  final k = '${title.trim().toLowerCase()}|${author.trim().toLowerCase()}';
  return h(k, 2166136261).toRadixString(16) + h(k, 97531).toRadixString(16);
}

class Mark {
  String id, name;
  int ch, p, ts;
  Mark({required this.id, required this.name, required this.ch, required this.p, this.ts = 0});
  Map toJson() => {'id': id, 'name': name, 'ch': ch, 'p': p, 'ts': ts};
  factory Mark.fromJson(Map j) => Mark(id: j['id'], name: j['name'], ch: j['ch'], p: j['p'], ts: j['ts'] ?? 0);
}

class Note {
  String id, text, note;
  int ch, p, start, end, color, ts;
  int ep; // párrafo donde termina (igual a p si abarca uno solo); start es el inicio en p y end el final en ep
  bool marked; // true = el texto se ve subrayado; false = solo nota
  Note({this.ts = 0, this.marked = true, required this.id, required this.ch, required this.p, required this.start, required this.end, required this.text, required this.note, required this.color, int? ep}) : ep = ep ?? p;
  Map toJson() => {'id': id, 'ch': ch, 'p': p, 'ep': ep, 'start': start, 'end': end, 'text': text, 'note': note, 'color': color, 'ts': ts, 'hl': marked};
  factory Note.fromJson(Map j) => Note(id: j['id'], ch: j['ch'], p: j['p'], start: j['start'], end: j['end'], text: j['text'], note: j['note'], color: j['color'], ts: j['ts'] ?? 0, marked: j['hl'] ?? true, ep: j['ep']);
}

class Book {
  String id, title, author, path, lang, sid, origin;
  String? cover, saga;
  int ch, p, upd, cloudN, cloudSize, added;
  Map<String, int> trEngines = {}; // historial de traducción: motor -> párrafos que tradujo
  int trTs = 0;                     // cuándo se terminó de traducir
  int chTotal = 0; // cuántos capítulos tiene (se anota al abrirlo; sirve para las estadísticas)
  bool cloudCover, marksOnly;
  int sagaTs; // cuándo cambió la lista de este libro (para sincronizar quitar/cambiar de lista)
  double pct;
  List<Note> notes;
  List<Mark> marks;
  bool get isNovel => id.startsWith('nv'); // armada a mano en "Novelas importadas"
  double load = 1.0; // 1 = cargado por completo (no se guarda; los PDF suben de 0 a 1 mientras se convierten)
  Book({required this.id, required this.title, required this.author, required this.path, this.lang = '', this.origin = '', String? sid, this.cover, this.saga, this.ch = 0, this.p = 0, this.upd = 0, this.pct = 0, this.cloudN = 0, this.cloudSize = 0, this.cloudCover = false, int? added, this.marksOnly = false, this.sagaTs = 0, List<Mark>? marks, List<Note>? notes}) : marks = marks ?? [], sid = sid ?? makeSid(title, author), added = added ?? DateTime.now().millisecondsSinceEpoch, notes = notes ?? [];
  Map toJson() => {'id': id, 'title': title, 'author': author, 'path': path, 'lang': lang, 'origin': origin, 'sid': sid, 'cover': cover, 'saga': saga, 'ch': ch, 'p': p, 'upd': upd, 'pct': pct, 'cloudN': cloudN, 'cloudSize': cloudSize, 'cloudCover': cloudCover, 'added': added, 'chTotal': chTotal, 'trEngines': trEngines, 'trTs': trTs, 'marksOnly': marksOnly, 'sagaTs': sagaTs, 'marks': marks.map((m) => m.toJson()).toList(), 'notes': notes.map((n) => n.toJson()).toList()};
  factory Book.fromJson(Map j) => Book(id: j['id'], title: j['title'], author: j['author'], path: j['path'], lang: j['lang'] ?? '', origin: j['origin'] ?? '', sid: j['sid'], cover: j['cover'], saga: j['saga'], ch: j['ch'] ?? 0, p: j['p'] ?? 0, upd: j['upd'] ?? 0, pct: (j['pct'] ?? 0).toDouble(), cloudN: j['cloudN'] ?? 0, cloudSize: j['cloudSize'] ?? 0, cloudCover: j['cloudCover'] ?? false, added: j['added'] ?? 0, marksOnly: j['marksOnly'] ?? false, sagaTs: j['sagaTs'] ?? 0, marks: ((j['marks'] ?? []) as List).map((e) => Mark.fromJson(e)).toList(), notes: ((j['notes'] ?? []) as List).map((e) => Note.fromJson(e)).toList())..chTotal = (j['chTotal'] ?? 0) as int
    ..trEngines = Map<String, int>.from(((j['trEngines'] ?? {}) as Map).map((k, v) => MapEntry(k as String, (v as num).toInt())))
    ..trTs = ((j['trTs'] ?? 0) as num).toInt();
}

// Novela armada a mano en "Novelas importadas": portada, nombre y capítulos que se van añadiendo
class NChap {
  String title, text;
  NChap(this.title, this.text);
  Map toJson() => {'t': title, 'x': text};
  factory NChap.fromJson(Map j) => NChap(j['t'] ?? '', j['x'] ?? '');
}

class Novel {
  String id, title, author, cover;
  List<NChap> chapters;
  int ts;
  Novel({required this.id, this.title = '', this.author = '', this.cover = '', List<NChap>? chapters, this.ts = 0}) : chapters = chapters ?? [];
  Map toJson() => {'id': id, 'title': title, 'author': author, 'cover': cover, 'ts': ts, 'ch': chapters.map((c) => c.toJson()).toList()};
  factory Novel.fromJson(Map j) => Novel(id: j['id'], title: j['title'] ?? '', author: j['author'] ?? '', cover: j['cover'] ?? '', ts: ((j['ts'] ?? 0) as num).toInt(), chapters: ((j['ch'] ?? []) as List).map((e) => NChap.fromJson(e)).toList());
}

const kHistStatus = ['abandonado', 'en curso', 'por empezar', 'terminado'];

// Una entrada del historial de lectura
class Hist {
  String id, title, status, link, img;
  List<String> genres;
  String? bookSid;
  double rating; // de 0 a 5, con medias estrellas
  int read, total, ts;
  Hist({required this.id, this.title = '', this.status = 'en curso', this.link = '', this.img = '', this.bookSid, this.rating = 0, this.read = 0, this.total = 0, this.ts = 0, List<String>? genres}) : genres = genres ?? [];
  Map toJson() => {'id': id, 'title': title, 'status': status, 'link': link, 'img': img, 'bookSid': bookSid, 'genres': genres, 'rating': rating, 'read': read, 'total': total, 'ts': ts};
  factory Hist.fromJson(Map j) => Hist(id: j['id'], title: j['title'] ?? '', status: j['status'] ?? 'en curso', link: j['link'] ?? '', img: j['img'] ?? '', bookSid: j['bookSid'], genres: List<String>.from(j['genres'] ?? []), rating: ((j['rating'] ?? 0) as num).toDouble(), read: ((j['read'] ?? 0) as num).toInt(), total: ((j['total'] ?? 0) as num).toInt(), ts: ((j['ts'] ?? 0) as num).toInt());
}

class Store extends ChangeNotifier {
  List<Hist> hist = [];
  Map<String, int> readLog = {};  // día (aaaa-mm-dd) -> segundos leídos en este dispositivo
  Map<String, int> readBook = {}; // libro (sid) -> segundos leídos
  Map<String, Map<String, Map<String, int>>> otherReads = {}; // dispositivo -> {'log': ..., 'book': ...} (lectura de tus otros dispositivos)
  // Lectura de todos tus dispositivos juntos (para las estadísticas)
  Map<String, int> get allLog => _sum('log', readLog);
  Map<String, int> get allBook => _sum('book', readBook);
  Map<String, int> _sum(String k, Map<String, int> mine) {
    final m = Map<String, int>.from(mine);
    otherReads.forEach((d, v) { (v[k] ?? {}).forEach((a, b) { m[a] = (m[a] ?? 0) + b; }); });
    return m;
  }
  Map<String, Map<String, dynamic>> cloud = {}; // sid -> {n, size, cover, ts, del}: libros guardados en la nube (se sincroniza)
  bool autoCloud = true; // subir solos los libros de este dispositivo
  bool inCloud(String sid) { final c = cloud[sid]; return c != null && c['del'] != true; }
  int get cloudBytes => cloud.values.where((c) => c['del'] != true).fold<int>(0, (a, c) => a + ((c['size'] ?? 0) as num).toInt());
  List<Novel> novels = []; // solo en este dispositivo (el libro resultante sí se puede pedir desde otro)
  List<Book> books = [];
  List<String> sagas = [];
  Map<String, int> sagaMade = {}; // lista -> cuándo se creó
  // Sincronización de imágenes (portadas, listas, historial): clave -> versión (momento del último cambio)
  Map<String, int> imgTs = {};
  Map<String, String> imgSeen = {}; // clave -> ruta que se vio la última vez (para notar cambios)
  Map<String, int> imgUp = {};      // clave -> versión ya subida a la nube
  Map<String, int> imgRemote = {};  // versiones que tienen los otros dispositivos
  Map<String, String> sagaImg = {}; // lista -> imagen (solo en este dispositivo)
  Map<String, int> sagaTomb = {}; // lista -> cuándo se eliminó (así el borrado llega a todos los dispositivos)
  String font = 'Literata';
  double size = 18;
  int bg = 0;
  List<String> trQueue = [];   // traducciones pendientes (en curso y en cola)
  List<String> trPaused = [];  // las que están en pausa
  Map<String, double> trProgress = {}; // avance guardado de cada traducción
  int trParallel = 2;          // cuántas traducciones a la vez
  bool bgKeep = true;
  String engine = 'auto';                       // motor de traducción: auto, gemini, deepl o lt
  String llmUrl = 'http://localhost:11434/v1';  // Ollama (o cualquier servicio compatible con OpenAI)
  String llmModel = 'gemma3:4b';
  String llmKey = '';
  // Límites de uso de recursos del traductor local (solo en este dispositivo)
  int resPause = 0;        // segundos de descanso entre bloques
  int resThreads = 0;      // hilos del procesador para Ollama (0 = automático)
  int resSlots = 3;        // bloques que se traducen a la vez por libro
  String resKeep = '5m';   // cuánto tiempo Ollama deja el modelo cargado sin usarse
  bool resLow = false;     // prioridad baja de Ollama en Windows
  String ltUrl = 'http://localhost:5050';       // dirección de LTEngine (en el celular: la IP de la PC)
  bool showImages = true;          // seguir en segundo plano (Android)
  bool cont = true; // lectura continua (true) o por capítulo (false)
  String apiKey = defaultKey;
  List<String> deletedNotes = [];
  String deviceId = '';
  Map<String, dynamic> devices = {};   // id -> {name, ts, has:[sid]}
  Map<String, String> pending = {};    // sid -> dispositivo al que se le pidió el libro
  Map<String, int> deletedBooks = {}; // sid -> momento en que se eliminó de todos lados
  void Function()? onChange;
  late String dir;
  late File _f;

  Future<void> load() async {
    dir = (await getApplicationDocumentsDirectory()).path;
    _f = File('$dir/datos.json');
    final k = File('$dir/clave_gemini.txt');
    if (await k.exists() && (await k.readAsString()).trim().isNotEmpty) apiKey = (await k.readAsString()).trim();
    if (await _f.exists()) {
      final j = jsonDecode(await _f.readAsString());
      books = ((j['books'] ?? []) as List).map((e) => Book.fromJson(e)).toList();
      readLog = Map<String, int>.from((j['readLog'] ?? {}).map((k, v) => MapEntry(k as String, (v as num).toInt())));
      readBook = Map<String, int>.from((j['readBook'] ?? {}).map((k, v) => MapEntry(k as String, (v as num).toInt())));
      otherReads = {};
      ((j['otherReads'] ?? {}) as Map).forEach((d, v) {
        otherReads[d as String] = {for (final k in ['log', 'book']) k: Map<String, int>.from(((v as Map)[k] ?? {}).map((a, b) => MapEntry(a as String, (b as num).toInt())))};
      });
      cloud = {};
      ((j['cloud'] ?? {}) as Map).forEach((k, v) { cloud[k as String] = Map<String, dynamic>.from(v as Map); });
      autoCloud = true; // los libros siempre se suben solos a la nube
      novels = ((j['novels'] ?? []) as List).map((e) => Novel.fromJson(e)).toList();
      for (final n in novels) { if (n.cover.isNotEmpty && !File(n.cover).existsSync()) n.cover = ''; }
      hist = ((j['hist'] ?? []) as List).map((e) => Hist.fromJson(e)).toList();
      for (final h in hist) { if (h.img.isNotEmpty && !File(h.img).existsSync()) h.img = ''; }
      sagas = List<String>.from(j['sagas'] ?? []);
      sagaMade = Map<String, int>.from((j['sagaMade'] ?? {}).map((k, v) => MapEntry(k as String, (v as num).toInt())));
      sagaTomb = Map<String, int>.from((j['sagaTomb'] ?? {}).map((k, v) => MapEntry(k as String, (v as num).toInt())));
      imgTs = Map<String, int>.from((j['imgTs'] ?? {}).map((k, v) => MapEntry(k as String, (v as num).toInt())));
      imgUp = Map<String, int>.from((j['imgUp'] ?? {}).map((k, v) => MapEntry(k as String, (v as num).toInt())));
      imgSeen = Map<String, String>.from((j['imgSeen'] ?? {}).map((k, v) => MapEntry(k as String, v as String)));
      sagaImg = Map<String, String>.from((j['sagaImg'] ?? {}).map((k, v) => MapEntry(k as String, v as String)));
      sagaImg.removeWhere((k, v) => !File(v).existsSync());
      font = j['font'] ?? 'Lora';
      size = (j['size'] ?? 18).toDouble();
      bg = j['bg'] ?? 0;
      cont = j['cont'] ?? true;
      trQueue = List<String>.from(j['trQueue'] ?? []);
      trPaused = List<String>.from(j['trPaused'] ?? []);
      trProgress = Map<String, double>.from((j['trProgress'] ?? {}).map((k, v) => MapEntry(k as String, (v as num).toDouble())));
      trParallel = (j['trParallel'] ?? 2) as int;
      bgKeep = j['bgKeep'] ?? true;
      engine = (j['engine'] ?? 'auto').toString();
      if (engine == 'lt' || engine == 'ollama') engine = 'auto'; // LTEngine ya no se ofrece
      ltUrl = (j['ltUrl'] ?? 'http://localhost:5050').toString();
      llmUrl = (j['llmUrl'] ?? 'http://localhost:11434/v1').toString();
      llmModel = (j['llmModel'] ?? 'gemma3:4b').toString();
      llmKey = (j['llmKey'] ?? '').toString();
      resPause = ((j['resPause'] ?? 0) as num).toInt();
      resThreads = ((j['resThreads'] ?? 0) as num).toInt();
      resSlots = ((j['resSlots'] ?? 3) as num).toInt().clamp(1, 3);
      resKeep = (j['resKeep'] ?? '5m').toString();
      resLow = j['resLow'] ?? false;
      showImages = j['showImages'] ?? true;
      deletedNotes = List<String>.from(j['deleted'] ?? []);
      deletedBooks = Map<String, int>.from((j['deletedBooks'] ?? {}).map((k, v) => MapEntry(k as String, (v as num).toInt())));
      for (final b in books) { if (b.path.isNotEmpty && !File(b.path).existsSync()) b.path = ''; }
      deviceId = j['deviceId'] ?? '';
      devices = Map<String, dynamic>.from(j['devices'] ?? {});
      pending = Map<String, String>.from(j['pending'] ?? {});
    }
    if (deviceId.isEmpty) {
      deviceId = DateTime.now().microsecondsSinceEpoch.toRadixString(36) + Random().nextInt(1 << 30).toRadixString(36);
      await save();
    }
  }

  static String dayKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  void addRead(String sid, int secs) {
    final k = dayKey(DateTime.now());
    readLog[k] = (readLog[k] ?? 0) + secs;
    readBook[sid] = (readBook[sid] ?? 0) + secs;
  }

  String get deviceName => Platform.isWindows ? 'Compu ${Platform.localHostname}' : Platform.isAndroid ? 'Celular' : Platform.isIOS ? 'iPhone' : 'Otro dispositivo';

  // Dispositivos (distintos a este) que tienen el archivo del libro, el más reciente primero
  List<String> holdersOf(String sid) {
    final l = devices.entries.where((e) => e.key != deviceId && ((e.value['has'] ?? []) as List).contains(sid)).toList()
      ..sort((a, b) => ((b.value['ts'] ?? 0) as num).compareTo((a.value['ts'] ?? 0) as num));
    return l.map((e) => e.key).toList();
  }

  String holderName(String sid) {
    final h = holdersOf(sid);
    return h.isEmpty ? 'otro dispositivo' : (devices[h.first]['name'] ?? 'otro dispositivo').toString();
  }

  Map toJson() => {'deviceId': deviceId, 'devices': devices, 'pending': pending, 'books': books.map((b) => b.toJson()).toList(), 'hist': hist.map((h) => h.toJson()).toList(), 'novels': novels.map((n) => n.toJson()).toList(), 'readLog': readLog, 'readBook': readBook, 'otherReads': otherReads, 'cloud': cloud, 'autoCloud': autoCloud, 'sagas': sagas, 'sagaMade': sagaMade, 'sagaTomb': sagaTomb, 'sagaImg': sagaImg, 'imgTs': imgTs, 'imgUp': imgUp, 'imgSeen': imgSeen, 'deleted': deletedNotes, 'deletedBooks': deletedBooks, 'font': font, 'size': size, 'bg': bg, 'cont': cont, 'trQueue': trQueue, 'trPaused': trPaused, 'trProgress': trProgress, 'trParallel': trParallel, 'bgKeep': bgKeep, 'showImages': showImages, 'engine': engine, 'ltUrl': ltUrl, 'llmUrl': llmUrl, 'llmModel': llmModel, 'llmKey': llmKey, 'resPause': resPause, 'resThreads': resThreads, 'resSlots': resSlots, 'resKeep': resKeep, 'resLow': resLow};
  Future<void> _q = Future.value();
  Future<void> save() {
    final data = jsonEncode(toJson());
    _q = _q.then((_) async { try { await _f.writeAsString(data); } catch (_) {} });
    return _q;
  }
  Future<void> setKey(String k) async { apiKey = k.trim().isEmpty ? defaultKey : k.trim(); await File('$dir/clave_gemini.txt').writeAsString(k.trim()); notifyListeners(); }
  void change() { notifyListeners(); save(); onChange?.call(); }

  // Datos que se sincronizan (notas, progreso, listas y qué libros tiene cada dispositivo; nunca los archivos)
  Map syncJson() {
    devices[deviceId] = {'name': deviceName, 'ts': DateTime.now().millisecondsSinceEpoch, 'has': books.where((b) => b.path.isNotEmpty && b.load >= 1).map((b) => b.sid).toList()};
    return {
      'books': books.map((b) {
        final m = {...b.toJson()}..remove('path')..remove('origin');
        if (b.path.isNotEmpty) { try { m['cloudSize'] = File(b.path).lengthSync(); } catch (_) {} }
        return m;
      }).toList(),
      'imgs': {...imgRemote.map((k, v) => MapEntry(k, v)), ...imgTs.map((k, v) => MapEntry(k, v > (imgRemote[k] ?? 0) ? v : (imgRemote[k] ?? v)))},
      'hist': hist.map((h) => {...h.toJson(), 'img': ''}).toList(), // las imágenes se quedan en el dispositivo donde se pusieron
      'sagas': sagas,
      'sagaMade': sagaMade,
      'sagaTomb': sagaTomb,
      'deleted': deletedNotes,
      'deletedBooks': deletedBooks,
      'devices': devices,
      'cloud': cloud,
      'reads': {...otherReads, deviceId: {'log': readLog, 'book': readBook}}, // lectura de cada dispositivo (así las estadísticas son de todos)
    };
  }

  // Une lo que viene de otro dispositivo (o de un respaldo) con lo local, sin borrar nada
  void mergeRemote(Map j) {
    ((j['sagaMade'] ?? {}) as Map).forEach((k, v) {
      final t = (v as num).toInt();
      if (t > (sagaMade[k] ?? 0)) sagaMade[k] = t;
    });
    ((j['sagaTomb'] ?? {}) as Map).forEach((k, v) {
      final t = (v as num).toInt();
      if (t > (sagaTomb[k] ?? 0)) sagaTomb[k] = t;
    });
    for (final s in (j['sagas'] ?? [])) { if (!sagaDead(s) && !sagas.contains(s)) sagas.add(s); }
    for (final id in (j['deleted'] ?? [])) { if (!deletedNotes.contains(id)) deletedNotes.add(id); }
    ((j['deletedBooks'] ?? {}) as Map).forEach((k, v) {
      final ts = (v as num).toInt();
      if (ts > (deletedBooks[k] ?? 0)) deletedBooks[k] = ts;
    });
    ((j['devices'] ?? {}) as Map).forEach((k, v) {
      if (k == deviceId) return;
      final cur = devices[k];
      if (cur == null || (v['ts'] ?? 0) > (cur['ts'] ?? 0)) devices[k] = Map<String, dynamic>.from(v);
    });
    ((j['reads'] ?? {}) as Map).forEach((d, v) {
      if (d == deviceId) return;
      final cur = otherReads.putIfAbsent(d as String, () => {'log': <String, int>{}, 'book': <String, int>{}});
      for (final k in ['log', 'book']) {
        ((v as Map)[k] ?? {}).forEach((a, b) {
          final n = (b as num).toInt();
          if (n > (cur[k]![a as String] ?? 0)) cur[k]![a] = n; // la lectura solo crece: se toma el mayor
        });
      }
    });
    ((j['cloud'] ?? {}) as Map).forEach((k, v) {
      final rv = Map<String, dynamic>.from(v as Map);
      final cur = cloud[k as String];
      if (cur == null || ((rv['ts'] ?? 0) as num) > ((cur['ts'] ?? 0) as num)) cloud[k] = rv;
    });
    ((j['imgs'] ?? {}) as Map).forEach((k, v) {
      final t = (v as num).toInt();
      if (t > (imgRemote[k] ?? 0)) imgRemote[k] = t;
    });
    for (final rh in (j['hist'] ?? [])) {
      final r = Hist.fromJson(rh);
      if (deletedNotes.contains(r.id)) continue;
      final k = hist.indexWhere((x) => x.id == r.id);
      if (k < 0) { r.img = ''; hist.add(r); }
      else if (r.ts > hist[k].ts) { r.img = hist[k].img; hist[k] = r; }
    }
    hist.removeWhere((h) => deletedNotes.contains(h.id));
    // libros eliminados "de todos lados" desde otro dispositivo
    for (final l in List<Book>.of(books)) {
      final ts = deletedBooks[l.sid];
      if (ts != null && l.added < ts) {
        if (l.path.isNotEmpty) { try { File(l.path).deleteSync(); } catch (_) {} }
        books.remove(l);
      }
    }
    for (final rb in (j['books'] ?? [])) {
      final String sid = rb['sid'];
      final ts = deletedBooks[sid];
      if (ts != null && ((rb['added'] ?? 0) as num) < ts) continue;
      var i = books.indexWhere((b) => b.sid == sid);
      if (i < 0) {
        // libro que tiene otro dispositivo y este no: aparece para pedirlo cuando quieras
        if (holdersOf(sid).isEmpty && !inCloud(sid)) continue;
        books.add(Book(id: rb['id'], title: rb['title'], author: rb['author'] ?? '', path: '', lang: rb['lang'] ?? '', sid: sid, saga: rb['saga'], cloudSize: rb['cloudSize'] ?? 0, added: rb['added']));
        i = books.length - 1;
      }
      final l = books[i];
      for (final n in (rb['notes'] ?? [])) {
        final nn = Note.fromJson(n);
        if (deletedNotes.contains(nn.id)) continue;
        final k = l.notes.indexWhere((x) => x.id == nn.id);
        if (k < 0) { l.notes.add(nn); }
        else if (nn.ts > l.notes[k].ts) { l.notes[k] = nn; }
      }
      l.notes.removeWhere((n) => deletedNotes.contains(n.id));
      for (final m in (rb['marks'] ?? [])) {
        final mm = Mark.fromJson(m);
        if (deletedNotes.contains(mm.id)) continue;
        final k = l.marks.indexWhere((x) => x.id == mm.id);
        if (k < 0) { l.marks.add(mm); }
        else if (mm.ts > l.marks[k].ts) { l.marks[k] = mm; }
      }
      l.marks.removeWhere((m) => deletedNotes.contains(m.id));
      if ((rb['upd'] ?? 0) > l.upd) { l.ch = rb['ch'] ?? l.ch; l.p = rb['p'] ?? l.p; l.upd = rb['upd']; l.pct = (rb['pct'] ?? l.pct).toDouble(); }
      if (l.path.isEmpty && (rb['cloudSize'] ?? 0) > 0) l.cloudSize = rb['cloudSize'];
      final rts2 = ((rb['trTs'] ?? 0) as num).toInt();
      if (rts2 > l.trTs) { l.trTs = rts2; l.trEngines = Map<String, int>.from(((rb['trEngines'] ?? {}) as Map).map((k, v) => MapEntry(k as String, (v as num).toInt()))); }
      final rts = ((rb['sagaTs'] ?? 0) as num).toInt();
      final String? rsg = rb['saga'];
      if (rts > l.sagaTs) {
        l.sagaTs = rts;
        l.saga = (rsg != null && !sagaDead(rsg)) ? rsg : null;
        if (l.saga != null && !sagas.contains(l.saga)) sagas.add(l.saga!);
      } else if (rts == 0 && l.sagaTs == 0 && l.saga == null && rsg != null && !sagaDead(rsg)) {
        l.saga = rsg;
        if (!sagas.contains(rsg)) sagas.add(rsg);
      }
    }
    // listas eliminadas: se quitan de aquí y de los libros que las tenían
    sagas.removeWhere(sagaDead);
    for (final b in books) {
      final sg = b.saga;
      if (sg != null && sagaDead(sg)) b.saga = null;
    }
    // cuántos otros dispositivos tienen cada libro; se quitan los pendientes que nadie tiene
    for (final b in List<Book>.of(books)) {
      b.cloudN = holdersOf(b.sid).length;
      if (b.path.isEmpty && inCloud(b.sid)) b.cloudSize = ((cloud[b.sid]!['size'] ?? 0) as num).toInt();
      if (b.path.isEmpty && b.cloudN == 0 && !inCloud(b.sid) && !pending.containsKey(b.sid)) books.remove(b);
    }
    notifyListeners();
    save();
  }

  // ---- imágenes: dónde está cada una en este dispositivo ----
  Map<String, String> imageEntries() {
    final m = <String, String>{};
    for (final b in books) { final c = b.cover; if (c != null && File(c).existsSync()) m['b|${b.sid}'] = c; }
    sagaImg.forEach((n, p) { if (sagas.contains(n) && File(p).existsSync()) m['l|$n'] = p; });
    for (final h in hist) { if (h.img.isNotEmpty && File(h.img).existsSync()) m['h|${h.id}'] = h.img; }
    return m;
  }

  // Detecta imágenes nuevas o cambiadas en este dispositivo
  bool detectImageChanges() {
    var ch = false;
    imageEntries().forEach((k, p) {
      if (imgSeen[k] != p) {
        imgSeen[k] = p;
        var t = DateTime.now().millisecondsSinceEpoch;
        try { t = File(p).lastModifiedSync().millisecondsSinceEpoch; } catch (_) {}
        imgTs[k] = t;
        ch = true;
      }
    });
    return ch;
  }

  bool hasImageSlot(String k) {
    if (k.length < 3) return false;
    final t = k.substring(2);
    switch (k[0]) {
      case 'b': return books.any((b) => b.sid == t);
      case 'l': return sagas.contains(t);
      case 'h': return hist.any((h) => h.id == t);
    }
    return false;
  }

  void setImage(String k, String path) {
    final t = k.substring(2);
    switch (k[0]) {
      case 'b': for (final b in books) { if (b.sid == t) b.cover = path; } break;
      case 'l': sagaImg[t] = path; break;
      case 'h': for (final h in hist) { if (h.id == t) h.img = path; } break;
    }
  }

  bool sagaDead(String n) => (sagaTomb[n] ?? 0) > (sagaMade[n] ?? 0);

  void addSaga(String n) {
    if (sagas.contains(n)) return;
    sagas.add(n);
    sagaMade[n] = DateTime.now().millisecondsSinceEpoch;
  }

  void setSaga(Book b, String? n) {
    if (n != null) addSaga(n);
    b.saga = n;
    b.sagaTs = DateTime.now().millisecondsSinceEpoch;
  }

  // Elimina la lista (no los libros) y avisa a los demás dispositivos
  void deleteSaga(String n) {
    final now = DateTime.now().millisecondsSinceEpoch;
    sagas.remove(n);
    sagaImg.remove(n);
    sagaTomb[n] = now;
    for (final b in books) {
      if (b.saga == n) { b.saga = null; b.sagaTs = now; }
    }
  }

  void refresh() => notifyListeners();

  void merge(Map j) { mergeRemote(j); change(); }
}

final store = Store();
