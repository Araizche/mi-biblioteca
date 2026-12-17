import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show TextPainter, TextSpan, TextStyle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'engines.dart';
import 'epub_tools.dart';
import 'pdf_convert.dart';
import 'secrets.dart';
import 'store.dart';
export 'epub_tools.dart' show Chap, EpubImages, kImg;

// Lee el libro en segundo plano (no congela la pantalla) y recuerda los últimos abiertos
// Mensaje de avance al importar (solo EPUB; los PDF muestran su avance en la portada)
final ValueNotifier<String> importStatus = ValueNotifier('');

// Estas funciones mandan trabajo a segundo plano. Van sueltas (fuera de las clases) a propósito:
// así solo envían la ruta del archivo y no arrastran la pantalla ni otros objetos que Dart no puede enviar.
Future<EpubData> _readAsync(String path) => Isolate.run(() => readEpub(path));
Future<EpubMeta> _metaAsync(String path) => Isolate.run(() => readEpubMeta(path));
Future<List<int>?> _coverAsync(String path) => Isolate.run(() => readEpubCover(path));
Future<void> _buildAsync(String dest, String title, String author, List<Chap> chs, String from) =>
    Isolate.run(() => buildEpub(dest, title, author, chs, imagesFrom: from));

final Map<String, List<Chap>> _chapCache = {};
Future<List<Chap>> readChaptersAsync(String path, {bool force = false}) async {
  if (!force) {
    final hit = _chapCache[path];
    if (hit != null) return hit;
  }
  final r = (await _readAsync(path)).chapters;
  _chapCache[path] = r;
  if (_chapCache.length > 3) _chapCache.remove(_chapCache.keys.first);
  return r;
}

void _pdfWorker(List<dynamic> a) async {
  final SendPort port = a[0];
  try {
    await pdfToEpub(a[1] as String, a[2] as String,
        onProgress: (done, total) { if (done % 5 == 0) port.send(<dynamic>['p', done, total]); },
        onSnapshot: (done, total) => port.send(<dynamic>['s', done, total]));
    port.send('ok');
  } catch (e) {
    port.send('error:$e');
  }
}

class _Conv {
  Isolate? iso;
  Capability? cap; // clave que devuelve la pausa, necesaria para reanudar
  bool paused = false, cancelled = false, started = false;
}

// Importa libros: aparecen de inmediato con su portada; los PDF se convierten en segundo plano (hasta 2 a la vez),
// se pueden leer mientras cargan y se pueden pausar o cancelar
class Importer extends ChangeNotifier {
  final List<Book> offers = []; // libros en otro idioma para ofrecer su traducción
  String? error;
  final Map<String, _Conv> conv = {}; // id del libro -> estado de su conversión
  final List<Future<void> Function()> _q = [];
  int _active = 0;
  static const _maxJobs = 2;

  void _enqueue(Future<void> Function() job) {
    _q.add(job);
    _next();
  }

  void _next() {
    while (_active < _maxJobs && _q.isNotEmpty) {
      final j = _q.removeAt(0);
      _active++;
      unawaited(() async {
        try {
          await j();
        } catch (e) {
          error = e.toString().replaceFirst('Exception: ', '');
          notifyListeners();
        } finally {
          _active--;
          _next();
        }
      }());
    }
  }

  // '' = sin conversión, 'wait' = en espera, 'run' = convirtiendo, 'pause' = en pausa
  String convState(String id) {
    final c = conv[id];
    if (c == null || c.cancelled) return '';
    if (c.paused) return 'pause';
    return c.started ? 'run' : 'wait';
  }

  void pauseConv(String id) {
    final c = conv[id];
    final iso = c?.iso;
    if (c == null || iso == null) return;
    c.paused = true;
    try { c.cap = iso.pause(); } catch (_) {}
    notifyListeners();
  }

  void resumeConv(String id) {
    final c = conv[id];
    final iso = c?.iso;
    if (c == null || iso == null) return;
    c.paused = false;
    final cap = c.cap;
    if (cap != null) { try { iso.resume(cap); } catch (_) {} }
    notifyListeners();
  }

  void cancelConv(String id) {
    final c = conv[id];
    if (c == null) return;
    c.cancelled = true;
    final iso = c.iso;
    if (iso != null) {
      final cap = c.cap;
      if (c.paused && cap != null) { try { iso.resume(cap); } catch (_) {} }
      iso.kill(priority: Isolate.immediate); // al detenerse, _pdf deja el libro como quedó
    } else {
      final b = store.books.where((x) => x.id == id).firstOrNull;
      if (b != null && !File(b.path).existsSync()) { store.books.remove(b); store.change(); }
    }
    notifyListeners();
  }

  Future<String?> start(String src, String origin) async {
    await Directory('${store.dir}/books').create(recursive: true);
    await Directory('${store.dir}/covers').create(recursive: true);
    final base = p.basenameWithoutExtension(src);
    final dest = '${store.dir}/books/$base.epub';
    if (src.toLowerCase().endsWith('.pdf')) {
      final sid = makeSid(base, '');
      var b = store.books.where((x) => x.sid == sid).firstOrNull;
      if (b != null && b.path.isNotEmpty) return 'Ese libro ya está en tu biblioteca';
      b ??= Book(id: base.hashCode.toString(), title: base, author: '', path: dest);
      final bk = b;
      bk.path = dest;
      bk.origin = origin;
      bk.load = .01;
      if (!store.books.contains(bk)) store.books.add(bk);
      conv[bk.id] = _Conv();
      store.change();
      _enqueue(() => _pdf(bk, src, dest));
      return null;
    }
    importStatus.value = 'Importando...';
    await File(src).copy(dest);
    if (Platform.isAndroid && src.contains('/cache/')) { try { await File(src).delete(); } catch (_) {} } // no duplicar espacio
    final meta = await _metaAsync(dest);
    final title = meta.title.isEmpty ? base : meta.title;
    final sid = makeSid(title, meta.author);
    var b = store.books.where((x) => x.sid == sid).firstOrNull;
    if (b != null && b.path.isNotEmpty) {
      importStatus.value = '';
      return 'Ese libro ya está en tu biblioteca';
    }
    b ??= Book(id: (title + meta.author).hashCode.toString(), title: title, author: meta.author, path: dest);
    final bk = b;
    bk.path = dest;
    bk.origin = origin;
    bk.cover = await autoCover(bk);
    if (!store.books.contains(bk)) store.books.add(bk);
    store.change();
    importStatus.value = '';
    _enqueue(() => _finish(bk));
    return null;
  }

  Future<void> _finish(Book b) async {
    try { b.lang = esEspanol(await readChaptersAsync(b.path)) ? 'es' : 'otro'; } catch (_) {}
    store.change();
    if (b.lang == 'otro') offers.add(b);
    notifyListeners();
  }

