import 'dart:io';
import 'dart:math';
import 'package:path/path.dart' as pth;
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'epub_tools.dart';
import 'pdf_images.dart';

// Convierte un PDF en EPUB manteniendo párrafos, diálogos, títulos y capítulos.
// Va escribiendo el EPUB por partes ("instantáneas") para que el libro se pueda leer mientras se carga.
class _L {
  final String text;
  final double top, bottom, left, right, size;
  final int page;
  _L(this.text, this.top, this.bottom, this.left, this.right, this.size, this.page);
}

class _B {
  String text;
  final bool head;
  final double size;
  final int page;
  _B(this.text, this.head, this.size, this.page);
}

final _strong = RegExp(r'[.!?…"”»)\]’]\s*$');
final _opener = RegExp(r'^["“«‘—–\[]');
final _chapRe = RegExp(r'^\s*(chapter|cap[ií]tulo|cap\.|parte|part|libro|book|pr[oó]logo|prologue|ep[ií]logo|epilogue|ep\.|episodio|episode|acto|act|secci[oó]n|section)\b', caseSensitive: false);
final _strictHead = RegExp(r'^\s*(episodio|episode|cap[ií]tulo|chapter|cap\.?|ep\.?)\s*[\dIVXLC]+\b.{0,50}$', caseSensitive: false);
final _letters = RegExp(r'[A-Za-zÀ-ÿ]{3,}');
final _numLine = RegExp(r'^[-–—\s]*\d{1,4}[-–—\s]*$');

// Limpia el texto de una línea: sin espacios antes de la puntuación ni después de ¡ ¿ ( y nombres como Soo-hwan (no "Soo - hwan")
String _fixText(String t) {
  var s = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  s = s.replaceAllMapped(RegExp(r'\s+([,.;:!?%)\]])'), (m) => m[1]!);
  s = s.replaceAllMapped(RegExp(r'([¡¿(\[«“])\s+'), (m) => m[1]!);
  s = s.replaceAllMapped(RegExp(r'([A-Za-zÀ-ÿ]) - (?=[A-Za-zÀ-ÿ])'), (m) => '${m[1]}-');
  return s;
}

// Algunos PDF (por ejemplo los hechos con "Imprimir como PDF" del navegador) no guardan los espacios como letras:
// solo dejan un hueco entre palabras. Si la línea sale sin espacios, se reconstruyen con la posición de cada letra.
String? _fromGlyphs(TextLine l) {
  final gl = <dynamic>[];
  for (final w in l.wordCollection) {
    final dynamic ww = w;
    final g = ww.glyphs;
    if (g is Iterable) gl.addAll(g);
  }
  if (gl.length < 5) return null;
  final fs = l.fontSize;
  final sb = StringBuffer();
  double? prevRight;
  var lastSpace = true;
  for (final dynamic g in gl) {
    final String t = g.text as String;
    final dynamic bb = g.bounds;
    final double left = (bb.left as num).toDouble();
    final double right = (bb.right as num).toDouble();
    if (t.trim().isEmpty) {
      if (!lastSpace) { sb.write(' '); lastSpace = true; }
      prevRight = right;
      continue;
    }
    if (prevRight != null && !lastSpace && left - prevRight > fs * 0.15) { sb.write(' '); lastSpace = true; }
    sb.write(t);
    lastSpace = false;
    prevRight = right;
  }
  return sb.toString().trim();
}

String _lineText(TextLine l) {
  var t = l.wordCollection.isNotEmpty ? l.wordCollection.map((w) => w.text).join(' ') : l.text;
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.length >= 25 && ' '.allMatches(t).length < t.length * .07) {
    try {
      final r = _fromGlyphs(l);
      if (r != null && ' '.allMatches(r).length > ' '.allMatches(t).length) {
        t = r.replaceAllMapped(RegExp(r'([a-zà-ÿ][.!?…])([A-ZÁÉÍÓÚÑ¿¡])'), (m) => '${m[1]} ${m[2]}');
      }
    } catch (_) {}
  }
  return _fixText(t);
}

String _norm(String s) => s.replaceAll(RegExp(r'\d+'), '#').trim().toLowerCase();
String _cap(String s) => s.length > 80 ? '${s.substring(0, 77)}...' : s;

