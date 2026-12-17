import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as imglib;
import 'secrets.dart';
import 'store.dart';

// Sincroniza notas, progreso y listas, y ENVIA libros de un dispositivo a otro solo cuando se piden.
// Los archivos pasan por Firebase de forma temporal y se borran en cuanto el otro dispositivo los recibe.
class SyncService extends ChangeNotifier {
  String status = '';
  bool syncing = false, ok = false;
  Timer? _debounce, _periodic, _tick;
  int _n = 0;
  bool _busyTick = false;
  final Map<String, double> downloading = {}; // sid -> 0..1 (recibiendo)
  final Set<String> sending = {};
  final Map<String, double> uploading = {}; // sid -> 0..1 (subiendo a la nube)
  final Set<String> _stopUp = {};
  bool _autoBusy = false;
  final Set<String> _stopRecv = {}, _stopSend = {};
  final Map<String, DateTime> _retryAt = {};

  static const _chunk = 700000;
  static const _maxBook = 300 * 1024 * 1024; // 300 MB
  static const cloudLimit = 1000 * 1024 * 1024; // el plan gratuito de Firestore da 1 GiB en total

  bool get enabled => fbProject.isNotEmpty && fbApiKey.isNotEmpty && syncCode.length >= 20;
  String get _base => 'https://firestore.googleapis.com/v1/projects/$fbProject/databases/(default)/documents/sync/$syncCode';
  String get _files => 'https://firestore.googleapis.com/v1/projects/$fbProject/databases/(default)/documents/files';
  Map<String, String> get _json => {'content-type': 'application/json'};

  void start() {
    if (!enabled) { status = 'Sincronización sin configurar'; return; }
    sync();
    _periodic = Timer.periodic(const Duration(minutes: 3), (_) => sync());
    _tick = Timer.periodic(const Duration(seconds: 10), (_) => _onTick());
  }

  void kick() { sync(); _onTick(); }

  // Después de un cambio, sincroniza en unos segundos (como máximo una vez cada 15 s)
  void schedule() {
    if (!enabled || (_debounce?.isActive ?? false)) return;
    _debounce = Timer(const Duration(seconds: 15), sync);
  }

  String _msg(http.Response r) {
    try { return jsonDecode(utf8.decode(r.bodyBytes))['error']['message'].toString(); } catch (_) { return 'código ${r.statusCode}'; }
  }

  // ---------- Notas, progreso y listas ----------
  Future<void> sync() async {
    if (!enabled || syncing) return;
    syncing = true;
    status = 'Sincronizando...';
    notifyListeners();
    try {
      final g = await http.get(Uri.parse('$_base?key=$fbApiKey')).timeout(const Duration(seconds: 20));
      if (g.statusCode == 200) {
        final s = jsonDecode(utf8.decode(g.bodyBytes))['fields']?['data']?['stringValue'];
        if (s is String && s.isNotEmpty) store.mergeRemote(jsonDecode(s));
      } else if (g.statusCode != 404) {
        throw Exception(_msg(g));
      }
      store.detectImageChanges();
      await _imagesDown();
      final body = jsonEncode({'fields': {'data': {'stringValue': jsonEncode(store.syncJson())}}});
      final p = await http.patch(Uri.parse('$_base?key=$fbApiKey&updateMask.fieldPaths=data'), headers: _json, body: body).timeout(const Duration(seconds: 20));
      if (p.statusCode != 200) throw Exception(_msg(p));
      try { await _imagesUp(); } catch (_) {}
      ok = true;
      final n = DateTime.now();
      status = 'Sincronizado ${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
    } catch (e) {
      ok = false;
      status = (e is SocketException || e is TimeoutException || e is http.ClientException)
          ? 'Sin conexión (se reintentará)'
          : 'Error de sincronización: ${e.toString().replaceFirst('Exception: ', '')}';
    }
    syncing = false;
    notifyListeners();
  }