  Future<void> _pdf(Book b, String src, String dest) async {
    final cv = conv[b.id];
    if (cv == null || cv.cancelled) { conv.remove(b.id); return; }
    cv.started = true;
    notifyListeners();
    final rp = ReceivePort();
    final iso = await Isolate.spawn(_pdfWorker, [rp.sendPort, src, dest], onError: rp.sendPort, onExit: rp.sendPort);
    cv.iso = iso;
    if (cv.paused) { try { cv.cap = iso.pause(); } catch (_) {} }
    var ok = false;
    String? err;
    await for (final m in rp) {
      if (m is List && m.length == 3 && (m[0] == 'p' || m[0] == 's')) {
        final done = m[1] as int, total = m[2] as int;
        b.load = total == 0 ? 1.0 : (done / total).clamp(0.01, 0.99);
        if (m[0] == 's') {
          _chapCache.remove(dest); // ya hay texto nuevo para leer
          b.cover ??= await autoCover(b);
          store.refresh();
        }
        notifyListeners();
      } else if (m == 'ok') {
        ok = true;
        break;
      } else if (m is String && m.startsWith('error:')) {
        err = m.substring(6);
        break;
      } else if (m is List) {
        err = m.isEmpty ? 'error desconocido' : m[0].toString();
        break;
      } else if (m == null) {
        break;
      }
    }
    rp.close();
    iso.kill(priority: Isolate.immediate);
    conv.remove(b.id);
    final exists = File(dest).existsSync();
    if (cv.cancelled) {
      if (!exists) {
        store.books.remove(b);
      } else {
        b.load = 1.0;
        error = 'Conversión detenida: se conservó lo que alcanzó a cargar de "${b.title}"';
      }
      store.change();
      notifyListeners();
      return;
    }
    if (!ok) {
      if (!exists) { store.books.remove(b); store.change(); } else { b.load = 1.0; store.change(); }
      error = 'No pude convertir "${b.title}": ${err ?? 'se detuvo antes de terminar'}${exists ? ' (se conservó lo que alcanzó a cargar)' : ''}';
      notifyListeners();
      return;
    }
    b.load = 1.0;
    _chapCache.remove(dest);
    b.cover ??= await autoCover(b);
    await _finish(b);
  }
}

final importer = Importer();

Future<List<int>?> _textCoverPng(String title, String text) async {
  const w = 800.0, h = 1200.0;
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w, h));
  c.drawRect(ui.Rect.fromLTWH(0, 0, w, h), ui.Paint()..color = const ui.Color(0xFFFFFBF7));
  c.drawRect(ui.Rect.fromLTWH(26, 26, w - 52, h - 52), ui.Paint()..style = ui.PaintingStyle.stroke..strokeWidth = 4..color = const ui.Color(0xFFFFC8DD));
  final tp = TextPainter(
    text: TextSpan(children: [
      TextSpan(text: '$title\n\n', style: const TextStyle(fontSize: 46, fontWeight: ui.FontWeight.bold, color: ui.Color(0xFF4A3F55), height: 1.2)),
      TextSpan(text: text, style: const TextStyle(fontSize: 30, color: ui.Color(0xFF4A3F55), height: 1.5)),
    ]),
    textDirection: ui.TextDirection.ltr,
    maxLines: 22,
    ellipsis: '...',
  );
  tp.layout(maxWidth: w - 150);
  tp.paint(c, const ui.Offset(75, 80));
  final img = await rec.endRecording().toImage(w.toInt(), h.toInt());
  final d = await img.toByteData(format: ui.ImageByteFormat.png);
  return d?.buffer.asUint8List();
}