String _joinLines(String a, String b) {
  if (RegExp(r'[A-Za-zÀ-ÿ]-$').hasMatch(a) && b.isNotEmpty && RegExp(r'^[a-zà-ÿ]').hasMatch(b)) {
    return a.substring(0, a.length - 1) + b; // palabra cortada con guion al final de la línea
  }
  return '$a $b';
}

// Capítulos: por títulos detectados; si no hay, por hojas (de 10 en 10)
List<Chap> _chaptersFrom(List<_B> blocks, double body, int pagesDone, bool last) {
  bool isChapter(_B b) => b.head && (_chapRe.hasMatch(b.text) || b.size >= body * 1.4);
  final chapters = <Chap>[];
  if (blocks.where(isChapter).length >= 2) {
    var title = 'Inicio';
    var paras = <String>[];
    var lastHead = false;
    void close() {
      if (paras.isNotEmpty) chapters.add(Chap(_cap(title), paras));
      paras = <String>[];
    }
    for (final b in blocks) {
      if (isChapter(b)) {
        if (lastHead && paras.isEmpty) {
          title = '$title - ${b.text}'; // títulos seguidos: se unen
        } else {
          close();
          title = b.text;
        }
        lastHead = true;
      } else {
        paras.add(b.text);
        lastHead = false;
      }
    }
    close();
  }
  if (chapters.length < 2) {
    chapters.clear();
    for (var s = 0; s < pagesDone; s += 10) {
      final e = min(s + 9, pagesDone - 1);
      final ps = blocks.where((b) => b.page >= s && b.page <= e).map((b) => b.text).toList();
      if (ps.isNotEmpty) chapters.add(Chap('Hojas ${s + 1}-${e + 1}', ps));
    }
  }
  // Capítulos larguísimos (PDF de cientos de páginas con pocos títulos): se parten en partes de ~25 mil letras para que el lector y la traducción no se vuelvan pesados
  const maxChars = 40000, partChars = 25000;
  final split = <Chap>[];
  for (final c in chapters) {
    var total = 0;
    for (final t in c.paras) { total += t.length; }
    if (total <= maxChars) { split.add(c); continue; }
    var part = 1, acc = 0;
    var cur = <String>[];
    for (final t in c.paras) {
      if (acc >= partChars && cur.isNotEmpty) {
        split.add(Chap(part == 1 ? c.title : '${_cap(c.title)} ($part)', cur));
        part++;
        cur = <String>[];
        acc = 0;
      }
      cur.add(t);
      acc += t.length;
    }
    if (cur.isNotEmpty) split.add(Chap(part == 1 ? c.title : '${_cap(c.title)} ($part)', cur));
  }
  chapters
    ..clear()
    ..addAll(split);
  if (chapters.isEmpty) {
    chapters.add(last
        ? Chap('Sin texto', ['No pude extraer texto de este PDF. Si es un escaneo (fotos de páginas), necesita reconocimiento de texto (OCR).'])
        : Chap('Cargando...', ['Aún no hay texto en esta parte; el libro sigue cargando.']));
  }
  return chapters;
}