  // ---------- Imágenes (portadas, listas, historial) ----------
  String _imgId(String key) => '$syncCode-i-${base64Url.encode(utf8.encode(key)).replaceAll('=', '')}';

  Future<void> _imagesDown() async {
    var changed = false;
    for (final e in store.imgRemote.entries.toList()) {
      final k = e.key, rts = e.value;
      if (rts <= (store.imgTs[k] ?? 0) || !store.hasImageSlot(k)) continue;
      try {
        final bytes = await _getChunk(_imgId(k));
        if (bytes == null) continue;
        final d = Directory('${store.dir}/covers');
        if (!d.existsSync()) d.createSync(recursive: true);
        final dest = '${d.path}/sync_${rts}_${k.hashCode.toUnsigned(32).toRadixString(36)}.jpg';
        await File(dest).writeAsBytes(bytes);
        store.setImage(k, dest);
        store.imgSeen[k] = dest;
        store.imgTs[k] = rts;
        store.imgUp[k] = rts;
        changed = true;
      } catch (_) {}
    }
    if (changed) { store.refresh(); await store.save(); }
  }

  Future<void> _imagesUp() async {
    final entries = store.imageEntries();
    var n = 0;
    for (final e in store.imgTs.entries.toList()) {
      final k = e.key, ts = e.value;
      if ((store.imgUp[k] ?? 0) >= ts || n >= 20) continue;
      final p = entries[k];
      if (p == null) continue;
      final thumb = await makeThumb(await File(p).readAsBytes());
      if (thumb == null) continue;
      await _putChunk(_imgId(k), thumb);
      store.imgUp[k] = ts;
      n++;
    }
    if (n > 0) await store.save();
  }