Future<String?> autoCover(Book b) async {
  try {
    await Directory('${store.dir}/covers').create(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final path0 = b.path;
    List<int>? bytes = await _coverAsync(path0);
    if (bytes == null) {
      final chs = await readChaptersAsync(b.path);
      final t = StringBuffer();
      for (final c in chs) {
        for (final p in c.paras) { if (!p.startsWith(kImg) && t.length < 700) t.write('$p\n'); }
        if (t.length >= 700) break;
      }
      bytes = await _textCoverPng(b.title, t.toString());
    }
    if (bytes == null) return null;
    final path = '${store.dir}/covers/${b.id}_$stamp.img';
    await File(path).writeAsBytes(bytes);
    return path;
  } catch (_) {
    return null;
  }
}

// (sin ajustes de modismos: la traducción es neutra y fiel al original)
String mx(String s) => s;

String lastError = '';
DateTime _next = DateTime.now();
const _models = ['gemini-flash-latest', 'gemini-flash-lite-latest']; // primero el de mejor calidad; el lite entra si el otro llega a su límite

const _sys = 'Eres un traductor literario profesional. Traduce al español neutro el fragmento de una novela que recibes.\n\n'
    'ESTILO\n'
    '- Español neutro y literario: fluido, natural, nada literal. Prioriza el sentido, el ritmo y la voz del autor sobre la estructura de la frase original.\n'
    '- Usa "ustedes"; nunca "vosotros" ni voseo. Evita regionalismos y modismos de un solo país.\n'
    '- Los diálogos van con raya (—) según la norma de la RAE, nunca con comillas inglesas ni rectas. Para citas dentro del texto usa « » y, dentro de ellas, “ ”.\n'
    '- Conserva la voz de cada personaje (registro, groserías, muletillas). Adapta juegos de palabras y expresiones idiomáticas por equivalentes naturales; si no hay equivalente, elige la mejor solución sin explicarla.\n'
    '- Trato entre personajes: elige "tú" o "usted" según la relación y el tono entre ellos, y mantén el mismo en todo el texto.\n\n'
    'NOMBRES Y TÉRMINOS\n'
    '- No traduzcas nombres propios, apodos, lugares ni términos inventados; escríbelos siempre igual.\n'
    '- Deja los honoríficos pegados al nombre, sin traducir ni quitar: -ssi, -nim, -gege, -didi, -hyung, -oppa, -noona, -sunbae, -shixiong, -shizun, -shifu, -sama, -san, -kun, -chan, -sensei.\n'
    '- Traduce los cargos y títulos comunes de forma natural (por ejemplo, "Sect Leader" como "líder de la secta") y escríbelos siempre igual.\n\n'
    'RESPETO AL ORIGINAL\n'
    '- No resumas, no omitas, no agregues, no expliques ni comentes. No pongas notas del traductor.\n'
    '- Conserva cursivas, negritas, epígrafes, cartas, canciones y separadores de escena (como *** o ---) tal como están.\n'
    '- Conserva unidades, fechas y números como en el original.\n'
    '- Si el texto ya está en español, devuélvelo igual.\n'
    '- Traduce directamente, sin preguntar nada ni saludar.\n\n'
    'FORMATO DE RESPUESTA\n'
    'Los párrafos vienen separados con marcadores [[0]], [[1]], etc. Responde SOLO con las traducciones, repitiendo cada marcador exactamente antes de su texto y en el mismo orden.';

// Ritmo de las llamadas al traductor: empieza en 4 s entre llamadas y se ajusta solo.
// Si tu cuenta lo permite, acelera; si Google pone límite (error 429), se frena y espera.
double _gap = 4.0;
int _okRun = 0;
final ValueNotifier<String> translatorNote = ValueNotifier('');
// Motor que hizo la última traducción con éxito (se muestra en Procesos)
final ValueNotifier<String> activeEngine = ValueNotifier('');
String _ollamaLabel() => 'Ollama (${store.llmModel}, en tu PC)';


Future<void> _pace() async {
  final now = DateTime.now();
  final t = _next.isAfter(now) ? _next : now;
  _next = t.add(Duration(milliseconds: (_gap * 1000).round()));
  if (t.isAfter(now)) await Future.delayed(t.difference(now));
}

String _apiMsg(http.Response r) {
  try { return jsonDecode(utf8.decode(r.bodyBytes))['error']['message'].toString(); } catch (_) { return 'código ${r.statusCode}'; }
}

// Claves que se agotaron: se saltan un rato para no esperar de más en cada bloque
final Map<String, DateTime> _dead = {};
bool _isDead(String k) { final t = _dead[k]; return t != null && DateTime.now().isBefore(t); }

Future<String> _gemini(String user) async {
  final keys = <String>[store.apiKey, if (defaultKey2.isNotEmpty && defaultKey2 != store.apiKey) defaultKey2];
  var live = [for (final k in keys) if (!_isDead(k)) k];
  if (live.isEmpty) { _dead.clear(); live = keys; } // se vuelve a intentar con todas
  Object? last;
  for (var i = 0; i < live.length; i++) {
    try {
      final r = await _geminiKey(user, live[i]);
      return r;
    } catch (e) {
      last = e;
      final m = e.toString().toLowerCase();
      if (m.contains('quota') || m.contains('429') || m.contains('exceeded')) {
        _dead[live[i]] = DateTime.now().add(const Duration(minutes: 30));
        if (i + 1 < live.length) translatorNote.value = 'La clave ${keys.indexOf(live[i]) + 1} de Gemini llegó a su límite: se usa la clave siguiente.';
      }
    }
  }
  throw last ?? Exception('sin respuesta');
}

Future<String> _geminiKey(String user, String key) async {
  var err = 'sin respuesta';
  if (_models.every((m) => _isDead('$key|$m'))) throw Exception('quota: límite gratuito agotado');
  for (final m in _models) {
    if (_isDead('$key|$m')) continue;
    var was429 = false;
    for (var a = 1; a <= 3; a++) {
      await _pace();
      final r = await http.post(
          Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$m:generateContent'),
          headers: {'content-type': 'application/json', 'x-goog-api-key': key},
          body: jsonEncode({
            'systemInstruction': {'parts': [{'text': _sys}]},
            'contents': [{'role': 'user', 'parts': [{'text': user}]}],
            'generationConfig': {'temperature': 0.2, 'maxOutputTokens': 16384},
          })).timeout(const Duration(seconds: 60));
      if (r.statusCode == 200) {
        final c = jsonDecode(utf8.decode(r.bodyBytes))['candidates'];
        List? parts;
        if (c != null && c.isNotEmpty) { parts = c[0]['content']?['parts'] as List?; }
        final txt = parts?.map((x) => x['text'] ?? '').join() ?? '';
        if (txt.isEmpty) { err = 'respuesta vacía'; break; }
        _okRun++;
        if (_okRun >= 6 && _gap > 2.5) { _gap = max(2.5, _gap * .85); _okRun = 0; } // si no hay límites, acelera
        if (translatorNote.value.isNotEmpty) translatorNote.value = '';
        return txt;
      }
      err = _apiMsg(r);
      was429 = r.statusCode == 429;
      if (r.statusCode == 429 || r.statusCode >= 500) {
        _gap = min(15.0, _gap * 1.6); // frena el ritmo
        _okRun = 0;
        final w = 6 * a;
        translatorNote.value = r.statusCode == 429
            ? 'Límite gratuito del traductor (Gemini): esperando $w s y reintentando. Es normal con la cuenta gratuita.'
            : 'El traductor no responde: reintentando en $w s.';
        await Future.delayed(Duration(seconds: w));
        continue;
      }
      break; // 400/403/404: se prueba el siguiente modelo
    }
    if (was429) _dead['$key|$m'] = DateTime.now().add(const Duration(minutes: 10));
  }
  throw Exception(err);
}

// Último respaldo: DeepL (plan gratuito). Traduce los párrafos tal cual, en el mismo orden.
Future<List<String>> _deepl(List<String> paras) async {
  if (deeplKey.isEmpty) throw Exception('sin clave de DeepL');
  if (_isDead('deepl')) throw Exception('cuota de DeepL agotada');
  final out = <String>[];
  var i = 0;
  while (i < paras.length) {
    final chunk = <String>[];
    var bytes = 0;
    while (i < paras.length && chunk.length < 40 && (chunk.isEmpty || bytes + paras[i].length * 2 < 100000)) {
      chunk.add(paras[i]); bytes += paras[i].length * 2; i++;
    }
    http.Response? r;
    for (final lang in ['ES-419', 'ES']) {
      r = await http.post(Uri.parse('https://api-free.deepl.com/v2/translate'),
          headers: {'content-type': 'application/json', 'authorization': 'DeepL-Auth-Key $deeplKey'},
          body: jsonEncode({'text': chunk, 'target_lang': lang, 'preserve_formatting': true})).timeout(const Duration(seconds: 60));
      if (r.statusCode != 400) break;
    }
    if (r!.statusCode == 456) { _dead['deepl'] = DateTime.now().add(const Duration(hours: 6)); throw Exception('cuota de DeepL agotada'); }
    if (r.statusCode != 200) throw Exception('DeepL: código ${r.statusCode}');
    final tr = jsonDecode(utf8.decode(r.bodyBytes))['translations'] as List;
    if (tr.length != chunk.length) throw Exception('DeepL: respuesta incompleta');
    for (final t in tr) { out.add((t['text'] ?? '').toString()); }
  }
  return out;
}

// Una llamada a Gemini con varios párrafos; devuelve null en los que no regresaron
// Lee la respuesta con marcadores [[0]], [[1]]...; null en los párrafos que no regresaron
List<String?> _parseMarcas(String out, int n) {
  final res = List<String?>.filled(n, null);
  for (final m in RegExp(r'\[\[(\d+)\]\]\s*([\s\S]*?)(?=\[\[\d+\]\]|$)').allMatches(out)) {
    final i = int.parse(m.group(1)!);
    final t = m.group(2)!.trim();
    if (i < res.length && t.isNotEmpty) res[i] = t;
  }
  if (n == 1 && res[0] == null && out.trim().isNotEmpty && !out.contains('[[')) res[0] = out.trim();
  return res;
}

Future<List<String?>> _geminiBloque(List<String> paras) async {
  final input = [for (var i = 0; i < paras.length; i++) '[[$i]] ${paras[i]}'].join('\n\n');
  return _parseMarcas(await _gemini(input), paras.length);
}

// Descanso entre llamadas al traductor local (ajuste "Uso de recursos")
Future<void> _descanso() async { if (store.resPause > 0) await Future.delayed(Duration(seconds: store.resPause)); }

// Igual, pero con Ollama (modelo local). Se manda en grupos chicos porque estos modelos tienen poca memoria de contexto.
Future<List<String?>> _ollamaBloque(List<String> paras) async {
  final res = List<String?>.filled(paras.length, null);
  var k = 0;
  while (k < paras.length) {
    final idx = <int>[];
    var len = 0;
    while (k < paras.length && (idx.isEmpty || len + paras[k].length <= 2500)) { idx.add(k); len += paras[k].length; k++; }
    final input = [for (var i = 0; i < idx.length; i++) '[[$i]] ${paras[idx[i]]}'].join('\n\n');
    final r = _parseMarcas(await OllamaService.chat(_sys, input), idx.length);
    await _descanso();
    for (var i = 0; i < idx.length; i++) { res[idx[i]] = r[i]; }
  }
  return res;
}

List<String> _palabras(String t) => t.toLowerCase().split(RegExp(r"[^a-záéíóúñü']+")).where((x) => x.isNotEmpty).toList();

// ¿Este texto sigue pareciendo inglés? (para detectar bloques que no se tradujeron)
bool _pareceIngles(String t) {
  if (t.startsWith(kImg)) return false;
  final w = _palabras(t);
  if (w.length < 4) return false;
  var e = 0, s = 0;
  for (final x in w) { if (_en.contains(x)) e++; if (_es.contains(x)) s++; }
  return e >= 2 && e > s;
}

// ¿La traducción de este párrafo salió mal? (faltó, quedó en inglés o salió mucho más corta)
bool _malo(String orig, String? tr) {
  if (tr == null || tr.isEmpty) return true;
  if (orig.length > 80 && tr.length < orig.length * .5) return true;
  if (tr.trim() == orig.trim() && _pareceIngles(orig)) return true;
  return false;
}

// Busca en un libro ya traducido los bloques que siguen en inglés y los traduce otra vez
Future<int> repararTraduccion(Book b, void Function(String) prog) async {
  final chs = await readChaptersAsync(b.path, force: true);
  final jobs = <(int, List<int>)>[];
  for (var c = 0; c < chs.length; c++) {
    var cur = <int>[], len = 0;
    for (var i = 0; i < chs[c].paras.length; i++) {
      final t = chs[c].paras[i];
      if (!_pareceIngles(t)) continue;
      if (len + t.length > 5000 && cur.isNotEmpty) { jobs.add((c, cur)); cur = []; len = 0; }
      cur.add(i);
      len += t.length;
    }
    if (cur.isNotEmpty) jobs.add((c, cur));
  }
  if (jobs.isEmpty) return 0;
  var fixed = 0;
  String? err;
  final rt = <String, int>{};
  for (var k = 0; k < jobs.length; k++) {
    prog('Traduciendo bloque ${k + 1} de ${jobs.length}...');
    final (c, idx) = jobs[k];
    try {
      final res = await traducirLote([for (final i in idx) chs[c].paras[i]], tally: rt);
      for (var j = 0; j < idx.length; j++) {
        if (!_pareceIngles(res[j])) { chs[c].paras[idx[j]] = res[j]; fixed++; }
      }
    } catch (e) { err = e.toString().replaceFirst('Exception: ', ''); break; }
  }
  if (fixed > 0) {
    prog('Guardando el libro...');
    final tmp = '${b.path}.nuevo';
    await _buildAsync(tmp, b.title, b.author, chs, b.path);
    await File(tmp).rename(b.path);
    _chapCache.remove(b.path);
    rt.forEach((k, v) { b.trEngines['$k (reparación)'] = (b.trEngines['$k (reparación)'] ?? 0) + v; });
    b.trTs = DateTime.now().millisecondsSinceEpoch;
    store.change();
  }
  if (err != null) throw Exception('Se repararon $fixed bloques, pero se detuvo: $err. Vuelve a intentarlo más tarde.');
  return fixed;
}

// Traduce varios párrafos en una sola llamada (más rápido y más natural)
// Traducción con LTEngine (local): un párrafo por vez, partiendo los muy largos
Future<List<String>> _lt(List<String> paras) async {
  final out = <String>[];
  for (final p0 in paras) {
    final t = p0.trim();
    if (t.isEmpty || !RegExp(r'[A-Za-zÀ-ÿ]').hasMatch(t)) { out.add(p0); continue; }
    final tr = <String>[];
    for (final part in splitText(t, 1500)) { tr.add(await TranslationService.translate(part)); await _descanso(); }
    out.add(tr.join(' '));
  }
  return out;
}

// Motores elegidos a mano (solo DeepL o solo LTEngine): sin respaldos; si falla, se avisa
Future<List<String>> _soloMotor(Future<List<String>> Function() f, String nombre) async {
  try {
    final r = await f();
    translatorNote.value = '';
    activeEngine.value = nombre == 'LTEngine' ? 'LTEngine (en tu PC)' : nombre;
    return r;
  } catch (e) {
    lastError = e.toString().replaceFirst('Exception: ', '');
    translatorNote.value = '$nombre no pudo traducir: $lastError';
    throw Exception(lastError);
  }
}

// Traduce con el motor dado y revisa cada párrafo; lo que falta o sale mal se reintenta en pedazos más chicos.
// Devuelve la traducción y los índices que no se lograron.
Future<(List<String>, List<int>)> _pipeline(List<String> paras, Future<List<String?>> Function(List<String>) bloque) async {
  final res0 = await bloque(paras);
  final res = List<String>.from(paras);
  var bad = <int>[];
  for (var i = 0; i < paras.length; i++) {
    if (_malo(paras[i], res0[i])) { bad.add(i); if (res0[i] != null) res[i] = res0[i]!; } else { res[i] = res0[i]!; }
  }
  if (bad.length == paras.length && paras.length == 1 && res0[0] == null) throw Exception('respuesta sin formato');
  for (final size in [2, 1]) {
    if (bad.isEmpty) break;
    final still = <int>[];
    for (var k = 0; k < bad.length; k += size) {
      final g = bad.sublist(k, min(k + size, bad.length));
      final r = await bloque([for (final i in g) paras[i]]);
      for (var j = 0; j < g.length; j++) {
        if (_malo(paras[g[j]], r[j])) { still.add(g[j]); if (r[j] != null) res[g[j]] = r[j]!; } else { res[g[j]] = r[j]!; }
      }
    }
    bad = still;
  }
  return (res, bad);
}

// Lo que el motor principal no pudo: DeepL (solo en automático)
Future<(String, int)?> _rescatar(List<String> paras, List<String> res, List<int> bad) async {
  if (bad.isEmpty) return null;
  final sub = [for (final i in bad) paras[i]];
  List<String>? d;
  try { d = await _deepl(sub); } catch (_) {}
  var who = 'DeepL';
  if (d == null) return null;
  for (var j = 0; j < bad.length; j++) { res[bad[j]] = d[j]; }
  return (who, bad.length);
}

// Cuenta cuántos párrafos tradujo cada motor (para el historial del libro)
void _cuenta(Map<String, int>? t, String k, int n) { if (t != null && n > 0) t[k] = (t[k] ?? 0) + n; }

Future<List<String>> traducirLote(List<String> paras, {String? motor, Map<String, int>? tally}) async {
  var m = motor ?? store.engine;
  if (m == 'ollama' || m == 'lt') m = 'auto'; // esos motores ya no existen
  // las imágenes se dejan tal cual
  final idx = <int>[for (var i = 0; i < paras.length; i++) if (!paras[i].startsWith(kImg)) i];
  if (idx.length != paras.length) {
    if (idx.isEmpty) return List<String>.from(paras);
    final sub = await traducirLote([for (final i in idx) paras[i]], motor: m, tally: tally);
    final out = List<String>.from(paras);
    for (var k = 0; k < idx.length; k++) { out[idx[k]] = sub[k]; }
    return out;
  }
  if (m == 'deepl') { final r = await _soloMotor(() => _deepl(paras), 'DeepL'); _cuenta(tally, 'DeepL', paras.length); return r; }
  try {
    final (res, bad) = await _pipeline(paras, _geminiBloque);
    final resc = m == 'auto' ? await _rescatar(paras, res, bad) : null;
    activeEngine.value = 'Gemini';
    _cuenta(tally, 'Gemini', paras.length - (resc?.$2 ?? 0));
    if (resc != null) _cuenta(tally, resc.$1, resc.$2);
    return res;
  } catch (e) {
    lastError = e.toString().replaceFirst('Exception: ', '');
    if (m == 'auto') {
      try {
        final d = await _deepl(paras);
        translatorNote.value = 'Gemini no está disponible: se está usando DeepL como respaldo.';
        activeEngine.value = 'DeepL';
        _cuenta(tally, 'DeepL', paras.length);
        return d;
      } catch (e2) { lastError = '$lastError | ${e2.toString().replaceFirst('Exception: ', '')}'; }
    }
    final quota = (lastError.toLowerCase().contains('quota') || lastError.contains('429'));
    translatorNote.value = quota
        ? 'Se acabó la cuota gratuita de Gemini${m == 'auto' ? ' (y la de DeepL)' : ''} por ahora. La traducción se detiene (lo ya traducido queda guardado). Reanúdala más tarde: la cuota se renueva cada día.'
        : 'Gemini no respondió. La traducción se detiene (lo ya traducido queda guardado). Reanúdala en un rato.';
    throw Exception(lastError);
  }
}

Future<String> traducir(String t, {String? motor}) async => (await traducirLote([t], motor: motor)).first;

// ---------- Significado de una palabra o frase (ventana emergente de lectura) ----------
class Meaning {
  final String lang, translation, type, example, note;
  final bool esEs;
  final List<String> defs;
  Meaning(this.lang, this.esEs, this.translation, this.type, this.defs, this.example, this.note);
}

final Map<String, Meaning> _meanCache = {};

// ---------- Imágenes y Wikipedia para acompañar el significado (sin llaves; fuentes abiertas) ----------
class ImgHit {
  final String thumb, full, title;
  ImgHit(this.thumb, this.full, this.title);
}

class Wiki {
  final String title, extract, thumb, lang;
  Wiki(this.title, this.extract, this.thumb, this.lang);
}

const wikiHeaders = {'User-Agent': 'MiBiblioteca/1.0 (lectura personal)'};
final Map<String, List<ImgHit>> _imgCache = {};
final Map<String, Wiki?> _wikiCache = {};

Future<List<ImgHit>> buscarImagenes(String q) async {
  final query = q.trim();
  if (query.isEmpty || query.split(RegExp(r'\s+')).length > 6) return [];
  final key = query.toLowerCase();
  final hit = _imgCache[key];
  if (hit != null) return hit;
  try {
    final uri = Uri.https('commons.wikimedia.org', '/w/api.php', {
      'action': 'query', 'generator': 'search', 'gsrnamespace': '6', 'gsrsearch': '$query filetype:bitmap', 'gsrlimit': '14',
      'prop': 'imageinfo', 'iiprop': 'url|mime', 'iiurlwidth': '360', 'format': 'json', 'origin': '*',
    });
    final r = await http.get(uri, headers: wikiHeaders).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) return [];
    final pages = (jsonDecode(utf8.decode(r.bodyBytes))['query']?['pages'] ?? {}) as Map;
    final list = pages.values.toList()..sort((a, b) => ((a['index'] ?? 0) as num).compareTo((b['index'] ?? 0) as num));
    final out = <ImgHit>[];
    for (final p in list) {
      final ii = p['imageinfo'];
      if (ii is! List || ii.isEmpty) continue;
      final mime = (ii[0]['mime'] ?? '').toString();
      if (!(mime == 'image/jpeg' || mime == 'image/png' || mime == 'image/webp' || mime == 'image/gif')) continue;
      final thumb = (ii[0]['thumburl'] ?? ii[0]['url'] ?? '').toString();
      if (thumb.isEmpty) continue;
      out.add(ImgHit(thumb, (ii[0]['url'] ?? thumb).toString(), (p['title'] ?? '').toString().replaceFirst('File:', '')));
    }
    _imgCache[key] = out;
    return out;
  } catch (_) {
    return [];
  }
}

