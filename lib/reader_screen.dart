import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:file_picker/file_picker.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:share_plus/share_plus.dart';
import 'novels.dart';
import 'search_sheet.dart';
import 'services.dart';
import 'store.dart';
import 'export_notes.dart';

// Elemento de navegación: capítulo detectado o marcador propio
class _Nav {
  final String label;
  final int c, p;
  final Mark? m;
  _Nav(this.label, this.c, this.p, this.m);
}

class ReaderScreen extends StatefulWidget {
  final Book book;
  const ReaderScreen({super.key, required this.book});
  @override
  State<ReaderScreen> createState() => _RS();
}

class _RS extends State<ReaderScreen> {
  List<Chap> chs = [];
  int _cp = 0;
  bool _partial = false;          // el libro todavía se está cargando (PDF en conversión)
  Timer? _poll;
  Timer? _flashT;
  String _selText = '';     // lo último que se seleccionó (puede abarcar varios párrafos)
  Offset? _selAnchor;       // dónde se mostró el menú (ayuda a ubicar el texto)
  final GlobalKey _listKey = GlobalKey();
  String? _flashId; // nota o subrayado que se está mostrando (se resalta unos segundos)
  EpubImages? _imgs;
  final Map<String, Uint8List> _imgCache = {};
  int ch = 0, _start = 0, _selC = 0, _selP = -1, _job = 0, _total = 1, _tot = 1;
  int? _busyCh;
  bool loading = true, busy = false;
  String? loadErr;
  final List<int> _pre = []; // párrafos acumulados antes de cada capítulo
  final List<int> _off = []; // posición del encabezado de cada capítulo en la lista continua
  final Map<int, List<String>> tr = {};    // capítulos que se muestran traducidos
  final Map<int, List<String>> cache = {}; // traducciones completas
  TextSelection _sel = const TextSelection.collapsed(offset: 0);
  final ic = ItemScrollController();
  final ip = ItemPositionsListener.create();
  final ItemScrollController _dc = ItemScrollController(); // lista del índice (capítulos y marcadores)
  final sk = GlobalKey<ScaffoldState>();
  Timer? t;
  Book get b => widget.book;

  // ---- Lista: en modo continuo contiene todo el libro; por capítulo, solo el capítulo actual ----
  int _count() => store.cont ? _total : chs[ch].paras.length + 1;

