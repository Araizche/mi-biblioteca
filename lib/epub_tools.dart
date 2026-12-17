import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:archive/archive_io.dart';
import 'package:html/dom.dart' show Text;
import 'package:html/parser.dart' show parse;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

// Los párrafos que empiezan con esta marca son imágenes (el resto del texto es la ruta dentro del EPUB)
const kImg = '<<IMG>>';

// ===================== Modelos =====================
class Chap {
  final String title;
  final List<String> paras;
  Chap(this.title, this.paras);
}

class EpubMeta {
  final String title, author, lang;
  const EpubMeta(this.title, this.author, this.lang);
}

class EpubData {
  final EpubMeta meta;
  final List<Chap> chapters;
  EpubData(this.meta, this.chapters);
}

String _dec(String s) { try { return Uri.decodeFull(s); } catch (_) { return s; } }
String _x(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

final _chapRe = RegExp(r'^\s*(chapter|cap[ií]tulo|cap\.|parte|part|libro|book|pr[oó]logo|prologue|ep[ií]logo|epilogue|ep\.|episodio|episode|acto|act|secci[oó]n|section|ch\.?)\b', caseSensitive: false);

// ===================== Lectura del ZIP (sin cargar las imágenes) =====================
class _Pkg {
  final InputFileStream _in;
  final Archive arc;
  final Map<String, ArchiveFile> _n = {}, _l = {};
  _Pkg._(this._in, this.arc) {
    for (final f in arc.files) {
      if (f.isFile) { _n[f.name] = f; _l[f.name.toLowerCase()] = f; }
    }
  }
  factory _Pkg(String path) {
    final s = InputFileStream(path);
    return _Pkg._(s, ZipDecoder().decodeBuffer(s));
  }
  ArchiveFile? find(String name) {
    final d = _dec(name);
    return _n[name] ?? _n[d] ?? _l[name.toLowerCase()] ?? _l[d.toLowerCase()];
  }
  List<int>? bytes(String name) {
    final f = find(name);
    if (f == null) return null;
    final c = f.content;
    return c is List<int> ? c : null;
  }
  String? text(String name) {
    final b = bytes(name);
    if (b == null) return null;
    var t = utf8.decode(b, allowMalformed: true);
    if (t.startsWith('\uFEFF')) t = t.substring(1); // algunos EPUB traen marca BOM
    return t;
  }
  Iterable<String> get names => _n.keys;
  void close() { try { _in.close(); } catch (_) {} }
}

class _Item {
  final String id, href, type, props, path;
  _Item(this.id, this.href, this.type, this.props, this.path);
  bool get isNav => props.split(' ').contains('nav');
}

class _Opf {
  String title = '', author = '', lang = '', base = '.';
  String? tocId, coverId;
  final Map<String, _Item> man = {};
  final List<String> spine = [];
}

class _Toc {
  final String title, path;
  _Toc(this.title, this.path);
}

String _join(String base, String href) => p.posix.normalize(p.posix.join(base, _dec(href.split('#').first)));

_Opf _readOpf(_Pkg k) {
  final cont = k.text('META-INF/container.xml');
  String? opfPath = cont == null ? null : RegExp(r'full-path\s*=\s*"([^"]+)"').firstMatch(cont)?.group(1);
  if (opfPath == null || k.find(opfPath) == null) {
    opfPath = k.names.firstWhere((n) => n.toLowerCase().endsWith('.opf'), orElse: () => '');
  }
  if (opfPath.isEmpty) throw Exception('El archivo no parece un EPUB válido');
  final doc = XmlDocument.parse(k.text(opfPath) ?? '');
  final o = _Opf()..base = p.posix.dirname(opfPath);
  String first(String tag) {
    final e = doc.findAllElements(tag);
    return e.isEmpty ? '' : e.first.innerText.trim();
  }
  o.title = first('title');
  o.author = first('creator');
  o.lang = first('language');
  for (final e in doc.findAllElements('item')) {
    final id = e.getAttribute('id') ?? '';
    final href = e.getAttribute('href') ?? '';
    if (id.isEmpty || href.isEmpty) continue;
    o.man[id] = _Item(id, href, e.getAttribute('media-type') ?? '', e.getAttribute('properties') ?? '', _join(o.base, href));
  }
  for (final e in doc.findAllElements('itemref')) {
    final r = e.getAttribute('idref');
    if (r != null) o.spine.add(r);
  }
  for (final e in doc.findAllElements('spine')) { o.tocId = e.getAttribute('toc'); }
  for (final e in doc.findAllElements('meta')) {
    if (e.getAttribute('name') == 'cover') o.coverId = e.getAttribute('content');
  }
  return o;
}

List<_Toc> _readToc(_Pkg k, _Opf o) {
  // EPUB 3: documento de navegación
  for (final it in o.man.values.where((i) => i.isNav)) {
    final t = k.text(it.path);
    if (t == null) continue;
    try {
      final d = parse(t);
      final navs = d.querySelectorAll('nav');
      if (navs.isEmpty) continue;
      final nav = navs.firstWhere((n) => (n.attributes['epub:type'] ?? '').contains('toc'), orElse: () => navs.first);
      final dir = p.posix.dirname(it.path);
      final out = <_Toc>[];
      for (final a in nav.querySelectorAll('a')) {
        final h = a.attributes['href'];
        if (h == null || h.isEmpty) continue;
        out.add(_Toc(a.text.replaceAll(RegExp(r'\s+'), ' ').trim(), _join(dir, h)));
      }
      if (out.isNotEmpty) return out;
    } catch (_) {}
  }
  // EPUB 2: toc.ncx
  _Item? ncx = o.tocId != null ? o.man[o.tocId] : null;
  ncx ??= o.man.values.where((i) => i.type.contains('dtbncx')).firstOrNull;
  if (ncx != null) {
    final t = k.text(ncx.path);
    if (t != null) {
      try {
        final d = XmlDocument.parse(t);
        final dir = p.posix.dirname(ncx.path);
        final out = <_Toc>[];
        for (final np in d.findAllElements('navPoint')) {
          final label = np.findElements('navLabel').firstOrNull?.innerText.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
          final src = np.findElements('content').firstOrNull?.getAttribute('src');
          if (src == null) continue;
          out.add(_Toc(label, _join(dir, src)));
        }
        return out;
      } catch (_) {}
    }
  }
  return [];
}

class _Page {
  final List<String> paras;
  final String title;
  final bool startsWithHeading;
  final double linkRatio;
  final int chars;
  _Page(this.paras, this.title, this.startsWithHeading, this.linkRatio, this.chars);
}

const _blocks = 'p,div,h1,h2,h3,h4,h5,h6,li,blockquote,pre';
const _blocksImg = 'p,div,h1,h2,h3,h4,h5,h6,li,blockquote,pre,img,image';

final _endRe = RegExp(r'[.!?…"”»)\]’]\s*$');

// Si el EPUB viene con una línea por párrafo (típico de PDF mal convertido), vuelve a unir las líneas
List<String> _reflow(List<String> ps) {
  if (ps.length < 20) return ps;
  final ls = ps.map((e) => e.length).toList()..sort();
  final med = ls[ls.length ~/ 2];
  final noEnd = ps.where((t) => !RegExp(r'[.!?…"”»)\]’:]\s*$').hasMatch(t)).length;
  if (med > 75 || noEnd < ps.length * .6) return ps;
  final out = <String>[];
  var cur = '';
  for (final t in ps) {
    if (t.startsWith(kImg)) {
      if (cur.isNotEmpty) { out.add(cur); cur = ''; }
      out.add(t);
      continue;
    }
    cur = cur.isEmpty ? t : (RegExp(r'[A-Za-zÀ-ÿ]-$').hasMatch(cur) ? cur.substring(0, cur.length - 1) + t : '$cur $t');
    if (_endRe.hasMatch(t)) { out.add(cur); cur = ''; }
  }
  if (cur.isNotEmpty) out.add(cur);
  return out;
}

_Page _page(String html, String dir, _Pkg k) {
  final d = parse(html);
  d.querySelectorAll('script,style').forEach((e) => e.remove());
  for (final br in d.querySelectorAll('br')) { br.replaceWith(Text('\n')); } // cada salto de línea separa párrafos
  final paras = <String>[];
  var firstHead = false, titleSet = false;
  var title = '';
  for (final e in d.querySelectorAll(_blocksImg)) {
    final ln = e.localName;
    if (ln == 'img' || ln == 'image') {
      String? src;
      for (final en in e.attributes.entries) {
        final key = en.key.toString();
        if (key == 'src' || key.endsWith('href')) { src = en.value; break; }
      }
      if (src == null || src.isEmpty || src.startsWith('data:')) continue;
      final f = k.find(_join(dir, src));
      if (f == null || f.size < 2500) continue; // se omiten iconos y adornos diminutos
      final mk = '$kImg${f.name}${src.endsWith('#join') ? '|join' : ''}';
      if (paras.isEmpty || paras.last != mk) paras.add(mk);
      continue;
    }
    if (e.querySelector(_blocks) != null) continue; // solo los bloques de texto "hoja"
    final isHead = const ['h1', 'h2', 'h3'].contains(e.localName);
    for (final part in e.text.split('\n')) {
      final t = part.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (t.isEmpty) continue;
      if (isHead && title.isEmpty) title = t;
      if (!titleSet) { firstHead = isHead; titleSet = true; }
      paras.add(t);
    }
  }
  if (paras.isEmpty) {
    for (final l in (d.body?.text ?? '').split('\n')) {
      final t = l.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (t.isNotEmpty) paras.add(t);
    }
  }
  if (title.isEmpty) title = (d.querySelector('title')?.text ?? '').trim();
  final total = paras.where((t) => !t.startsWith(kImg)).fold<int>(0, (a, b) => a + b.length);
  final links = d.querySelectorAll('a').fold<int>(0, (a, e) => a + e.text.trim().length);
  return _Page(paras, title, firstHead, total == 0 ? 0 : links / total, total);
}

String _nameOf(String href) => p.posix.basenameWithoutExtension(_dec(href)).replaceAll(RegExp(r'[_\-]+'), ' ').trim();

List<Chap> _chapters(_Pkg k, _Opf o, List<_Toc> toc) {
  final byPath = <String, List<_Toc>>{};
  for (final t in toc) { byPath.putIfAbsent(t.path, () => []).add(t); }
  final out = <Chap>[];
  List<String>? cur;
  String? curTitle;
  void flush() {
    if (cur != null && cur!.isNotEmpty) out.add(Chap((curTitle ?? '').isEmpty ? 'Parte ${out.length + 1}' : curTitle!, _reflow(cur!)));
    cur = null;
    curTitle = null;
  }
  // 1) Se leen todas las páginas
  final pages = <MapEntry<_Item, _Page>>[];
  for (final id in o.spine) {
    final it = o.man[id];
    if (it == null || it.isNav) continue;
    if (!(it.type.contains('html') || it.type.contains('xml'))) continue;
    final html = k.text(it.path);
    if (html == null) continue;
    pages.add(MapEntry(it, _page(html, p.posix.dirname(it.path), k)));
  }
  // 2) Las imágenes que se repiten en muchos capítulos son adornos (logos, separadores) y se quitan
  if (pages.length >= 12) {
    final freq = <String, int>{};
    for (final e in pages) {
      for (final t in e.value.paras.toSet()) { if (t.startsWith(kImg)) freq[t] = (freq[t] ?? 0) + 1; }
    }
    final rep = max(5, (pages.length * .15).ceil());
    for (final e in pages) { e.value.paras.removeWhere((t) => t.startsWith(kImg) && (freq[t] ?? 0) >= rep); }
  }
  // 3) Se arman los capítulos
  for (final e in pages) {
    final it = e.key;
    final pg = e.value;
    if (pg.paras.isEmpty) continue;
    if (pg.linkRatio > .6 && pg.paras.length > 15) continue; // página de índice
    final entries = byPath[it.path];
    if (entries != null && entries.isNotEmpty) {
      flush();
      cur = List<String>.of(pg.paras);
      curTitle = entries.first.title.isNotEmpty ? entries.first.title : pg.title;
    } else if (cur == null) {
      cur = List<String>.of(pg.paras);
      curTitle = pg.title.isNotEmpty ? pg.title : _nameOf(it.href);
    } else if (pg.startsWithHeading && pg.chars > (toc.isEmpty ? 150 : 400)) {
      flush();
      cur = List<String>.of(pg.paras);
      curTitle = pg.title;
    } else if (toc.isEmpty && pg.chars >= 150) {
      flush();
      cur = List<String>.of(pg.paras);
      curTitle = pg.title.isNotEmpty ? pg.title : _nameOf(it.href);
    } else {
      cur!.addAll(pg.paras); // continuación del capítulo anterior
    }
  }
  flush();
  return out.length < 3 ? _resplit(out) : out;
}

// Si no se detectaron capítulos: busca títulos tipo "Capítulo 3" y, si no hay, parte el libro en bloques
List<Chap> _resplit(List<Chap> cs) {
  final all = <String>[];
  for (final c in cs) { all.addAll(c.paras); }
  if (all.length < 120) return cs;
  final idx = <int>[];
  for (var i = 0; i < all.length; i++) {
    if (all[i].length < 90 && _chapRe.hasMatch(all[i])) idx.add(i);
  }
  final out = <Chap>[];
  if (idx.length >= 2) {
    if (idx.first > 0) out.add(Chap('Inicio', all.sublist(0, idx.first)));
    for (var j = 0; j < idx.length; j++) {
      final s = idx[j] + 1, e = j + 1 < idx.length ? idx[j + 1] : all.length;
      if (s < e) out.add(Chap(all[idx[j]], all.sublist(s, e)));
    }
    return out.isEmpty ? cs : out;
  }
  for (var s = 0; s < all.length; s += 80) {
    out.add(Chap('Parte ${out.length + 1}', all.sublist(s, min(s + 80, all.length))));
  }
  return out;
}

List<int>? _cover(_Pkg k, _Opf o) {
  _Item? it = o.man.values.where((i) => i.props.split(' ').contains('cover-image')).firstOrNull;
  if (it == null && o.coverId != null) it = o.man[o.coverId];
  it ??= o.man.values.where((i) => i.type.startsWith('image') && (i.id.toLowerCase().contains('cover') || i.href.toLowerCase().contains('cover') || i.href.toLowerCase().contains('portada'))).firstOrNull;
  if (it != null && it.type.startsWith('image')) {
    final b = k.bytes(it.path);
    if (b != null && b.isNotEmpty) return b;
  }
  for (final id in o.spine.take(2)) {
    final h = o.man[id];
    final t = h == null ? null : k.text(h.path);
    if (h == null || t == null) continue;
    final m = RegExp(r'(?:src|href)\s*=\s*["\x27]([^"\x27]+\.(?:jpe?g|png|gif|webp))["\x27]', caseSensitive: false).firstMatch(t);
    if (m == null) continue;
    final b = k.bytes(_join(p.posix.dirname(h.path), m.group(1)!));
    if (b != null && b.isNotEmpty) return b;
  }
  return null;
}

// ===================== API pública (se llaman dentro de un Isolate) =====================
EpubData readEpub(String path) {
  final k = _Pkg(path);
  try {
    final o = _readOpf(k);
    final chs = _chapters(k, o, _readToc(k, o));
    return EpubData(EpubMeta(o.title, o.author, o.lang), chs);
  } finally {
    k.close();
  }
}

EpubMeta readEpubMeta(String path) {
  final k = _Pkg(path);
  try {
    final o = _readOpf(k);
    return EpubMeta(o.title, o.author, o.lang);
  } finally {
    k.close();
  }
}

List<int>? readEpubCover(String path) {
  try {
    final k = _Pkg(path);
    try {
      return _cover(k, _readOpf(k));
    } finally {
      k.close();
    }
  } catch (_) {
    return null;
  }
}

// ===================== Imágenes del EPUB (se leen cuando se necesitan) =====================
class EpubImages {
  final _Pkg _k;
  EpubImages._(this._k);
  static EpubImages? open(String path) {
    try { return EpubImages._(_Pkg(path)); } catch (_) { return null; }
  }
  List<int>? bytes(String inner) => _k.bytes(inner);
  void close() => _k.close();
}

String _mime(String ext) {
  switch (ext) {
    case '.png': return 'image/png';
    case '.gif': return 'image/gif';
    case '.webp': return 'image/webp';
    case '.svg': return 'image/svg+xml';
    default: return 'image/jpeg';
  }
}

// ===================== Crear un EPUB =====================
// imagesFrom: EPUB de origen del que se copian las imágenes (para conservarlas en la copia traducida)
Future<void> buildEpub(String dest, String title, String author, List<Chap> chs, {String? imagesFrom, Map<String, List<int>>? extra}) async {
  final a = Archive();
  void add(String name, String c, {bool z = true}) {
    final b = utf8.encode(c);
    final f = ArchiveFile(name, b.length, b);
    f.compress = z;
    a.addFile(f);
  }
  _Pkg? srcPkg;
  if (imagesFrom != null && chs.any((c) => c.paras.any((t) => t.startsWith(kImg)))) {
    try { srcPkg = _Pkg(imagesFrom); } catch (_) {}
  }
  final sp = srcPkg; // copia fija para usarla dentro de la función de abajo
  final imgNames = <String, String>{};
  final imgItems = StringBuffer();
  var imgN = 0;
  String imgTag(String raw) {
    final join = raw.endsWith('|join');
    final inner = join ? raw.substring(0, raw.length - 5) : raw;
    var name = imgNames[inner];
    if (name == null) {
      final b = extra?[inner] ?? sp?.bytes(inner);
      if (b != null && b.isNotEmpty) {
        final ext = p.posix.extension(inner).toLowerCase();
        final e = ext.isEmpty ? '.jpg' : ext;
        name = 'img/${imgN++}$e';
        imgNames[inner] = name;
        final fi = ArchiveFile('OEBPS/$name', b.length, b);
        fi.compress = false; // las imágenes ya vienen comprimidas
        a.addFile(fi);
        imgItems.write('<item id="im${imgN - 1}" href="$name" media-type="${_mime(e)}"/>');
      }
    }
    return name == null ? '' : '<p><img src="$name${join ? '#join' : ''}" alt=""/></p>';
  }
  final uid = 'es-${title.hashCode}';
  add('mimetype', 'application/epub+zip', z: false);
  add('META-INF/container.xml', '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>');
  final man = StringBuffer(), spine = StringBuffer(), nav = StringBuffer();
  for (var i = 0; i < chs.length; i++) {
    final body = chs[i].paras.map((t) => t.startsWith(kImg) ? imgTag(t.substring(kImg.length)) : '<p>${_x(t)}</p>').join('\n');
    add('OEBPS/c$i.xhtml', '<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>${_x(chs[i].title)}</title></head><body><h2>${_x(chs[i].title)}</h2>$body</body></html>');
    man.write('<item id="c$i" href="c$i.xhtml" media-type="application/xhtml+xml"/>');
    spine.write('<itemref idref="c$i"/>');
    nav.write('<navPoint id="n$i" playOrder="${i + 1}"><navLabel><text>${_x(chs[i].title)}</text></navLabel><content src="c$i.xhtml"/></navPoint>');
  }
  sp?.close();
  add('OEBPS/content.opf', '<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>${_x(title)}</dc:title><dc:creator>${_x(author)}</dc:creator><dc:language>es</dc:language><dc:identifier id="id">$uid</dc:identifier></metadata><manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>$man$imgItems</manifest><spine toc="ncx">$spine</spine></package>');
  add('OEBPS/toc.ncx', '<?xml version="1.0" encoding="utf-8"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="$uid"/></head><docTitle><text>${_x(title)}</text></docTitle><navMap>$nav</navMap></ncx>');
  await File(dest).writeAsBytes(ZipEncoder().encode(a)!);
}