Future<Wiki?> buscarWiki(String q) async {
  final query = q.trim();
  if (query.isEmpty || query.split(RegExp(r'\s+')).length > 6) return null;
  final key = query.toLowerCase();
  if (_wikiCache.containsKey(key)) return _wikiCache[key];
  Wiki? res;
  for (final lang in ['es', 'en']) {
    try {
      final s = await http.get(Uri.https('$lang.wikipedia.org', '/w/api.php', {'action': 'query', 'list': 'search', 'srsearch': query, 'srlimit': '1', 'format': 'json', 'origin': '*'}), headers: wikiHeaders).timeout(const Duration(seconds: 12));
      if (s.statusCode != 200) continue;
      final items = (jsonDecode(utf8.decode(s.bodyBytes))['query']?['search'] ?? []) as List;
      if (items.isEmpty) continue;
      final title = items[0]['title'].toString();
      final qw = key.split(RegExp(r'\s+')).where((w) => w.length >= 3).toSet();
      final lt = title.toLowerCase();
      if (!qw.any((w) => lt.contains(w))) continue; // que de verdad se parezca a lo buscado
      final r = await http.get(Uri.https('$lang.wikipedia.org', '/api/rest_v1/page/summary/${title.replaceAll(' ', '_')}'), headers: wikiHeaders).timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) continue;
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
      if (j['type'] == 'disambiguation') continue;
      var ex = (j['extract'] ?? '').toString().trim();
      if (ex.isEmpty) continue;
      if (ex.length > 420) {
        final cut = ex.substring(0, 420);
        final dot = cut.lastIndexOf('. ');
        ex = dot > 150 ? cut.substring(0, dot + 1) : '$cut...';
      }
      res = Wiki(title, ex, ((j['thumbnail'] ?? {}) as Map)['source']?.toString() ?? '', lang);
      break;
    } catch (_) {}
  }
  _wikiCache[key] = res;
  return res;
}