Future<String> pdfToEpub(String src, String dest, {void Function(int done, int total)? onProgress, void Function(int done, int total)? onSnapshot}) async {
  final fileBytes = await File(src).readAsBytes();
  var doc = PdfDocument(inputBytes: fileBytes);
  var ext = PdfTextExtractor(doc);
  final n = doc.pages.count;
  final title = pth.basenameWithoutExtension(src);
  // La altura de cada hoja se pide solo cuando se lee esa hoja (en un PDF de 1700 hojas, pedirlas todas de golpe gasta mucha memoria)
  final defaultH = doc.pages[0].size.height;
  final heights = <int, double>{};
  double hp(int p) => heights[p] ?? defaultH;
  // En PDF muy largos el lector de PDF acumula memoria hoja tras hoja y el sistema termina cerrando la conversión a la mitad:
  // cada cierto número de hojas se vuelve a abrir el documento para liberar esa memoria
  void reopen() {
    try { doc.dispose(); } catch (_) {}
    doc = PdfDocument(inputBytes: fileBytes);
    ext = PdfTextExtractor(doc);
  }
  final fallback = <int, List<String>>{};

  // ---- Imágenes del PDF: se quitan las que se repiten en muchas páginas (marcas de agua, logos) y las diminutas ----
  final idx = PdfImageIndex.tryParse(fileBytes);
  final pageImgs = <List<PdfImg>>[];
  final extra = <String, List<int>>{};
  var extraBytes = 0;
  if (idx != null && idx.pages.length == n) {
    final freq = <int, int>{};
    for (final pg in idx.pages) {
      for (final o in pg.map((e) => e.obj).toSet()) { freq[o] = (freq[o] ?? 0) + 1; }
    }
    final rep = max(5, (n * .15).ceil());
    for (final pg in idx.pages) {
      final keep = <PdfImg>[for (final im in pg) if ((n < 12 || (freq[im.obj] ?? 0) < rep) && im.w >= 90 && im.h >= 90) im];
      keep.sort((a, b) => a.top.compareTo(b.top));
      pageImgs.add(keep);
    }
  }
  String? addImage(PdfImg im) {
    final r = idx?.image(im.obj);
    if (r == null) return null;
    final key = 'pdf/${im.obj}.${r.ext}';
    if (!extra.containsKey(key)) {
      extra[key] = r.data;
      extraBytes += r.data.length;
    }
    return key;
  }

  List<_L> extract(int i) {
    final out = <_L>[];
    try { heights[i] = doc.pages[i].size.height; } catch (_) {}
    try {
      for (final l in ext.extractTextLines(startPageIndex: i, endPageIndex: i)) {
        final t = _lineText(l);
        if (t.isEmpty) continue;
        out.add(_L(t, l.bounds.top, l.bounds.bottom, l.bounds.left, l.bounds.right, l.fontSize, i));
      }
    } catch (_) {}
    if (out.isEmpty) {
      try {
        final raw = ext.extractText(startPageIndex: i, endPageIndex: i).replaceAll('\r', '');
        final ps = <String>[];
        for (final chunk in raw.split(RegExp(r'\n\s*\n'))) {
          final t = chunk.replaceAll('\n', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
          if (t.isNotEmpty) ps.add(t);
        }
        if (ps.isNotEmpty) fallback[i] = ps;
      } catch (_) {}
    }
    return out;
  }

  // Zona de encabezado y pie. Se ajusta con la muestra: si el texto del libro ocupa casi toda la hoja, la zona se achica
  // para no tomar renglones de la historia por encabezados repetidos
  var topK = .10, botK = .88;
  bool edge(_L l) => l.bottom < hp(l.page) * topK || l.top > hp(l.page) * botK;

  // ---- Muestra de las primeras páginas: tamaño de letra, largo de línea, encabezados repetidos ----
  final sampleN = min(n, 30);
  final cache = <int, List<_L>>{};
  final edgeNorms = <int, Set<String>>{}; // textos de encabezado/pie de cada página (para quitar los que se repiten)
  List<_L> pageRaw(int j) {
    final c = cache[j];
    if (c != null) return c;
    final r = extract(j);
    cache[j] = r;
    edgeNorms[j] = <String>{for (final l in r) if (edge(l)) _norm(l.text)};
    return r;
  }
  for (var i = 0; i < sampleN; i++) {
    pageRaw(i);
    onProgress?.call(i + 1, n);
  }
  final counts = <String, int>{};
  for (var i = 0; i < sampleN; i++) {
    final seen = <String>{};
    for (final l in cache[i]!) { if (edge(l)) seen.add(_norm(l.text)); }
    for (final s in seen) { counts[s] = (counts[s] ?? 0) + 1; }
  }
  final minRep = max(3, min(50, (sampleN * .2).ceil()));
  final repeated = <String>{for (final e in counts.entries) if (e.value >= minRep) e.key};
  {
    final r1 = <double>[], r2 = <double>[];
    for (var i = 0; i < sampleN; i++) {
      for (final l in cache[i]!) {
        if (l.text.length < 45) continue;
        if (edge(l) && (_numLine.hasMatch(l.text) || repeated.contains(_norm(l.text)))) continue;
        r1.add(l.top / hp(l.page));
        r2.add(l.bottom / hp(l.page));
      }
    }
    if (r1.length >= 30) {
      r1.sort();
      r2.sort();
      topK = min(.10, max(0.0, r1[(r1.length * .03).floor()] - .005));
      botK = min(.99, max(.88, r2[min(r2.length - 1, (r2.length * .97).floor())] + .005));
      for (var i = 0; i < sampleN; i++) { edgeNorms[i] = <String>{for (final l in cache[i]!) if (edge(l)) _norm(l.text)}; }
    }
  }
  List<_L> clean(List<_L> pg) => pg.where((l) => !(edge(l) && (_numLine.hasMatch(l.text) || repeated.contains(_norm(l.text))))).toList();

  final hist = <double, int>{};
  final lens = <int>[];
  final pitches = <double>[];
  final samplePages = <List<_L>>[for (var i = 0; i < sampleN; i++) clean(cache[i]!)];
  for (final pg in samplePages) {
    for (final l in pg) {
      final key = (l.size * 2).round() / 2;
      hist[key] = (hist[key] ?? 0) + l.text.length;
    }
  }
  var body = 11.0, best = 0;
  hist.forEach((key, v) { if (v > best) { best = v; body = key; } });
  for (final pg in samplePages) {
    final b = pg.where((l) => l.size < body * 1.25).toList();
    for (final l in b) { lens.add(l.text.length); }
    for (var k = 1; k < b.length; k++) {
      final pt = b[k].top - b[k - 1].top;
      if (pt >= body * .8 && pt <= body * 4) pitches.add(pt);
    }
  }
  lens.sort();
  pitches.sort();
  final fullLen = lens.isEmpty ? 80 : lens[min(lens.length - 1, (lens.length * .9).floor())];
  // espaciado normal entre líneas de un mismo párrafo: el menor valor que aparece con frecuencia (unos pocos valores raros no cuentan)
  var p0 = body * 1.2;
  if (pitches.isNotEmpty) {
    final bins = <int, int>{};
    for (final pt in pitches) { final k = pt.round(); bins[k] = (bins[k] ?? 0) + 1; }
    final keys = bins.keys.toList()..sort();
    final need = max(3, (pitches.length * .15).ceil());
    var chosen = keys.last;
    for (final k in keys) {
      if ((bins[k - 1] ?? 0) + bins[k]! + (bins[k + 1] ?? 0) >= need) { chosen = k; break; }
    }
    p0 = chosen.toDouble();
  }

  // ---- Armado de párrafos, página por página ----
  final blocks = <_B>[];
  String? cur;
  var curPage = 0;
  _L? prev;
  var prevHead = false;
  var prevHeadSize = 0.0;
  void flush() {
    if (cur != null && cur!.trim().isNotEmpty) blocks.add(_B(cur!.trim(), false, body, curPage));
    cur = null;
  }

  Future<void> snap(int done, bool last) async {
    final view = <_B>[...blocks];
    if (cur != null && cur!.trim().isNotEmpty) view.add(_B(cur!.trim(), false, body, curPage));
    final chapters = _chaptersFrom(view, body, done, last);
    final tmp = '$dest.tmp';
    try {
      await buildEpub(tmp, title, '', chapters, extra: extra);
      for (var attempt = 1; attempt <= 6; attempt++) {
        try {
          await File(tmp).rename(dest);
          break;
        } catch (_) {
          try {
            await File(tmp).copy(dest);
            try { await File(tmp).delete(); } catch (_) {}
            break;
          } catch (_) {
            if (attempt == 6) rethrow;
            await Future.delayed(const Duration(milliseconds: 500)); // el lector puede tener el archivo abierto un instante
          }
        }
      }
    } catch (_) {
      if (last) rethrow; // una instantánea intermedia que falla no detiene la conversión
      return;
    }
    onSnapshot?.call(done, n);
  }

  var nextSnap = min(n, 10); // instantáneas cada vez más espaciadas: cada una reescribe todo el libro, y en uno de mil páginas serían demasiadas
  for (var i = 0; i < n; i++) {
    if (n > 150 && i > 0 && i % 120 == 0) reopen();
    final raw = pageRaw(i);
    for (var j = i + 1; j <= i + 2 && j < n; j++) { pageRaw(j); }
    if (i >= sampleN) onProgress?.call(i + 1, n);
    if (i % 4 == 0) await Future<void>.delayed(Duration.zero); // deja respirar al proceso (permite pausar)
    // Encabezados y pies que se repiten en páginas cercanas (a veces alternan: página par / impar)
    final near = <String>{for (final j in [i - 2, i - 1, i + 1, i + 2]) ...(edgeNorms[j] ?? const <String>{})};
    cache.remove(i);
    final pg = raw.where((l) {
      if (l.bottom < hp(l.page) * topK && l.size <= body * .95 && l.text.length < 70) return false; // encabezado corrido (letra más chica que el texto)
      return !(edge(l) && (_numLine.hasMatch(l.text) || repeated.contains(_norm(l.text)) || near.contains(_norm(l.text))));
    }).toList();
    final imgs = i < pageImgs.length ? pageImgs[i] : const <PdfImg>[];
    var ii = 0;
    double? lastBottom;
    var lastW = 0.0;
    // las imágenes se colocan en su lugar: antes de la primera línea de texto que queda debajo de ellas
    void emitImages(double? beforeTop) {
      while (ii < imgs.length && (beforeTop == null || imgs[ii].top <= beforeTop)) {
        final im = imgs[ii];
        final key = addImage(im);
        ii++;
        if (key == null) continue;
        // franjas de una misma ilustración (una debajo de otra) se pegan sin espacio
        final join = lastBottom != null && (im.top - lastBottom!).abs() <= 4 && (im.w - lastW).abs() <= im.w * .08;
        flush();
        blocks.add(_B('$kImg$key${join ? '|join' : ''}', false, body, i));
        lastBottom = im.bottom;
        lastW = im.w;
        prevHead = false;
      }
    }
    if (pg.isEmpty) {
      flush(); // una página sin texto (ilustración) corta el párrafo
      final fb = fallback[i];
      if (fb != null) { flush(); for (final t in fb) { blocks.add(_B(t, false, body, i)); } }
      prev = null;
      emitImages(null);
    } else {
      final lefts = pg.where((l) => l.size <= body * 1.1).map((l) => l.left).toList()..sort();
      final baseLeft = lefts.isEmpty ? pg.first.left : lefts[lefts.length ~/ 2];
      for (final l in pg) {
        emitImages(l.top);
        final head = (l.size >= body * 1.25 && l.text.length < 140) || (l.text.length < 60 && _strictHead.hasMatch(l.text));
        if (head && !_letters.hasMatch(l.text)) {
          // separador de escena (^^^, ***): es un párrafo suelto, no un título
          flush();
          blocks.add(_B(l.text, false, body, i));
          prev = l;
          prevHead = false;
          continue;
        }
        if (head) {
          if (prevHead && prev != null && prev.page == l.page && blocks.isNotEmpty && blocks.last.head && (l.size - prevHeadSize).abs() < .6) {
            blocks.last.text = '${blocks.last.text} ${l.text}';
          } else {
            flush();
            blocks.add(_B(l.text, true, l.size, i));
          }
          prev = l;
          prevHead = true;
          prevHeadSize = l.size;
          continue;
        }
        if (cur == null) {
          cur = l.text;
          curPage = i;
        } else {
          final pv = prev;
          var brk = false;
          final ends = _strong.hasMatch(cur!);
          final short = pv != null && pv.text.length < fullLen * .82;
          if (pv == null || prevHead) {
            brk = true;
          } else if (pv.page == l.page && (l.top - pv.top) > p0 * 1.35 && (l.top - pv.top) - p0 > body * .35 && (ends || (l.top - pv.top) > p0 * 1.9)) {
            brk = true; // línea en blanco entre párrafos
          } else if (ends && short) {
            brk = true; // la línea anterior quedó corta y cerró la frase
          } else if (ends && _opener.hasMatch(l.text)) {
            brk = true; // empieza un diálogo
          } else if (ends && (l.left - baseLeft) > body * .9) {
            brk = true; // sangría
          }
          if (brk) {
            flush();
            cur = l.text;
            curPage = i;
          } else {
            cur = _joinLines(cur!, l.text);
          }
        }
        prev = l;
        prevHead = false;
      }
      emitImages(null);
    }
    final done = i + 1;
    if (done >= nextSnap) {
      if (done < n) await snap(done, false); // instantánea: ya se puede leer hasta aquí
      final step = extraBytes > 30 * 1024 * 1024 ? 200 : 60;
      nextSnap = nextSnap < 60 ? 60 : max(nextSnap + step, (nextSnap * 1.5).round());
    }
  }
  flush();
  doc.dispose();
  await snap(n, true);
  return dest;
}