  // ---------- Acceso a documentos temporales ----------
  Future<String?> _getString(String id) async {
    final r = await http.get(Uri.parse('$_files/$id?key=$fbApiKey')).timeout(const Duration(seconds: 20));
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) throw Exception(_msg(r));
    final v = jsonDecode(utf8.decode(r.bodyBytes))['fields']?['d']?['stringValue'];
    return v is String ? v : null;
  }

  Future<void> _putString(String id, String v) async {
    final r = await http.patch(Uri.parse('$_files/$id?key=$fbApiKey&updateMask.fieldPaths=d'),
        headers: _json, body: jsonEncode({'fields': {'d': {'stringValue': v}}})).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw Exception(_msg(r));
  }

  Future<void> _putChunk(String id, List<int> bytes) async {
    for (var a = 1; a <= 3; a++) {
      try {
        final r = await http.patch(Uri.parse('$_files/$id?key=$fbApiKey&updateMask.fieldPaths=d'),
            headers: _json, body: jsonEncode({'fields': {'d': {'bytesValue': base64Encode(bytes)}}})).timeout(const Duration(seconds: 60));
        if (r.statusCode == 200) return;
        if (a == 3) throw Exception(_msg(r));
      } catch (e) {
        if (a == 3) rethrow;
      }
      await Future.delayed(Duration(seconds: 2 * a));
    }
  }

  Future<List<int>?> _getChunk(String id) async {
    final r = await http.get(Uri.parse('$_files/$id?key=$fbApiKey')).timeout(const Duration(seconds: 60));
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) throw Exception(_msg(r));
    final v = jsonDecode(utf8.decode(r.bodyBytes))['fields']?['d']?['bytesValue'];
    return v is String ? base64Decode(v) : null;
  }

  Future<void> _delete(String id) async {
    try { await http.delete(Uri.parse('$_files/$id?key=$fbApiKey')).timeout(const Duration(seconds: 20)); } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> _getInbox() async {
    final s = await _getString('$syncCode-inbox');
    if (s == null || s.isEmpty) return [];
    return (jsonDecode(s) as List).map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<void> _putInbox(List<Map<String, dynamic>> l) => _putString('$syncCode-inbox', jsonEncode(l));

  Future<Map<String, dynamic>?> _getMeta(String sid) async {
    final s = await _getString('$syncCode-$sid-m');
    return s == null ? null : Map<String, dynamic>.from(jsonDecode(s));
  }

  // Borra de la nube todo lo que se usó para enviar el libro
  Future<void> _cleanup(String sid, int n, bool cover) async {
    for (var i = 0; i < n; i++) { await _delete('$syncCode-$sid-$i'); }
    if (cover) await _delete('$syncCode-$sid-c');
    await _delete('$syncCode-$sid-m');
  }

  // ---------- Pedir un libro a otro dispositivo ----------
  Future<void> request(Book b) async {
    if (store.inCloud(b.sid)) { unawaited(downloadCloud(b)); return; }
    final holders = store.holdersOf(b.sid);
    if (holders.isEmpty) throw Exception('Ningún dispositivo tiene este libro ahora');
    final from = holders.first;
    final inbox = await _getInbox();
    inbox.removeWhere((r) => r['sid'] == b.sid && r['to'] == store.deviceId);
    inbox.add({'sid': b.sid, 'to': store.deviceId, 'from': from, 'ts': DateTime.now().millisecondsSinceEpoch});
    await _putInbox(inbox);
    store.pending[b.sid] = from;
    store.change();
    notifyListeners();
  }

  void cancelSend(String sid) { if (sending.contains(sid)) _stopSend.add(sid); }

  Future<void> cancel(Book b) async {
    if (downloading.containsKey(b.sid)) _stopRecv.add(b.sid);
    store.pending.remove(b.sid);
    store.change();
    notifyListeners();
    try {
      final inbox = await _getInbox();
      inbox.removeWhere((r) => r['sid'] == b.sid && r['to'] == store.deviceId);
      await _putInbox(inbox);
      final m = await _getMeta(b.sid);
      if (m != null && m['to'] == store.deviceId) unawaited(_cleanup(b.sid, ((m['n'] ?? 0) as num).toInt(), m['cover'] == true));
    } catch (_) {}
  }

  Future<void> _onTick() async {
    if (!enabled || _busyTick) return;
    _busyTick = true;
    _n++;
    try {
      if (store.pending.isNotEmpty) await _checkPending();
      if (_n % 3 == 0) await _serve();
      if (_n % 3 == 1) await autoUpload();
    } catch (_) {
    } finally {
      _busyTick = false;
    }
  }

  // Lado que RECIBE: revisa si el otro dispositivo ya envió el libro
  Future<void> _checkPending() async {
    for (final sid in List<String>.of(store.pending.keys)) {
      final b = store.books.where((x) => x.sid == sid).firstOrNull;
      if (b == null || b.path.isNotEmpty) { store.pending.remove(sid); store.change(); continue; }
      final retry = _retryAt[sid];
      if (retry != null && DateTime.now().isBefore(retry)) continue;
      final m = await _getMeta(sid);
      if (m == null) {
        // si el pedido se perdió por una carrera entre dispositivos, se vuelve a poner
        final inbox = await _getInbox();
        if (!inbox.any((r) => r['sid'] == sid && r['to'] == store.deviceId)) {
          inbox.add({'sid': sid, 'to': store.deviceId, 'from': store.pending[sid], 'ts': DateTime.now().millisecondsSinceEpoch});
          await _putInbox(inbox);
        }
        continue;
      }
      if (m['to'] != store.deviceId) continue;
      if (m['status'] == 'error') {
        store.pending.remove(sid);
        store.change();
        status = 'No se pudo enviar "${b.title}": ${m['msg']}';
        notifyListeners();
        await _delete('$syncCode-$sid-m');
        continue;
      }
      if (m['status'] == 'ready') {
        await _receive(b, m);
        if (b.path.isEmpty) _retryAt[sid] = DateTime.now().add(const Duration(seconds: 60));
      }
    }
  }

  Future<void> _receive(Book b, Map<String, dynamic> m, {String? pre, bool clean = true}) async {
    final sid = b.sid;
    final base = pre ?? '$syncCode-$sid';
    final n = (m['n'] as num).toInt();
    final size = (m['size'] as num).toInt();
    downloading[sid] = 0;
    notifyListeners();
    IOSink? sink;
    String? path;
    try {
      await Directory('${store.dir}/books').create(recursive: true);
      final safe = b.title.replaceAll(RegExp(r'[^\w\- ]'), '').trim();
      path = '${store.dir}/books/${safe.isEmpty ? 'libro' : safe}_$sid.epub';
      sink = File(path).openWrite();
      for (var i = 0; i < n; i += 3) { // de 3 en 3, escribiendo directo al disco
        final idx = [for (var k = i; k < n && k < i + 3; k++) k];
        if (_stopRecv.remove(sid)) throw Exception('Cancelado');
        final parts = await Future.wait(idx.map((k) => _getChunk('$base-$k')));
        for (final c in parts) {
          if (c == null) throw Exception('Faltan partes del libro');
          sink.add(c);
        }
        downloading[sid] = (idx.last + 1) / n;
        status = 'Recibiendo "${b.title}"';
        notifyListeners();
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (await File(path).length() != size) throw Exception('La descarga quedó incompleta');
      if (m['cover'] == true) {
        try {
          final cv = await _getChunk('$base-c');
          if (cv != null) {
            await Directory('${store.dir}/covers').create(recursive: true);
            final cp = '${store.dir}/covers/${b.id}.img';
            await File(cp).writeAsBytes(cv);
            b.cover = cp;
          }
        } catch (_) {}
      }
      b.path = path;
      b.cloudSize = size;
      store.pending.remove(sid);
      downloading.remove(sid);
      store.change();
      status = 'Recibido "${b.title}"';
      notifyListeners();
      if (clean) unawaited(_cleanup(sid, n, m['cover'] == true)); // el envío entre dispositivos se borra de la nube; la copia de la biblioteca se queda
    } catch (e) {
      try { await sink?.close(); } catch (_) {}
      if (path != null) { try { await File(path).delete(); } catch (_) {} }
      downloading.remove(sid);
      final em = e.toString().replaceFirst('Exception: ', '');
      status = em == 'Cancelado' ? 'Recepción cancelada' : 'No se pudo recibir "${b.title}": $em';
      notifyListeners();
    }
  }

  // ---------- Biblioteca en la nube (los libros se quedan guardados y se bajan desde cualquier dispositivo) ----------
  String _lib(String sid) => '$syncCode-lib-$sid';

  Future<void> downloadCloud(Book b) async {
    final c = store.cloud[b.sid];
    if (c == null || c['del'] == true || b.path.isNotEmpty || downloading.containsKey(b.sid)) return;
    store.pending.remove(b.sid);
    await _receive(b, c, pre: _lib(b.sid), clean: false);
  }

  void cancelUpload(String sid) { if (uploading.containsKey(sid)) _stopUp.add(sid); }

  // Sube (o actualiza) la copia del libro en la nube
  Future<void> uploadCloud(Book b) async {
    if (!enabled || b.path.isEmpty || b.load < 1 || uploading.containsKey(b.sid)) return;
    final f = File(b.path);
    if (!await f.exists()) return;
    final total = await f.length();
    if (total > _maxBook) { status = '"${b.title}" pesa más de 300 MB: no se sube'; notifyListeners(); return; }
    final old = store.cloud[b.sid];
    final oldBytes = (old != null && old['del'] != true) ? ((old['size'] ?? 0) as num).toInt() : 0;
    if (store.cloudBytes - oldBytes + total > cloudLimit) { status = 'No hay espacio en la nube para "${b.title}" (límite gratuito: 1 GB)'; notifyListeners(); return; }
    uploading[b.sid] = 0;
    notifyListeners();
    RandomAccessFile? raf;
    try {
      raf = await f.open();
      final n = (total / _chunk).ceil();
      final inflight = <Future<void>>[];
      for (var i = 0; i < n; i++) {
        if (_stopUp.remove(b.sid)) { await Future.wait(inflight); throw Exception('Cancelado'); }
        await raf.setPosition(i * _chunk);
        final bytes = await raf.read(min(_chunk, total - i * _chunk));
        inflight.add(_putChunk('${_lib(b.sid)}-$i', bytes));
        if (inflight.length >= 3) { await Future.wait(inflight); inflight.clear(); }
        uploading[b.sid] = (i + 1) / n;
        status = 'Subiendo "${b.title}" a la nube (${i + 1}/$n)';
        notifyListeners();
      }
      await Future.wait(inflight);
      var cover = false;
      if (b.cover != null && File(b.cover!).existsSync() && File(b.cover!).lengthSync() <= _chunk) {
        await _putChunk('${_lib(b.sid)}-c', await File(b.cover!).readAsBytes());
        cover = true;
      }
      // si la copia anterior tenía más partes, se borran las que sobran
      final oldN = old == null ? 0 : ((old['n'] ?? 0) as num).toInt();
      for (var i = n; i < oldN; i++) { await _delete('${_lib(b.sid)}-$i'); }
      store.cloud[b.sid] = {'n': n, 'size': total, 'cover': cover, 'ts': DateTime.now().millisecondsSinceEpoch};
      store.change();
      status = '"${b.title}" quedó guardado en la nube';
      schedule();
    } catch (e) {
      final em = e.toString().replaceFirst('Exception: ', '');
      status = em == 'Cancelado' ? 'Subida cancelada' : 'No se pudo subir "${b.title}": $em';
    } finally {
      try { await raf?.close(); } catch (_) {}
      uploading.remove(b.sid);
      notifyListeners();
    }
  }

  // Quita la copia de la nube (el libro de tus dispositivos no se toca)
  Future<void> removeCloud(String sid) async {
    final c = store.cloud[sid];
    if (c == null) return;
    final n = ((c['n'] ?? 0) as num).toInt();
    store.cloud[sid] = {'del': true, 'ts': DateTime.now().millisecondsSinceEpoch};
    store.change();
    for (var i = 0; i < n; i++) { await _delete('${_lib(sid)}-$i'); }
    await _delete('${_lib(sid)}-c');
    schedule();
  }

  // Sube de a un libro los que todavía no están en la nube (si está activada la subida automática)
  final Set<String> _autoSkip = {};

  // Aviso de espacio: se calcula cuánto ocupa la nube y cuánto falta por subir
  String? spaceWarn;
  Future<void> _checkSpace() async {
    try {
      var pend = 0;
      for (final b in store.books) {
        if (b.path.isEmpty || b.load < 1 || store.cloud[b.sid] != null) continue;
        try {
          final f = File(b.path);
          if (await f.exists()) { final l = await f.length(); if (l <= _maxBook) pend += l; }
        } catch (_) {}
      }
      final used = store.cloudBytes;
      String? w;
      String mb(num v) => (v / 1048576).round().toString();
      if (used + pend > cloudLimit) {
        w = 'Tus libros ya no caben en la nube: ocupan ${mb(used + pend)} MB y el límite gratis es ${mb(cloudLimit)} MB. Quita algunos libros de la nube (menú de cada libro) para hacer espacio.';
      } else if (used + pend >= cloudLimit * .85) {
        w = 'La nube se está llenando: ${mb(used + pend)} MB de ${mb(cloudLimit)} MB contando los libros que faltan por subir.';
      }
      if (w != spaceWarn) { spaceWarn = w; notifyListeners(); }
    } catch (_) {}
  }
  Future<void> autoUpload() async {
    if (!enabled) return;
    await _checkSpace();
    if (_autoBusy || uploading.isNotEmpty) return;
    _autoBusy = true;
    try {
      final b = store.books.where((x) => x.path.isNotEmpty && x.load >= 1 && store.cloud[x.sid] == null && !_autoSkip.contains(x.sid)).firstOrNull;
      if (b != null) {
        await uploadCloud(b);
        if (store.cloud[b.sid] == null) _autoSkip.add(b.sid); // si falló (muy grande, sin espacio, sin internet), no se reintenta sin parar; se vuelve a intentar al reiniciar la app
      }
    } finally { _autoBusy = false; }
  }

  // Lado que ENVIA: atiende los pedidos dirigidos a este dispositivo
  Future<void> _serve() async {
    final inbox = await _getInbox();
    final mine = inbox.where((r) => r['from'] == store.deviceId && r['to'] != store.deviceId).toList();
    for (final r in mine) {
      final b = store.books.where((x) => x.sid == r['sid'] && x.path.isNotEmpty && x.load >= 1).firstOrNull;
      try {
        if (b == null) {
          await _putString('$syncCode-${r['sid']}-m', jsonEncode({'status': 'error', 'msg': 'El otro dispositivo ya no tiene este libro', 'to': r['to']}));
        } else {
          await _send(b, r['to']);
        }
      } catch (e) {
        if (e.toString().contains('Cancelado')) {
          final cur0 = await _getInbox();
          cur0.removeWhere((x) => x['sid'] == r['sid'] && x['to'] == r['to']);
          await _putInbox(cur0);
          status = 'Envío cancelado';
          notifyListeners();
          continue;
        }
        status = 'No se pudo enviar: ${e.toString().replaceFirst('Exception: ', '')}';
        notifyListeners();
        return; // el pedido se queda para reintentar
      }
      final cur = await _getInbox();
      cur.removeWhere((x) => x['sid'] == r['sid'] && x['to'] == r['to']);
      await _putInbox(cur);
    }
  }

  Future<void> _send(Book b, String to) async {
    final f = File(b.path);
    if (!await f.exists()) throw Exception('No encuentro el archivo del libro');
    final total = await f.length();
    if (total > _maxBook) {
      await _putString('$syncCode-${b.sid}-m', jsonEncode({'status': 'error', 'msg': 'El libro pesa más de 300 MB', 'to': to}));
      return;
    }
    sending.add(b.sid);
    notifyListeners();
    RandomAccessFile? raf;
    try {
      raf = await f.open();
      final n = (total / _chunk).ceil();
      final inflight = <Future<void>>[];
      for (var i = 0; i < n; i++) { // se lee y se envía por pedazos, sin cargar todo el archivo en memoria
        if (_stopSend.remove(b.sid)) {
          await Future.wait(inflight);
          await _cleanup(b.sid, i, false);
          throw Exception('Cancelado');
        }
        status = 'Enviando "${b.title}" (${i + 1}/$n)';
        notifyListeners();
        await raf.setPosition(i * _chunk);
        final bytes = await raf.read(min(_chunk, total - i * _chunk));
        inflight.add(_putChunk('$syncCode-${b.sid}-$i', bytes));
        if (inflight.length >= 3) { await Future.wait(inflight); inflight.clear(); }
      }
      await Future.wait(inflight);
      var cover = false;
      if (b.cover != null && File(b.cover!).existsSync() && File(b.cover!).lengthSync() <= _chunk) {
        await _putChunk('$syncCode-${b.sid}-c', await File(b.cover!).readAsBytes());
        cover = true;
      }
      await _putString('$syncCode-${b.sid}-m', jsonEncode({'status': 'ready', 'n': n, 'size': total, 'cover': cover, 'to': to, 'ts': DateTime.now().millisecondsSinceEpoch}));
      status = 'Enviado "${b.title}"';
    } finally {
      try { await raf?.close(); } catch (_) {}
      sending.remove(b.sid);
      notifyListeners();
    }
  }
}

final syncSvc = SyncService();

// Versión ligera de una imagen para la nube (se hace en otro hilo)
Uint8List? _thumbJpg(Uint8List b) {
  final im = imglib.decodeImage(b);
  if (im == null) return null;
  final r = im.width > 480 ? imglib.copyResize(im, width: 480) : im;
  return Uint8List.fromList(imglib.encodeJpg(r, quality: 82));
}

Future<Uint8List?> makeThumb(Uint8List b) => Isolate.run(() => _thumbJpg(b));