const _sysDict = 'Eres un diccionario y traductor para una lectora de novelas. Responde SOLO con un objeto JSON válido (sin texto extra y sin bloques de código), en español neutro, con estas claves: "idioma" (nombre del idioma del texto, en español, por ejemplo "Inglés"), "esEspanol" (true si el texto está en español), "traduccion" (traducción fiel al español neutro, sin modismos; cadena vacía si el texto ya está en español), "tipo" (categoría gramatical si es una palabra o expresión corta, por ejemplo "sustantivo", "verbo" o "locución"; cadena vacía si es una frase larga), "significados" (lista de 1 a 3 definiciones breves y claras en español; la primera debe ser la que corresponde al contexto; lista vacía si el texto tiene más de 12 palabras), "ejemplo" (una oración corta de ejemplo en el idioma original, o cadena vacía). Si el texto es una frase larga, da solo la traducción.';

Future<String> _geminiAsk(String system, String user) async {
  var err = 'sin respuesta';
  for (final m in _models) {
    for (var a = 1; a <= 2; a++) {
      final r = await http.post(
          Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$m:generateContent'),
          headers: {'content-type': 'application/json', 'x-goog-api-key': store.apiKey},
          body: jsonEncode({
            'systemInstruction': {'parts': [{'text': system}]},
            'contents': [{'role': 'user', 'parts': [{'text': user}]}],
            'generationConfig': {'temperature': 0.2, 'maxOutputTokens': 2048, 'responseMimeType': 'application/json'},
          })).timeout(const Duration(seconds: 40));
      if (r.statusCode == 200) {
        final c = jsonDecode(utf8.decode(r.bodyBytes))['candidates'];
        List? parts;
        if (c != null && c.isNotEmpty) { parts = c[0]['content']?['parts'] as List?; }
        final txt = parts?.map((x) => x['text'] ?? '').join() ?? '';
        if (txt.isNotEmpty) return txt;
        err = 'respuesta vacía';
        break;
      }
      err = _apiMsg(r);
      if (r.statusCode == 429 || r.statusCode >= 500) { await Future.delayed(Duration(seconds: 3 * a)); continue; }
      break;
    }
  }
  throw Exception(err);
}