  // (capítulo, párrafo) de la posición k; párrafo -1 = encabezado del capítulo
  (int, int) _at(int k) {
    if (!store.cont) return (ch, k - 1);
    var lo = 0, hi = chs.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_off[mid] <= k) { lo = mid; } else { hi = mid - 1; }
    }
    return (lo, k - _off[lo] - 1);
  }

  int _idx(int c, int p) => (store.cont ? _off[c] : 0) + (p <= 0 ? 0 : p + 1);

  int? _firstVisible() {
    final v = ip.itemPositions.value;
    return v.isEmpty ? null : v.map((e) => e.index).reduce(min);
  }

  @override
  void initState() {
    super.initState();
    _load();
    ip.itemPositions.addListener(_onPos);
    t = Timer.periodic(const Duration(seconds: 8), (_) => _track());
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _checkReload());
  }

  Future<void> _load() async {
    try {
      var tries = 0;
      while (b.load < 1 && !File(b.path).existsSync() && tries++ < 40 && mounted) {
        await Future.delayed(const Duration(milliseconds: 750)); // el PDF todavía está preparando las primeras páginas
      }
      _partial = b.load < 1;
      chs = await readChaptersAsync(b.path);
      if (chs.isEmpty) chs = [Chap('Vacío', ['No pude leer texto de este libro.'])];
      var acc = 0, items = 0;
      for (final c in chs) { _pre.add(acc); _off.add(items); acc += c.paras.length; items += c.paras.length + 1; }
      _tot = acc < 1 ? 1 : acc;
      _total = items;
      b.chTotal = chs.length;
      ch = b.ch.clamp(0, chs.length - 1);
      _start = _idx(ch, b.p.clamp(0, chs[ch].paras.length - 1));
      if (mounted) setState(() => loading = false);
    } catch (e) {
      if (mounted) setState(() => loadErr = e.toString());
    }
  }

  // Mientras un PDF se convierte, va agregando lo nuevo sin mover tu lugar de lectura
  Future<void> _checkReload() async {
    if (loading || !mounted || !_partial) return;
    final finished = b.load >= 1;
    await _reload();
    if (finished) _partial = false;
  }

  Future<void> _reload() async {
    try {
      final fresh = await readChaptersAsync(b.path, force: true);
      if (!mounted || fresh.isEmpty) return;
      final pre = <int>[], off = <int>[];
      var acc = 0, items = 0;
      for (final c in fresh) { pre.add(acc); off.add(items); acc += c.paras.length; items += c.paras.length + 1; }
      if (acc == _tot && fresh.length == chs.length) return;
      _imgs?.close();
      _imgs = null;
      _imgCache.clear();
      setState(() {
        chs = fresh;
        _pre..clear()..addAll(pre);
        _off..clear()..addAll(off);
        _tot = acc < 1 ? 1 : acc;
        _total = items;
        if (ch >= chs.length) ch = chs.length - 1;
      });
    } catch (_) {}
  }

  // Imágenes del EPUB: se leen del archivo solo cuando aparecen en pantalla
  Widget _image(String raw, {bool nextJoin = false}) {
    if (!store.showImages) return const SizedBox.shrink();
    final join = raw.endsWith('|join');
    final inner = join ? raw.substring(0, raw.length - 5) : raw;
    var bytes = _imgCache[inner];
    if (bytes == null) {
      _imgs ??= EpubImages.open(b.path);
      final raw = _imgs?.bytes(inner);
      if (raw != null) {
        bytes = Uint8List.fromList(raw);
        _imgCache[inner] = bytes;
        if (_imgCache.length > 24) _imgCache.remove(_imgCache.keys.first);
      }
    }
    if (b.load < 1) { _imgs?.close(); _imgs = null; } // el archivo se sigue reemplazando mientras carga
    if (bytes == null) return const SizedBox.shrink();
    final data = bytes;
    return Padding(
      padding: EdgeInsets.only(bottom: nextJoin ? 0 : 18),
      child: Center(child: GestureDetector(
        onTap: () => _zoomImg(data),
        child: ClipRRect(
          borderRadius: (join || nextJoin) ? BorderRadius.zero : BorderRadius.circular(14),
          child: Image.memory(data, fit: BoxFit.contain, gaplessPlayback: true, errorBuilder: (_, __, ___) => const SizedBox.shrink()),
        ),
      )),
    );
  }

  void _zoomImg(Uint8List bytes) => showDialog(context: context, builder: (ctx) => Dialog(
        backgroundColor: Colors.black87,
        insetPadding: EdgeInsets.zero,
        child: Stack(children: [
          Positioned.fill(child: InteractiveViewer(minScale: .5, maxScale: 6, child: Center(child: Image.memory(bytes)))),
          Positioned(top: 12, right: 12, child: IconButton(icon: const Icon(Icons.close, color: Colors.white), onPressed: () => Navigator.pop(ctx))),
        ]),
      ));

  // Mientras se desliza: actualiza capítulo y porcentaje en pantalla
  void _onPos() {
    if (loading || _pre.isEmpty) return;
    final first = _firstVisible();
    if (first == null) return;
    final (c0, p0) = _at(first);
    final c = c0.clamp(0, chs.length - 1);
    _cp = p0 < 0 ? 0 : p0;
    final pct = ((_pre[c] + p0.clamp(0, chs[c].paras.length - 1)) / _tot).clamp(0.0, 1.0);
    final changed = (store.cont && c != ch) || ((pct * 100).round() != (b.pct * 100).round());
    if (store.cont) ch = c;
    b.pct = pct;
    if (changed && mounted) setState(() {});
  }

  int _idle = 0;

  void _track() {
    final first = _firstVisible();
    if (first == null || loading || _pre.isEmpty) return;
    final (c0, p0) = _at(first);
    final c = c0.clamp(0, chs.length - 1);
    final p = p0.clamp(0, chs[c].paras.length - 1);
    // tiempo de lectura para las estadísticas: cuenta si te mueves o si llevas poco rato quieto
    if (c != b.ch || p != b.p) { _idle = 0; } else { _idle++; }
    final ls = WidgetsBinding.instance.lifecycleState;
    if (_idle <= 4 && (ls == null || ls == AppLifecycleState.resumed)) store.addRead(b.sid, 8);
    b.ch = c;
    b.p = p;
    final last = c == chs.length - 1 && ip.itemPositions.value.any((e) => e.index >= _count() - 1);
    b.pct = last ? 1.0 : ((_pre[c] + p) / _tot).clamp(0.0, 1.0);
    b.upd = DateTime.now().millisecondsSinceEpoch;
    store.save();
    store.onChange?.call();
  }

  @override
  void dispose() {
    _job++;
    t?.cancel();
    _poll?.cancel();
    _flashT?.cancel();
    _imgs?.close();
    ip.itemPositions.removeListener(_onPos);
    try { _track(); } catch (_) {}
    super.dispose();
  }

  void _back() {
    ScaffoldMessenger.of(context).clearSnackBars();
    Navigator.pop(context);
  }

  void _jump(int c, int p) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ic.isAttached) ic.jumpTo(index: _idx(c, p.clamp(0, chs[c].paras.length - 1)));
    });
  }

  void goTo(int c, int p) {
    setState(() { ch = c; b.ch = c; b.p = p; });
    _jump(c, p);
  }

  void _jumpIdx(int index, double align) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ic.isAttached) ic.jumpTo(index: index, alignment: align);
    });
  }

  // Lleva a la frase exacta de una nota o subrayado y la resalta unos segundos
  void _goToNote(Note n) {
    final c = n.ch.clamp(0, chs.length - 1);
    final p = n.p.clamp(0, chs[c].paras.length - 1);
    var align = .25;
    try {
      final text = chs[c].paras[p];
      final w = min(MediaQuery.of(context).size.width, 720.0) - 82;
      final tp = TextPainter(
        text: TextSpan(text: text, style: GoogleFonts.getFont(store.font, fontSize: store.size, height: 1.65)),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: w < 100 ? 100 : w);
      final dy = tp.getOffsetForCaret(TextPosition(offset: n.start.clamp(0, text.length)), Rect.zero).dy;
      align = (.25 - dy / (MediaQuery.of(context).size.height * .8)).clamp(-20.0, .25);
    } catch (_) {}
    _flashT?.cancel();
    setState(() {
      ch = c;
      b.ch = c;
      b.p = p;
      _flashId = n.id;
      tr.remove(c); // las notas se ven sobre el texto original
    });
    _jumpIdx((store.cont ? _off[c] : 0) + p + 1, align);
    _flashT = Timer(const Duration(seconds: 4), () { if (mounted) setState(() => _flashId = null); });
  }

  void _setMode(bool cont) {
    final first = _firstVisible();
    final (c, p0) = first == null ? (ch, 0) : _at(first);
    store.cont = cont;
    store.change();
    setState(() => ch = c);
    _jump(c, p0 < 0 ? 0 : p0);
  }

  File _tf(int c) => File('${store.dir}/trad/${b.id}_$c.json');
  Future<List<String>?> _loadTr(int c) async {
    try {
      final f = _tf(c);
      if (await f.exists()) {
        final l = (jsonDecode(await f.readAsString()) as List).cast<String>();
        if (l.length == chs[c].paras.length) return l;
      }
    } catch (_) {}
    return null;
  }
  Future<void> _saveTr(int c, List<String> l) async {
    try { await Directory('${store.dir}/trad').create(recursive: true); await _tf(c).writeAsString(jsonEncode(l)); } catch (_) {}
  }

  // Exportar el archivo del libro: guardarlo en una carpeta, mostrarlo en la compu o compartirlo
  Future<void> _exportBook() async {
    final src = b.path;
    if (src.isEmpty || !File(src).existsSync()) { msg('El archivo de este libro no está en este dispositivo'); return; }
    final safe = b.title.replaceAll(RegExp(r'[^\w\- ]'), '').trim();
    final name = '${safe.isEmpty ? 'libro' : safe}.epub';
    final act = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: kBg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.fromLTRB(24, 20, 24, 6), child: Text('Exportar el archivo', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 22))),
          if (isMobile) ListTile(leading: const Icon(Icons.share), title: const Text('Compartir (WhatsApp, Telegram, etc.)'), onTap: () => Navigator.pop(ctx, 'share')),
          ListTile(leading: const Icon(Icons.save_alt), title: Text(isMobile ? 'Guardar una copia en mis archivos' : 'Guardar una copia en una carpeta'), onTap: () => Navigator.pop(ctx, 'save')),
          if (Platform.isWindows) ListTile(leading: const Icon(Icons.folder_open), title: const Text('Mostrar el archivo en su carpeta'), onTap: () => Navigator.pop(ctx, 'show')),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (act == null) return;
    try {
      if (act == 'share') {
        final tmp = '${Directory.systemTemp.path}/$name';
        await File(src).copy(tmp);
        await Share.shareXFiles([XFile(tmp, mimeType: 'application/epub+zip', name: name)], subject: b.title);
      } else if (act == 'save') {
        final bytes = await File(src).readAsBytes();
        final out = await FilePicker.platform.saveFile(dialogTitle: 'Guardar libro', fileName: name, bytes: bytes, type: FileType.custom, allowedExtensions: ['epub']);
        if (out == null) return;
        if (!isMobile) {
          final dest = out.toLowerCase().endsWith('.epub') ? out : '$out.epub';
          await File(dest).writeAsBytes(bytes);
        }
        msg('Archivo guardado');
      } else if (act == 'show') {
        await Process.run('explorer.exe', ['/select,${src.replaceAll('/', '\\')}']);
      }
    } catch (e) {
      msg('No pude exportar el archivo: ${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  void msg(String s) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s))); }

  // Diálogo para subrayar / escribir nota. Devuelve color, texto y si el texto queda subrayado.
  // Muestra una cita con UNA sola pareja de comillas. Si abarca varios párrafos, se quitan las comillas de cada uno
  // y todo va junto entre comillas, con un párrafo por renglón.
  String _q(String raw) {
    final parts = raw.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return '';
    final open = RegExp('^[\"“”«»‘’\']+\\s*');
    final close = RegExp('\\s*[\"“”«»‘’\']+\$');
    if (parts.length == 1) {
      final t = parts.first;
      return (open.hasMatch(t) && close.hasMatch(t)) ? t : '"$t"'; // si ya trae sus comillas, no se duplican
    }
    return '"${parts.map((e) => e.replaceFirst(open, '').replaceFirst(close, '').trim()).join('\n')}"';
  }

  Future<({int col, String text, bool marked})?> _dlg(String title, String quote, {int col = 0, String text = '', bool withText = false, bool askMark = false, bool markOn = true}) async {
    int c0 = col;
    bool m0 = markOn;
    final c = TextEditingController(text: text);
    c.selection = TextSelection(baseOffset: 0, extentOffset: text.length); // el texto de la nota queda seleccionado
    return showDialog<({int col, String text, bool marked})>(context: context, builder: (_) => StatefulBuilder(builder: (ctx, set) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: Text(title, style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 24)),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: m0 ? hl[c0].withOpacity(.35) : Colors.black.withOpacity(.05), borderRadius: BorderRadius.circular(16)),
          child: Text(_q(quote), maxLines: 6, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(height: 12),
        Wrap(children: [for (var k = 0; k < hl.length; k++) GestureDetector(onTap: () => set(() => c0 = k), child: Container(margin: const EdgeInsets.all(5), width: 36, height: 36, decoration: BoxDecoration(color: hl[k], shape: BoxShape.circle, border: Border.all(width: c0 == k ? 3 : 1, color: c0 == k ? ink : Colors.white))))]),
        if (askMark) SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('También subrayar el texto'), value: m0, onChanged: (v) => set(() => m0 = v)),
        if (withText) Padding(padding: const EdgeInsets.only(top: 8), child: TextField(controller: c, autofocus: true, maxLines: 4, decoration: const InputDecoration(hintText: 'Escribe tu nota...'))),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, (col: c0, text: c.text.trim(), marked: m0)), child: const Text('Guardar'))],
    )));
  }

  void _add(int c, int p, int s, int e, String quote, int col, String note, bool marked, {int? ep}) {
    final now = DateTime.now();
    b.notes.add(Note(ts: now.millisecondsSinceEpoch, id: now.microsecondsSinceEpoch.toString(), ch: c, p: p, ep: ep, start: s, end: e, text: quote, note: note, color: col, marked: marked));
    b.upd = now.millisecondsSinceEpoch;
    store.change();
    if (mounted) setState(() {});
  }

  void _touch(Note n) {
    n.ts = DateTime.now().millisecondsSinceEpoch;
    b.upd = n.ts;
    store.change();
    if (mounted) setState(() {});
  }

  // SUBRAYAR: solo el color, sin nota
  Future<void> _highlight(int c, int p) async {
    if (tr.containsKey(c)) { msg('Quita la traducción para subrayar'); return; }
    if (_selC != c || _selP != p || _sel.isCollapsed) return;
    final s = _sel;
    final quote = chs[c].paras[p].substring(s.start, s.end);
    final r = await _dlg('Subrayar', quote);
    if (r == null) return;
    _add(c, p, s.start, s.end, quote, r.col, '', true);
  }

  // NOTA: sin subrayado (se puede activar si quieres)
  Future<void> _noteNew(int c, int p) async {
    if (tr.containsKey(c)) { msg('Quita la traducción para dejar una nota'); return; }
    if (_selC != c || _selP != p || _sel.isCollapsed) return;
    final s = _sel;
    final quote = chs[c].paras[p].substring(s.start, s.end);
    final r = await _dlg('Nueva nota', quote, withText: true, askMark: true, markOn: false);
    if (r == null) return;
    if (r.text.isEmpty && !r.marked) { msg('Escribe una nota o activa el subrayado'); return; }
    _add(c, p, s.start, s.end, quote, r.col, r.text, r.marked);
  }

  // ---------- SELECCIÓN SOBRE VARIOS PÁRRAFOS: se arrastra normal y cuenta como un solo subrayado o nota ----------
  // Ubica en el capítulo lo que se seleccionó (puede abarcar varios párrafos)
  ({int c, int p, int ep, int so, int eo})? _locate(String raw, double? anchorY) {
    final sel = raw.replaceAll(RegExp(r'[\r\n]'), '');
    if (sel.trim().isEmpty) return null;
    final first = _firstVisible();
    if (first == null) return null;
    final (c0, p0) = _at(first);
    final cands = <({int c, int p, int ep, int so, int eo})>[];
    for (var c = c0.clamp(0, chs.length - 1); c <= c0 + 1 && c < chs.length && cands.isEmpty; c++) {
      final paras = chs[c].paras;
      final lo = c == c0 ? max(0, p0 - 40) : 0, hi = min(paras.length - 1, (c == c0 ? p0 : 0) + 160);
      for (var a = lo; a <= hi && cands.length < 30; a++) {
        final ta = paras[a];
        if (ta.startsWith(kImg)) continue;
        final i = ta.indexOf(sel); // todo dentro de un párrafo
        if (i >= 0) { cands.add((c: c, p: a, ep: a, so: i, eo: i + sel.length)); continue; }
        for (var o = 0; o < ta.length; o++) { // empieza con el final de este párrafo y sigue en los siguientes
          final tail = ta.substring(o);
          if (sel.length > tail.length && sel.startsWith(tail)) {
            var rest = sel.substring(tail.length);
            var b2 = a + 1;
            while (b2 < paras.length && rest.isNotEmpty) {
              final tb = paras[b2];
              if (tb.startsWith(kImg)) { b2++; continue; }
              if (rest.startsWith(tb) && rest.length > tb.length) { rest = rest.substring(tb.length); b2++; continue; }
              if (tb.startsWith(rest)) cands.add((c: c, p: a, ep: b2, so: o, eo: rest.length));
              break;
            }
            break;
          }
        }
      }
    }
    if (cands.isEmpty) return null;
    if (cands.length == 1 || anchorY == null) return cands.first;
    // el mismo texto aparece en varios lugares: se elige el más cercano a donde salió el menú
    final box = _listKey.currentContext?.findRenderObject();
    if (box is! RenderBox) return cands.first;
    final frac = ((anchorY - box.localToGlobal(Offset.zero).dy) / box.size.height).clamp(0.0, 1.0);
    final pos = <int, double>{for (final e in ip.itemPositions.value) e.index: (e.itemLeadingEdge + e.itemTrailingEdge) / 2};
    var best = cands.first;
    var bd = double.infinity;
    for (final cd in cands) {
      final mid = pos[(store.cont ? _off[cd.c] : 0) + cd.p + 1];
      if (mid == null) continue;
      final d = (mid - frac).abs();
      if (d < bd) { bd = d; best = cd; }
    }
    return best;
  }

  // mode: 0 = subrayar, 1 = nota
  Future<void> _applySel(int mode) async {
    final loc = _locate(_selText, _selAnchor?.dy);
    if (loc == null) { msg('No pude ubicar lo que seleccionaste. Intenta seleccionar de nuevo.'); return; }
    if (tr.containsKey(loc.c)) { msg('Quita la traducción para subrayar'); return; }
    final withNote = mode == 1;
    final paras = chs[loc.c].paras;
    final parts = <String>[];
    for (var k = loc.p; k <= loc.ep; k++) {
      final t = paras[k];
      if (t.startsWith(kImg)) continue;
      final a = (k == loc.p ? loc.so : 0).clamp(0, t.length);
      final z = (k == loc.ep ? loc.eo : t.length).clamp(0, t.length);
      if (a < z) parts.add(t.substring(a, z));
    }
    final quote = parts.join('\n');
    if (quote.trim().isEmpty) return;
    final r = await _dlg(withNote ? 'Nota' : 'Subrayar', quote, withText: withNote, askMark: withNote, markOn: !withNote);
    if (r == null) return;
    if (withNote && r.text.isEmpty && !r.marked) { msg('Escribe una nota o activa el subrayado'); return; }
    _add(loc.c, loc.p, loc.so, loc.eo, quote, r.col, withNote ? r.text : '', withNote ? r.marked : true, ep: loc.ep);
  }

  // Ventana emergente a media pantalla (sin salir de la lectura): búsqueda editable, texto de la web, páginas e imágenes
  void _showMeaning(String raw) {
    final text = raw.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').trim();
    if (text.isEmpty) { msg('Selecciona una palabra o frase'); return; }
    var ctxText = '';
    final loc = _locate(raw, _selAnchor?.dy);
    if (loc != null) {
      final t = chs[loc.c].paras[loc.p];
      if (!t.startsWith(kImg)) ctxText = t.length > 500 ? t.substring(0, 500) : t;
    }
    final book = b.author.isEmpty ? b.title : '${b.title} (${b.author})';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      enableDrag: false, // si no, la ventana le quita al visor web los deslizamientos hacia abajo
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black38,
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * .86,
        child: SearchSheet(text: text, title: b.title),
      ),
    );
  }

  Future<void> _transText(String raw) async {
    final q = raw.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').trim();
    if (q.isEmpty) return;
    lastError = '';
    final fut = traducir(q);
    showDialog(context: context, builder: (dctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: Text('Traducción', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 24)),
      content: FutureBuilder<String>(
        future: fut,
        builder: (_, s) => s.connectionState != ConnectionState.done
            ? const SizedBox(height: 60, child: Center(child: CircularProgressIndicator()))
            : SelectableText(s.hasError ? 'No se pudo traducir: ${s.error.toString().replaceFirst('Exception: ', '')}' : '$q\n\n${s.data}'),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Cerrar'))],
    ));
  }

  // Todo el texto se puede seleccionar arrastrando, incluso de un párrafo a otro
  Widget _wrapSel(Widget w) => SelectionArea(
        onSelectionChanged: (v) {
          final t = v?.plainText ?? '';
          if (t.isNotEmpty) _selText = t;
        },
        contextMenuBuilder: (BuildContext ctx, SelectableRegionState st) {
          _selAnchor = st.contextMenuAnchors.primaryAnchor;
          return AdaptiveTextSelectionToolbar.buttonItems(anchors: st.contextMenuAnchors, buttonItems: [
            ContextMenuButtonItem(label: 'Subrayar', onPressed: () { st.hideToolbar(); _applySel(0); }),
            ContextMenuButtonItem(label: 'Nota', onPressed: () { st.hideToolbar(); _applySel(1); }),
            ContextMenuButtonItem(label: 'Traducir', onPressed: () { st.hideToolbar(); _transText(_selText); }),
            ContextMenuButtonItem(label: 'Significado', onPressed: () { st.hideToolbar(); _showMeaning(_selText); }),
            ContextMenuButtonItem(label: 'Copiar', onPressed: () => st.copySelection(SelectionChangedCause.toolbar)),
          ]);
        },
        child: w,
      );

  // Agregar una nota (aparte) a un texto que ya está subrayado
  Future<void> _noteOn(Note h) async {
    final r = await _dlg('Nueva nota', h.text, col: h.color, withText: true);
    if (r == null || r.text.isEmpty) return;
    _add(h.ch, h.p, h.start, h.end, h.text, h.color, r.text, false, ep: h.ep);
  }

  Future<void> _editNote(Note n) async {
    final r = await _dlg('Editar nota', n.text, col: n.color, text: n.note, withText: true, askMark: true, markOn: n.marked);
    if (r == null) return;
    n.color = r.col;
    n.note = r.text;
    n.marked = r.marked;
    if (n.note.isEmpty && !n.marked) { _removeNote(n); return; }
    _touch(n);
  }

  Future<void> _editColor(Note n) async {
    final r = await _dlg('Color del subrayado', n.text, col: n.color);
    if (r == null) return;
    n.color = r.col;
    _touch(n);
  }

  void _removeNote(Note n) {
    b.notes.remove(n);
    store.deletedNotes.add(n.id);
    b.upd = DateTime.now().millisecondsSinceEpoch;
    store.change();
    if (mounted) setState(() {});
  }

  // Borra solo la nota; si el texto estaba subrayado, el subrayado se queda
  void _dropNote(Note n) {
    if (n.marked) { n.note = ''; _touch(n); } else { _removeNote(n); }
  }

  // Quita solo el subrayado; si tenía nota, la nota se queda
  void _unmark(Note n) {
    if (n.note.isEmpty) { _removeNote(n); } else { n.marked = false; _touch(n); }
  }

  // Al tocar una frase subrayada
  void _hlMenu(Note n) => showModalBottomSheet(context: context, builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: hl[n.color].withOpacity(.6), borderRadius: BorderRadius.circular(18)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (n.note.isNotEmpty) ...[
                Text(n.note, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, height: 1.4, color: Color(0xFF3B2F45))),
                const SizedBox(height: 10),
              ],
              Text(_q(n.text), style: TextStyle(fontSize: n.note.isNotEmpty ? 12 : 16, height: 1.5, color: const Color(0xFF3B2F45).withOpacity(n.note.isNotEmpty ? .75 : 1))),
            ]),
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: () { Navigator.pop(ctx); if (n.note.isEmpty) { _noteOn(n); } else { _editNote(n); } },
            icon: const Icon(Icons.edit_note),
            label: Text(n.note.isEmpty ? 'Agregar nota' : 'Editar nota'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: () { Navigator.pop(ctx); _editColor(n); }, icon: const Icon(Icons.palette_outlined), label: const Text('Cambiar color')),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: () { Navigator.pop(ctx); _unmark(n); }, icon: const Icon(Icons.format_color_reset), label: const Text('Quitar subrayado')),
        ]),
      ));

  Future<void> _transSel(int c, int p) async {
    if (_selC != c || _selP != p || _sel.isCollapsed) return;
    final q = (tr[c]?[p] ?? chs[c].paras[p]).substring(_sel.start, _sel.end);
    lastError = '';
    final fut = traducir(q);
    showDialog(context: context, builder: (dctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: Text('Traducción', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 24)),
      content: FutureBuilder<String>(
        future: fut,
        builder: (_, s) => s.connectionState != ConnectionState.done
            ? const SizedBox(height: 60, child: Center(child: CircularProgressIndicator()))
            : SelectableText(s.hasError ? 'No se pudo traducir: ${s.error.toString().replaceFirst('Exception: ', '')}' : '$q\n\n${s.data}'),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Cerrar'))],
    ));
  }

  // Traduce el capítulo que se está leyendo; el mismo botón cancela o quita la traducción
  Future<void> _transChapter() async {
    final c0 = ch;
    if (busy) {
      _job++;
      setState(() { busy = false; if (_busyCh != null) tr.remove(_busyCh); });
      msg('Traducción cancelada');
      return;
    }
    if (tr.containsKey(c0)) { setState(() => tr.remove(c0)); return; }
    if (cache[c0] != null) { setState(() => tr[c0] = cache[c0]!); return; }
    final saved = await _loadTr(c0);
    if (saved != null) { cache[c0] = saved; if (mounted) setState(() => tr[c0] = saved); return; }
    lastError = '';
    final job = ++_job;
    final paras = chs[c0].paras;
    final out = List<String>.from(paras);
    final groups = <List<int>>[];
    var cur = <int>[], len = 0;
    for (var i = 0; i < paras.length; i++) {
      final limit = groups.isEmpty ? 1200 : 6000;
      if (len + paras[i].length > limit && cur.isNotEmpty) { groups.add(cur); cur = []; len = 0; }
      cur.add(i);
      len += paras[i].length;
    }
    if (cur.isNotEmpty) groups.add(cur);
    setState(() { busy = true; _busyCh = c0; tr[c0] = out; });
    var next = 0, ok = 0;
    Object? err;
    Future<void> worker() async {
      while (job == _job && err == null) {
        final k = next++;
        if (k >= groups.length) return;
        try {
          final res = await traducirLote(groups[k].map((i) => paras[i]).toList());
          if (job != _job) return;
          for (var j = 0; j < groups[k].length; j++) { out[groups[k][j]] = res[j]; }
          ok++;
          if (mounted) setState(() {});
        } catch (e) { err = e; }
      }
    }
    try { await Future.wait(List.generate(3, (_) => worker())); } catch (e) { err ??= e; }
    if (job != _job || !mounted) return;
    if (err != null || ok == 0) {
      msg('No se pudo traducir: ${(err ?? lastError).toString().replaceFirst('Exception: ', '')}');
      setState(() { busy = false; tr.remove(c0); });
      return;
    }
    cache[c0] = out;
    _saveTr(c0, out);
    setState(() => busy = false);
  }

  List<InlineSpan> _spans(String t, List<Note> ns, int p) {
    // cada subrayado (de un párrafo o de varios) aporta el pedazo que le toca a este párrafo
    final segs = <(Note, int, int)>[];
    for (final n in ns) {
      final a = p == n.p ? n.start : 0;
      final z = p == n.ep ? n.end : t.length;
      if (a < 0 || z > t.length || a >= z) continue;
      segs.add((n, a, z));
    }
    segs.sort((x, y) => x.$2.compareTo(y.$2));
    final out = <InlineSpan>[];
    var pos = 0;
    for (final sg in segs) {
      final n = sg.$1, a = sg.$2, z = sg.$3;
      if (a < pos) continue;
      if (a > pos) out.add(TextSpan(text: t.substring(pos, a)));
      final flash = n.id == _flashId;
      out.add(TextSpan(
        text: t.substring(a, z),
        style: TextStyle(
          backgroundColor: hl[n.color].withOpacity(flash ? 1 : .8),
          color: const Color(0xFF3B2F45),
          fontWeight: flash ? FontWeight.w700 : null,
          decoration: flash ? TextDecoration.underline : null,
          decorationColor: kAccent,
          decorationThickness: 2.5,
        ),
        recognizer: TapGestureRecognizer()..onTap = () => _hlMenu(n),
      ));
      pos = z;
    }
    if (pos < t.length) out.add(TextSpan(text: t.substring(pos)));
    return out;
  }

  void _showParaNotes(List<Note> ns) => showModalBottomSheet(context: context, builder: (ctx) => ListView(padding: const EdgeInsets.all(16), children: [
        for (final n in ns.where((n) => n.note.isNotEmpty))
          Card(elevation: 0, color: hl[n.color].withOpacity(.4), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)), child: ListTile(
            title: Text(n.note, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            subtitle: Text(_q(n.text), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(icon: const Icon(Icons.edit_outlined), onPressed: () { Navigator.pop(ctx); _editNote(n); }),
              IconButton(icon: const Icon(Icons.delete_outline), onPressed: () { Navigator.pop(ctx); _dropNote(n); }),
            ]),
          )),
      ]));

  bool get _dark => bgs[store.bg].computeLuminance() < .3;
  Color get _fg => _dark ? const Color(0xFFEDE3F0) : const Color(0xFF3F2E39);

  Widget _header(int c) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 30),
        child: Column(children: [
          Text('CAPÍTULO ${c + 1}', style: TextStyle(fontSize: 11, letterSpacing: 4, fontWeight: FontWeight.w700, color: _fg.withOpacity(.55))),
          const SizedBox(height: 10),
          Text(chs[c].title, textAlign: TextAlign.center, style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 28, height: 1.2, color: _fg)),
          const SizedBox(height: 16),
          Container(width: 44, height: 3, decoration: BoxDecoration(color: kPink, borderRadius: BorderRadius.circular(3))),
        ]),
      );

  Widget _para(int c, int p) {
    final rawP = chs[c].paras[p];
    if (rawP.startsWith(kImg)) {
      final nj = p + 1 < chs[c].paras.length && chs[c].paras[p + 1].startsWith(kImg) && chs[c].paras[p + 1].endsWith('|join');
      return _image(rawP.substring(kImg.length), nextJoin: nj);
    }
    final tl = tr[c];
    final text = tl != null ? tl[p] : chs[c].paras[p];
    if (p == 0 && tl == null && text.trim().toLowerCase() == chs[c].title.trim().toLowerCase()) return const SizedBox.shrink();
    final ns = tl == null ? b.notes.where((n) => n.ch == c && n.p <= p && p <= n.ep).toList() : <Note>[];
    final own = ns.where((n) => n.p == p).toList(); // las notas se anotan en el párrafo donde empiezan
    final style = GoogleFonts.getFont(store.font, fontSize: store.size, height: 1.65, color: _fg);
    final ms = b.marks.where((m) => m.ch == c && m.p == p).toList();
    final spansList = _spans(text, ns.where((n) => n.marked || n.id == _flashId).toList(), p);
    final align = (text.length > 30 && ' '.allMatches(text).length < text.length / 30) ? TextAlign.left : TextAlign.justify;
    final body = Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text.rich(TextSpan(children: spansList), style: style, textAlign: align)),
        if (own.any((n) => n.note.isNotEmpty))
          GestureDetector(onTap: () => _showParaNotes(own), child: const Padding(padding: EdgeInsets.only(left: 8, top: 4), child: Icon(Icons.mode_comment_outlined, color: kAccent, size: 16))),
      ]),
    );
    if (ms.isEmpty) return body;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final m in ms) _markChip(m), body]);
  }

  // ---------- Marcadores: se mezclan con los capítulos y sirven como capítulos propios ----------
  List<_Nav> _nav() {
    final l = <_Nav>[];
    if (!b.marksOnly) {
      for (var i = 0; i < chs.length; i++) { l.add(_Nav(chs[i].title, i, 0, null)); }
    }
    for (final m in b.marks) { l.add(_Nav(m.name, m.ch.clamp(0, chs.length - 1), m.p, m)); }
    l.sort((a, c) => a.c != c.c ? a.c.compareTo(c.c) : a.p != c.p ? a.p.compareTo(c.p) : (a.m == null ? 0 : 1).compareTo(c.m == null ? 0 : 1));
    return l;
  }

  int _navIdx(List<_Nav> l) {
    var idx = -1;
    for (var i = 0; i < l.length; i++) {
      if (l[i].c < ch || (l[i].c == ch && l[i].p <= _cp)) idx = i;
    }
    return idx;
  }

  void _navGo(List<_Nav> nav, int ni, int dir) {
    final t = dir < 0 ? ((ni >= 0 && (nav[ni].c != ch || nav[ni].p < _cp)) ? ni : ni - 1) : ni + 1;
    if (t < 0 || t >= nav.length) return;
    goTo(nav[t].c, nav[t].p);
  }

  Future<void> _addMark() async {
    final first = _firstVisible();
    final (c0, p0) = first == null ? (ch, 0) : _at(first);
    final c = c0.clamp(0, chs.length - 1);
    final p = (p0 < 0 ? 0 : p0).clamp(0, chs[c].paras.length - 1);
    final ctl = TextEditingController(text: 'Marcador ${b.marks.length + 1}');
    final prev = chs[c].paras[p];
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: Text('Nuevo marcador', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 24)),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(prev.length > 110 ? '${prev.substring(0, 110)}...' : prev, style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 12),
        TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(hintText: 'Nombre del marcador o capítulo')),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar'))],
    ));
    if (ok != true || ctl.text.trim().isEmpty) return;
    final now = DateTime.now();
    b.marks.add(Mark(id: now.microsecondsSinceEpoch.toString(), name: ctl.text.trim(), ch: c, p: p, ts: now.millisecondsSinceEpoch));
    store.change();
    if (mounted) setState(() {});
    msg('Marcador agregado en Cap. ${c + 1}');
  }

  Future<void> _renameMark(Mark m) async {
    final ctl = TextEditingController(text: m.name);
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: Text('Cambiar nombre', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 24)),
      content: TextField(controller: ctl, autofocus: true),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar'))],
    ));
    if (ok != true || ctl.text.trim().isEmpty) return;
    m.name = ctl.text.trim();
    m.ts = DateTime.now().millisecondsSinceEpoch;
    store.change();
    if (mounted) setState(() {});
  }

  void _removeMark(Mark m) {
    b.marks.remove(m);
    store.deletedNotes.add(m.id);
    store.change();
    if (mounted) setState(() {});
  }

  void _markMenu(Mark m) => showModalBottomSheet(context: context, builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [const Icon(Icons.bookmark, color: kAccent), const SizedBox(width: 8), Expanded(child: Text(m.name, style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 22)))]),
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: () { Navigator.pop(ctx); _renameMark(m); }, icon: const Icon(Icons.edit_outlined), label: const Text('Cambiar nombre')),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: () { Navigator.pop(ctx); _removeMark(m); }, icon: const Icon(Icons.bookmark_remove_outlined), label: const Text('Quitar marcador')),
        ]),
      ));

  Widget _markChip(Mark m) => Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 10),
        child: GestureDetector(
          onTap: () => _markMenu(m),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(color: kAccent.withOpacity(.18), borderRadius: BorderRadius.circular(14)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.bookmark, size: 16, color: kAccent),
              const SizedBox(width: 6),
              Flexible(child: Text(m.name, style: TextStyle(fontWeight: FontWeight.w700, color: _fg))),
            ]),
          ),
        ),
      );

  Widget _drawer() {
    final nav = _nav();
    final ni = _navIdx(nav);
    return Drawer(
      backgroundColor: kBg,
      child: SafeArea(child: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(24, 24, 24, 10), child: Align(alignment: Alignment.centerLeft, child: Text('Capítulos', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 30)))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: FilledButton.tonalIcon(onPressed: () { Navigator.pop(context); _addMark(); }, icon: const Icon(Icons.bookmark_add_outlined), label: const Text('Agregar marcador aquí')),
        ),
        SwitchListTile(
          dense: true,
          title: const Text('Usar solo mis marcadores'),
          subtitle: const Text('Útil si los capítulos no se detectan bien', style: TextStyle(fontSize: 11)),
          value: b.marksOnly,
          onChanged: (v) { setState(() => b.marksOnly = v); store.change(); },
        ),
        const Divider(height: 1),
        Expanded(child: nav.isEmpty
            ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Aún no hay marcadores. Agrega uno donde empiece cada capítulo.', textAlign: TextAlign.center)))
            : ScrollablePositionedList.builder(
                itemScrollController: _dc,
                initialScrollIndex: ni < 0 ? 0 : ni, // abre el índice en el capítulo donde vas
                initialAlignment: .3,
                itemCount: nav.length,
                itemBuilder: (c, i) {
                  final n = nav[i];
                  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
                  if (n.m == null) {
                    return ListTile(
                      selected: i == ni,
                      selectedTileColor: kPinkLight,
                      shape: shape,
                      title: Text(n.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () { Navigator.pop(context); goTo(n.c, n.p); },
                    );
                  }
                  return ListTile(
                    selected: i == ni,
                    selectedTileColor: kPinkLight,
                    shape: shape,
                    leading: const Icon(Icons.bookmark, color: kAccent),
                    title: Text(n.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text('Cap. ${n.c + 1}', style: const TextStyle(fontSize: 11)),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) { if (v == 'r') { _renameMark(n.m!); } else { _removeMark(n.m!); } },
                      itemBuilder: (_) => const [PopupMenuItem(value: 'r', child: Text('Cambiar nombre')), PopupMenuItem(value: 'd', child: Text('Quitar marcador'))],
                    ),
                    onTap: () { Navigator.pop(context); goTo(n.c, n.p); },
                  );
                },
              )),
        // Añadir un capítulo nuevo al final del libro
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
          child: Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: () async {
                if (b.isNovel) { await addChapterTo(context, b); } else { await addChapterToBook(context, b); }
                await _reload();
              },
              icon: const Icon(Icons.add),
              label: const Text('Añadir capítulo'),
            ),
          ),
        ),
      ])),
    );
  }

  void _allNotes() {
    showModalBottomSheet(context: context, isScrollControlled: true, builder: (_) => StatefulBuilder(builder: (ctx, set) {
      final all = [...b.notes]..sort((a, c) => a.ch != c.ch ? a.ch.compareTo(c.ch) : a.p != c.p ? a.p.compareTo(c.p) : a.start.compareTo(c.start));
      final marks = all.where((n) => n.marked && n.note.isEmpty).toList(); // solo subrayado
      final notes = all.where((n) => n.note.isNotEmpty).toList();          // todo lo que tiene nota
      return SizedBox(
        height: MediaQuery.of(ctx).size.height * .78,
        child: DefaultTabController(
          length: 2,
          child: Column(children: [
            Padding(padding: const EdgeInsets.fromLTRB(18, 14, 12, 8), child: Row(children: [
              Expanded(child: Text('Subrayados y notas', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 24))),
              TextButton.icon(
                onPressed: () => exportBookNotes(context, b),
                icon: const Icon(Icons.ios_share, size: 18),
                label: const Text('Exportar'),
              ),
            ])),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Container(
                height: 44,
                decoration: BoxDecoration(color: Colors.white.withOpacity(.8), borderRadius: BorderRadius.circular(22)),
                child: TabBar(
                  indicatorSize: TabBarIndicatorSize.tab,
                  dividerColor: Colors.transparent,
                  labelColor: ink,
                  indicatorPadding: const EdgeInsets.all(4),
                  indicator: BoxDecoration(color: const Color(0xFFFFC8DD), borderRadius: BorderRadius.circular(20)),
                  tabs: [Tab(text: 'Subrayados (${marks.length})'), Tab(text: 'Notas (${notes.length})')],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(child: TabBarView(children: [
              marks.isEmpty
                  ? const Center(child: Text('Aún no hay subrayados'))
                  : ListView(children: [
                      for (final n in marks) Container(
                        margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                        decoration: BoxDecoration(color: hl[n.color].withOpacity(.28), borderRadius: BorderRadius.circular(20)),
                        child: ListTile(
                          leading: CircleAvatar(backgroundColor: hl[n.color]),
                          title: Text(_q(n.text), maxLines: 3, overflow: TextOverflow.ellipsis),
                          subtitle: Text('Cap. ${n.ch + 1}', style: const TextStyle(fontSize: 11)),
                          onTap: () { Navigator.pop(ctx); _goToNote(n); },
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(icon: const Icon(Icons.palette_outlined), onPressed: () async { await _editColor(n); set(() {}); }),
                            IconButton(icon: const Icon(Icons.delete_outline), onPressed: () { _removeNote(n); set(() {}); }),
                          ]),
                        ),
                      ),
                    ]),
              notes.isEmpty
                  ? const Center(child: Text('Aún no hay notas'))
                  : ListView(children: [
                      for (final n in notes) Container(
                        margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                        decoration: BoxDecoration(color: hl[n.color].withOpacity(.28), borderRadius: BorderRadius.circular(20)),
                        child: ListTile(
                          leading: CircleAvatar(backgroundColor: hl[n.color], child: const Icon(Icons.mode_comment_outlined, size: 18, color: ink)),
                          title: Text(n.note, maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(_q(n.text), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                            Text('Cap. ${n.ch + 1}', style: const TextStyle(fontSize: 11)),
                          ]),
                          onTap: () { Navigator.pop(ctx); _goToNote(n); },
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(icon: const Icon(Icons.edit_outlined), onPressed: () async { await _editNote(n); set(() {}); }),
                            IconButton(icon: const Icon(Icons.delete_outline), onPressed: () { _dropNote(n); set(() {}); }),
                          ]),
                        ),
                      ),
                    ]),
            ])),
          ]),
        ),
      );
    }));
  }

  void _settings() => showModalBottomSheet(context: context, isScrollControlled: true, builder: (_) => StatefulBuilder(builder: (ctx, set) => SingleChildScrollView(child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Apariencia', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 24)),
          const SizedBox(height: 12),
          const Text('Modo de lectura'),
          const SizedBox(height: 6),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: true, label: Text('Continuo')), ButtonSegment(value: false, label: Text('Por capítulo'))],
            selected: {store.cont},
            onSelectionChanged: (s) { _setMode(s.first); set(() {}); },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Mostrar imágenes'),
            subtitle: const Text('Las ilustraciones de los EPUB', style: TextStyle(fontSize: 11)),
            value: store.showImages,
            onChanged: (v) { store.showImages = v; store.change(); set(() {}); },
          ),
          const SizedBox(height: 8),
          const Text('Tamaño de letra'),
          Slider(min: 12, max: 36, value: store.size, onChanged: (v) { store.size = v; store.change(); set(() {}); }),
          const Text('Fuente'),
          const SizedBox(height: 6),
          Wrap(spacing: 6, children: [for (final f in fonts) ChoiceChip(label: Text(f), selected: store.font == f, onSelected: (_) { store.font = f; store.change(); set(() {}); })]),
          const SizedBox(height: 14),
          const Text('Fondo'),
          Wrap(children: [for (var k = 0; k < bgs.length; k++) GestureDetector(onTap: () { store.bg = k; store.change(); set(() {}); }, child: Container(margin: const EdgeInsets.all(6), width: 40, height: 40, decoration: BoxDecoration(color: bgs[k], shape: BoxShape.circle, border: Border.all(width: store.bg == k ? 3 : 1, color: store.bg == k ? kAccent : Colors.black12))))]),
          const SizedBox(height: 8),
          ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.ios_share), title: const Text('Exportar o compartir el archivo'), onTap: () { Navigator.pop(ctx); _exportBook(); }),
        ]),
      ))));

  Widget _roundBtn(IconData i, VoidCallback? f, String tip) => IconButton(
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        icon: Icon(i, size: 22, color: _fg.withOpacity(.85)),
        onPressed: f,
      );

  // Pie de página: barrita fina de avance, "Capítulo X de Y" a la izquierda y el porcentaje a la derecha
  Widget _footer() {
    final total = chs.length < 1 ? 1 : chs.length;
    final cur = (ch + 1).clamp(1, total);
    final st = sans(11, color: _fg.withOpacity(.6), weight: FontWeight.w600);
    return Positioned(
      left: 0, right: 0, bottom: 0,
      child: Container(
        color: bgs[store.bg],
        child: SafeArea(top: false, child: Center(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 6, 28, 8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ClipRRect(borderRadius: BorderRadius.circular(2), child: LinearProgressIndicator(value: b.pct.clamp(0.0, 1.0), minHeight: 2, backgroundColor: _fg.withOpacity(.12), color: kPink)),
              const SizedBox(height: 6),
              Row(children: [Text('Capítulo $cur de $total', style: st), const Spacer(), Text('${(b.pct * 100).round()}%', style: st)]),
            ]),
          ),
        ))),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (_, __) {
        if (loading) {
          return Scaffold(
            appBar: AppBar(
              leading: IconButton(tooltip: 'Volver a la biblioteca', icon: const Icon(Icons.arrow_back), onPressed: _back),
              title: Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            body: Center(child: loadErr == null
                ? const CircularProgressIndicator()
                : Padding(padding: const EdgeInsets.all(24), child: Text('No pude abrir este libro: $loadErr', textAlign: TextAlign.center))),
          );
        }
        final translated = tr.containsKey(ch);
        return Scaffold(
          key: sk,
          onDrawerChanged: (open) {
            // cada vez que se abre el índice, se coloca en el capítulo actual
            if (!open) return;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final nav = _nav();
              final ni = _navIdx(nav);
              if (_dc.isAttached && ni >= 0) _dc.jumpTo(index: ni, alignment: .3);
            });
          },
          backgroundColor: bgs[store.bg],
          appBar: AppBar(
            backgroundColor: bgs[store.bg],
            foregroundColor: _fg,
            elevation: 0,
            scrolledUnderElevation: 0,
            leadingWidth: 56,
            leading: _roundBtn(Icons.arrow_back, _back, 'Volver a la biblioteca'),
            centerTitle: true,
            title: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: serif(16, color: _fg)),
              Text(chs[ch.clamp(0, chs.length - 1)].title, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(11, color: _fg.withOpacity(.6))),
            ]),
            actions: [
              _roundBtn(Icons.format_list_bulleted, () => sk.currentState?.openDrawer(), 'Capítulos y marcadores'),
              _roundBtn(busy ? Icons.close : (translated ? Icons.undo : Icons.translate), _transChapter, busy ? 'Cancelar traducción' : (translated ? 'Quitar traducción' : 'Traducir capítulo')),
              _roundBtn(Icons.sticky_note_2_outlined, _allNotes, 'Subrayados y notas'),
              _roundBtn(Icons.text_fields, _settings, 'Letra y fondo'),
              const SizedBox(width: 4),
            ],
            bottom: busy ? const PreferredSize(preferredSize: Size.fromHeight(3), child: LinearProgressIndicator(minHeight: 3, color: kAccent)) : null,
          ),
          drawer: _drawer(),
          body: Stack(children: [
            Positioned.fill(child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: _wrapSel(ScrollablePositionedList.builder(
                key: _listKey,
                minCacheExtent: 4000,
                padding: const EdgeInsets.fromLTRB(28, 8, 28, 64),
                itemCount: _count(),
                initialScrollIndex: _start.clamp(0, _count() - 1),
                itemScrollController: ic,
                itemPositionsListener: ip,
                itemBuilder: (c, k) {
                  final (cap, p) = _at(k);
                  if (cap < 0 || cap >= chs.length) return const SizedBox.shrink();
                  return p < 0 ? _header(cap) : _para(cap, p);
                },
              )),
            ))),
            _footer(),
          ]),
        );
      });
}