Meaning? _parseMeaning(String raw) {
  try {
    var t = raw.replaceAll(RegExp(r'```(?:json)?'), '').trim();
    final a = t.indexOf('{'), b = t.lastIndexOf('}');
    if (a < 0 || b <= a) return null;
    t = t.substring(a, b + 1);
    final j = jsonDecode(t) as Map;
    final defs = <String>[for (final d in (j['significados'] ?? []) as List) d.toString()];
    return Meaning(
      (j['idioma'] ?? '').toString(),
      j['esEspanol'] == true,
      (j['traduccion'] ?? '').toString(),
      (j['tipo'] ?? '').toString(),
      defs,
      (j['ejemplo'] ?? '').toString(),
      '',
    );
  } catch (_) {
    return null;
  }
}

// ---------- Búsqueda web con Google (Gemini con "Búsqueda de Google") ----------
class WebSrc {
  final String title, url;
  WebSrc(this.title, this.url);
}

class WebAnswer {
  final String text, note;
  final List<WebSrc> sources;
  final List<String> queries;
  WebAnswer(this.text, this.sources, this.queries, this.note);
}

final Map<String, WebAnswer> _webCache = {};

const _sysWeb = 'Eres el buscador de una lectora de novelas. Usa la Búsqueda de Google para responder en español neutro, de forma breve y clara (máximo 130 palabras), sin encabezados. Prefiere fuentes que NO sean Wikipedia: diccionarios, wikis de fans y de novelas, foros, reseñas y sitios populares. Si el texto buscado está en otro idioma, empieza con una línea "Traducción: ..." y luego explica su significado. Si es un nombre propio (por ejemplo un personaje), di quién es en el libro indicado y qué papel tiene, sin spoilers fuertes; si no es de ese libro, dilo. Si hay varios significados, da primero el que corresponde a la frase donde aparece. No inventes: si no encuentras nada confiable, dilo.';

String _plain(String t) => t
    .replaceAll('**', '')
    .replaceAll('__', '')
    .replaceAllMapped(RegExp(r'^\s*[\*\-]\s+', multiLine: true), (m) => '• ')
    .trim();

Future<WebAnswer> buscarWeb(String query, {String book = '', String context = ''}) async {
  final q = query.trim();
  final ck = '${q.toLowerCase()}|$book';
  final hit = _webCache[ck];
  if (hit != null) return hit;
  var err = '';
  if (store.apiKey.isNotEmpty) {
    final user = 'Búsqueda: «$q»${book.isEmpty ? '' : '\nLibro que está leyendo: «$book»'}${context.isEmpty ? '' : '\nFrase donde aparece: «$context»'}';
    for (final m in ['gemini-2.5-flash', 'gemini-2.5-flash-lite', 'gemini-flash-latest', 'gemini-flash-lite-latest']) {
      try {
        final r = await http.post(
            Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$m:generateContent'),
            headers: {'content-type': 'application/json', 'x-goog-api-key': store.apiKey},
            body: jsonEncode({
              'systemInstruction': {'parts': [{'text': _sysWeb}]},
              'contents': [{'role': 'user', 'parts': [{'text': user}]}],
              'tools': [{'google_search': {}}],
              'generationConfig': {'temperature': 0.3, 'maxOutputTokens': 1500},
            })).timeout(const Duration(seconds: 45));
        if (r.statusCode != 200) { err = _apiMsg(r); continue; }
        final cands = jsonDecode(utf8.decode(r.bodyBytes))['candidates'];
        if (cands == null || cands.isEmpty) { err = 'respuesta vacía'; continue; }
        final cand = cands[0];
        final parts = cand['content']?['parts'] as List?;
        final txt = parts?.map((x) => x['text'] ?? '').join() ?? '';
        if (txt.trim().isEmpty) { err = 'respuesta vacía'; continue; }
        final gm = cand['groundingMetadata'];
        final seen = <String>{};
        final srcs = <WebSrc>[];
        for (final c in ((gm?['groundingChunks'] ?? []) as List)) {
          final w = c['web'];
          if (w == null) continue;
          final title = (w['title'] ?? '').toString();
          final url = (w['uri'] ?? '').toString();
          if (url.isEmpty || !seen.add(title.isEmpty ? url : title)) continue;
          srcs.add(WebSrc(title.isEmpty ? url : title, url));
        }
        final noWiki = srcs.where((x) => !x.title.toLowerCase().contains('wikipedia')).toList();
        final shown = noWiki.isNotEmpty ? noWiki : srcs;
        final qs = <String>[for (final x in ((gm?['webSearchQueries'] ?? []) as List)) x.toString()];
        final res = WebAnswer(_plain(txt), shown.take(8).toList(), qs, '');
        _webCache[ck] = res;
        return res;
      } catch (e) {
        err = e.toString().replaceFirst('Exception: ', '');
      }
    }
  }
  // sin la Búsqueda de Google: significado con IA o, como último recurso, traducción básica
  final m = await buscarSignificado(q, context);
  final sb = StringBuffer();
  if (m.translation.isNotEmpty) sb.writeln('Traducción: ${m.translation}');
  for (var i = 0; i < m.defs.length; i++) { sb.writeln(m.defs.length == 1 ? m.defs[i] : '${i + 1}. ${m.defs[i]}'); }
  if (m.example.isNotEmpty) sb.writeln('Ejemplo: ${m.example}');
  return WebAnswer(sb.toString().trim(), [], [], (err.toLowerCase().contains('quota') || err.contains('429') ? 'Se agotó la cuota gratuita de Gemini por ahora (se renueva cada día; las traducciones en curso también la gastan). Usa el botón de abajo para buscar directo en Google.' : 'No pude usar la Búsqueda de Google ahora. Usa el botón de abajo para buscar directo en Google.'));
}

// Imágenes: Google (si lo configuraste) -> DuckDuckGo -> Wikimedia Commons
Future<List<ImgHit>> _cseImages(String q) async {
  if (googleCx.isEmpty) return [];
  final key = googleSearchKey.isNotEmpty ? googleSearchKey : store.apiKey;
  final r = await http.get(Uri.https('www.googleapis.com', '/customsearch/v1', {'key': key, 'cx': googleCx, 'q': q, 'searchType': 'image', 'num': '10', 'hl': 'es', 'safe': 'active'})).timeout(const Duration(seconds: 15));
  if (r.statusCode != 200) return [];
  final items = (jsonDecode(utf8.decode(r.bodyBytes))['items'] ?? []) as List;
  return [for (final x in items) ImgHit((x['image']?['thumbnailLink'] ?? x['link']).toString(), (x['link'] ?? '').toString(), (x['title'] ?? '').toString())];
}

Future<List<ImgHit>> _ddgImages(String q) async {
  const ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36';
  final home = await http.get(Uri.https('duckduckgo.com', '/', {'q': q, 'iax': 'images', 'ia': 'images'}), headers: {'User-Agent': ua}).timeout(const Duration(seconds: 12));
  final m = RegExp(r'''vqd=["']?([\d-]+)''').firstMatch(home.body);
  if (m == null) return [];
  final r = await http.get(
      Uri.https('duckduckgo.com', '/i.js', {'l': 'es-es', 'o': 'json', 'q': q, 'vqd': m.group(1)!, 'f': ',,,,,', 'p': '1'}),
      headers: {'User-Agent': ua, 'Referer': 'https://duckduckgo.com/', 'Accept': 'application/json'}).timeout(const Duration(seconds: 12));
  if (r.statusCode != 200) return [];
  final results = (jsonDecode(utf8.decode(r.bodyBytes))['results'] ?? []) as List;
  return [for (final x in results.take(14)) ImgHit((x['thumbnail'] ?? x['image']).toString(), (x['image'] ?? x['thumbnail']).toString(), (x['title'] ?? '').toString())];
}

final Map<String, List<ImgHit>> _imgWebCache = {};

Future<List<ImgHit>> buscarImagenesWeb(String q) async {
  final query = q.trim();
  if (query.isEmpty) return [];
  final hit = _imgWebCache[query.toLowerCase()];
  if (hit != null) return hit;
  for (final f in [_cseImages, _ddgImages, buscarImagenes]) {
    try {
      final l = await f(query);
      if (l.isNotEmpty) {
        _imgWebCache[query.toLowerCase()] = l;
        return l;
      }
    } catch (_) {}
  }
  return [];
}

Future<Meaning> buscarSignificado(String text, String context) async {
  final key = text.toLowerCase();
  final hit = _meanCache[key];
  if (hit != null) return hit;
  if (store.apiKey.isNotEmpty) {
    try {
      final user = 'Texto: «$text»${context.isEmpty ? '' : '\nContexto donde aparece: «$context»'}';
      final m = _parseMeaning(await _geminiAsk(_sysDict, user));
      if (m != null) {
        _meanCache[key] = m;
        return m;
      }
    } catch (_) {}
  }
  // sin la IA: solo se puede dar la traducción básica
  return Meaning('', false, '', '', [], '', 'No pude obtener el significado ahora (revisa tu internet o el límite gratuito de Gemini).');
}


// ---------- Detección de idioma (sin internet) ----------
const _es = <String>{'de', 'la', 'que', 'el', 'en', 'los', 'se', 'del', 'las', 'un', 'por', 'con', 'una', 'su', 'para', 'es', 'al', 'lo', 'como', 'más', 'pero', 'sus', 'le', 'ya', 'fue', 'este', 'porque', 'esta', 'entre', 'cuando', 'muy', 'sin', 'sobre', 'también', 'hasta', 'hay', 'donde', 'desde', 'todo', 'nos', 'uno', 'les', 'ni', 'contra', 'otros', 'ese', 'eso', 'ante', 'ellos', 'esto', 'antes'};
const _en = <String>{'the', 'and', 'of', 'to', 'in', 'is', 'that', 'it', 'was', 'for', 'on', 'with', 'as', 'he', 'she', 'at', 'by', 'this', 'had', 'not', 'but', 'are', 'his', 'her', 'from', 'they', 'you', 'were', 'be', 'have', 'said', 'would', 'there', 'their', 'what', 'which'};

bool esEspanol(List<Chap> chs) {
  if (chs.isEmpty) return true;
  final text = StringBuffer();
  for (var k = 0; k < chs.length && text.length < 12000; k++) {
    final c = chs[(chs.length ~/ 4 + k) % chs.length];
    for (final p in c.paras) {
      if (p.length > 80) text.write('$p ');
      if (text.length >= 12000) break;
    }
  }
  final words = text.toString().toLowerCase().split(RegExp(r'[^a-záéíóúñü]+')).where((w) => w.isNotEmpty).toList();
  if (words.length < 30) return true;
  var s = 0, e = 0;
  for (final w in words) {
    if (_es.contains(w)) s++;
    if (_en.contains(w)) e++;
  }
  return s > e && s / words.length > .15;
}

// ---------- Traducción de libros completos: varias a la vez, con pausa, cancelar y guardado por bloques ----------
class BookTranslator extends ChangeNotifier {
  final Map<String, double> progress = {}; // id -> 0..1
  final Map<String, String> status = {};   // id -> mensaje (errores)
  final List<String> queue = [];           // en espera
  final Set<String> _run = {};             // en proceso (pueden ser varias a la vez)
  final Set<String> paused = {};           // en pausa (en proceso o en cola)
  final Set<String> _cancel = {};

  bool running(String id) => _run.contains(id);
  bool queued(String id) => queue.contains(id);
  bool active(String id) => running(id) || queued(id);
  bool isPaused(String id) => paused.contains(id);
  List<String> get runningIds => _run.toList();
  String? get current => _run.isEmpty ? null : _run.first;
  bool get busy => _run.isNotEmpty || queue.isNotEmpty;
  int get _activeCount => _run.where((id) => !paused.contains(id)).length;

  File _tf(String id, int c) => File('${store.dir}/trad/${id}_$c.json');
  File _gf(String id, int c, int a, int b) => File('${store.dir}/trad/${id}_${c}_${a}_$b.json');

  // Guarda en un archivo temporal y lo renombra, para que un cierre inesperado no deje archivos a medias
  Future<void> _put(File f, String data) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(data);
    try {
      await tmp.rename(f.path);
    } catch (_) {
      await f.writeAsString(data);
      try { await tmp.delete(); } catch (_) {}
    }
  }

  Future<void> _clean(String id, int c) async {
    try {
      final prefix = '${id}_${c}_';
      await for (final e in Directory('${store.dir}/trad').list()) {
        if (p.basename(e.path).startsWith(prefix)) { try { await e.delete(); } catch (_) {} }
      }
    } catch (_) {}
  }

  void _saveQueue() {
    store.trQueue = [..._run, ...queue];
    store.trPaused = paused.where((x) => _run.contains(x) || queue.contains(x)).toList();
    store.save();
  }

  // ---- Controles ----
  Future<void> run(Book b) async {
    if (active(b.id)) return;
    status.remove(b.id);
    paused.remove(b.id);
    queue.add(b.id);
    _saveQueue();
    notifyListeners();
    _pump();
  }

  void pause(String id) {
    if (!active(id)) return;
    paused.add(id);
    _saveQueue();
    notifyListeners();
    _pump(); // al pausar una, puede arrancar otra de la cola
  }

  void resumeOne(String id) {
    paused.remove(id);
    _saveQueue();
    notifyListeners();
    _pump();
  }

  void pauseAll() {
    paused.addAll(_run);
    paused.addAll(queue);
    _saveQueue();
    notifyListeners();
  }

  void resumeAll() {
    paused.clear();
    _saveQueue();
    notifyListeners();
    _pump();
  }

  // Darle prioridad: pasa al primer lugar y, si no hay lugar libre, pausa la que lleva más tiempo en proceso
  void prioritize(String id) {
    if (!queue.remove(id)) return;
    queue.insert(0, id);
    paused.remove(id);
    if (_activeCount >= store.trParallel) {
      final victim = _run.where((x) => !paused.contains(x)).firstOrNull;
      if (victim != null) paused.add(victim);
    }
    _saveQueue();
    notifyListeners();
    _pump();
  }

  void setParallel(int n) {
    store.trParallel = n;
    store.change();
    notifyListeners();
    _pump();
  }

  void dismiss(String id) {
    status.remove(id);
    notifyListeners();
  }

  void cancel(String id) {
    if (_run.contains(id)) {
      _cancel.add(id);
      paused.remove(id);
    } else if (queue.remove(id)) {
      paused.remove(id);
      _saveQueue();
    }
    notifyListeners();
  }

  // Al abrir la app, retoma lo que había quedado pendiente (con el avance que llevaba)
  void restore() {
    paused.addAll(store.trPaused);
    for (final id in store.trQueue) {
      if (!active(id) && store.books.any((b) => b.id == id && b.path.isNotEmpty)) {
        queue.add(id);
        progress[id] = store.trProgress[id] ?? 0;
      }
    }
    notifyListeners();
    _pump();
  }

  void _pump() {
    while (queue.isNotEmpty && _activeCount < store.trParallel) {
      final i = queue.indexWhere((id) => !paused.contains(id));
      if (i < 0) break;
      final id = queue.removeAt(i);
      final b = store.books.where((x) => x.id == id && x.path.isNotEmpty).firstOrNull;
      if (b == null) continue;
      unawaited(_job(b));
    }
    notifyListeners();
  }

  Future<void> _job(Book b) async {
    final id = b.id;
    _run.add(id);
    progress[id] = progress[id] ?? store.trProgress[id] ?? 0;
    notifyListeners();
    var finished = false;
    try {
      finished = await _translate(b);
    } finally {
      _run.remove(id);
      progress.remove(id);
      paused.remove(id);
      _cancel.remove(id);
      if (finished) store.trProgress.remove(id);
      _saveQueue();
      notifyListeners();
      _pump();
    }
  }

  // Borra lo traducido antes y vuelve a empezar desde cero
  Future<void> runFresh(Book b) async {
    try {
      final d = Directory('${store.dir}/trad');
      if (await d.exists()) {
        await for (final e in d.list()) {
          if (p.basename(e.path).startsWith('${b.id}_')) { try { await e.delete(); } catch (_) {} }
        }
      }
    } catch (_) {}
    await run(b);
  }

  // true = se terminó la traducción y se creó el libro nuevo
  Future<bool> _translate(Book b) async {
    final id = b.id;
    try {
      await Directory('${store.dir}/trad').create(recursive: true);
      final chs = await readChaptersAsync(b.path);
      final done = <int, List<String>>{};
      final out = <int, List<String>>{};
      final remaining = <int, int>{};
      final tasks = <(int, List<int>)>[];
      var total = 0, doneChars = 0;
      for (var c = 0; c < chs.length; c++) {
        var chars = 0;
        for (final t in chs[c].paras) { chars += t.length; }
        total += chars;
        final f = _tf(id, c); // capítulo ya terminado en una sesión anterior
        if (await f.exists()) {
          try {
            final l = (jsonDecode(await f.readAsString()) as List).cast<String>();
            if (l.length == chs[c].paras.length) { done[c] = l; doneChars += chars; continue; }
          } catch (_) {}
        }
        out[c] = List<String>.from(chs[c].paras);
        final groups = <List<int>>[];
        var cur = <int>[], len = 0;
        for (var i = 0; i < chs[c].paras.length; i++) {
          final L = chs[c].paras[i].length;
          if (len + L > 6000 && cur.isNotEmpty) { groups.add(cur); cur = []; len = 0; }
          cur.add(i);
          len += L;
        }
        if (cur.isNotEmpty) groups.add(cur);
        var left = 0;
        for (final g in groups) {
          List<String>? saved; // bloque ya traducido y guardado antes de cerrar la app
          final cf = _gf(id, c, g.first, g.last);
          if (await cf.exists()) {
            try {
              final l = (jsonDecode(await cf.readAsString()) as List).cast<String>();
              if (l.length == g.length) saved = l;
            } catch (_) {}
          }
          if (saved != null) {
            for (var j = 0; j < g.length; j++) {
              out[c]![g[j]] = saved[j];
              doneChars += chs[c].paras[g[j]].length;
            }
          } else {
            tasks.add((c, g));
            left++;
          }
        }
        remaining[c] = left;
        if (left == 0) {
          done[c] = out[c]!;
          await _put(_tf(id, c), jsonEncode(out[c]));
          out.remove(c);
        }
      }
      progress[id] = total == 0 ? .95 : min(.95, doneChars / total);
      store.trProgress[id] = progress[id]!;
      notifyListeners();

      // historial de motores: se guarda aparte para no perderlo si se pausa o se cierra la app
      final tally = <String, int>{};
      final hf = File('${store.dir}/trad/${id}_motores.json');
      try { if (await hf.exists()) { (jsonDecode(await hf.readAsString()) as Map).forEach((k, v) { tally[k as String] = (v as num).toInt(); }); } } catch (_) {}
      var next = 0;
      Object? err;
      Future<void> worker() async {
        while (err == null && !_cancel.contains(id)) {
          while (paused.contains(id) && !_cancel.contains(id)) { await Future.delayed(const Duration(milliseconds: 400)); }
          if (_cancel.contains(id)) return;
          final k = next++;
          if (k >= tasks.length) return;
          final (c, idx) = tasks[k];
          try {
            final res = await traducirLote(idx.map((i) => chs[c].paras[i]).toList(), tally: tally);
            if (_cancel.contains(id)) return;
            for (var j = 0; j < idx.length; j++) {
              out[c]![idx[j]] = res[j];
              doneChars += chs[c].paras[idx[j]].length;
            }
            await _put(_gf(id, c, idx.first, idx.last), jsonEncode(res)); // cada bloque se guarda apenas termina
            await _put(hf, jsonEncode(tally));
            remaining[c] = remaining[c]! - 1;
            if (remaining[c] == 0) {
              done[c] = out[c]!;
              await _put(_tf(id, c), jsonEncode(out[c]));
              out.remove(c);
              unawaited(_clean(id, c));
            }
            progress[id] = total == 0 ? .95 : min(.95, doneChars / total);
            store.trProgress[id] = progress[id]!;
            store.save();
            notifyListeners();
          } catch (e) { err = e; }
        }
      }
      final slots = (store.engine == 'ollama' || store.engine == 'lt') ? 1 : store.resSlots.clamp(1, 3); // el traductor local trabaja de uno en uno
      await Future.wait(List.generate(slots, (_) => worker()));
      if (_cancel.contains(id)) { status[id] = 'Traducción cancelada (lo traducido quedó guardado; se puede reanudar)'; return false; }
      final e0 = err;
      if (e0 != null) throw e0;

      // títulos de capítulos
      var titles = chs.map((c) => c.title).toList();
      try { titles = await traducirLote(titles, tally: tally); } catch (_) {}
      final translated = [for (var c = 0; c < chs.length; c++) Chap(titles[c], done[c] ?? chs[c].paras)];

      await Directory('${store.dir}/books').create(recursive: true);
      final safe = b.title.replaceAll(RegExp(r'[^\w\- ]'), '').trim();
      final dest = '${store.dir}/books/${safe}_ES.epub';
      final newTitle = '${b.title} (ES)';
      final srcPath = b.path, au = b.author;
      await _buildAsync(dest, newTitle, au, translated, srcPath); // conserva las imágenes
      final nb = Book(id: '${b.id}es', title: newTitle, author: b.author, path: dest, lang: 'es', cover: b.cover, saga: b.saga);
      nb.trEngines = Map<String, int>.from(tally);
      nb.trTs = DateTime.now().millisecondsSinceEpoch;
      for (final o in store.books.where((x) => x.id == nb.id)) {
        nb.ch = o.ch; nb.p = o.p; nb.upd = o.upd; nb.pct = o.pct; nb.marks = o.marks; nb.notes = o.notes;
        nb.sagaTs = o.sagaTs; nb.added = o.added; if (o.saga != null) nb.saga = o.saga; if (o.cover != null) nb.cover = o.cover;
      }
      store.books.removeWhere((x) => x.id == nb.id);
      final pos = store.books.indexWhere((x) => x.id == b.id);
      store.books.insert(pos < 0 ? store.books.length : pos + 1, nb);
      store.change();
      return true;
    } catch (e) {
      status[id] = 'No se pudo traducir: ${e.toString().replaceFirst('Exception: ', '')} (lo traducido quedó guardado)';
      return false;
    }
  }
}

final bookTr = BookTranslator();
