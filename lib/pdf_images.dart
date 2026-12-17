import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

// Saca las imágenes de un PDF sin usar librerías externas:
// ubica en qué página y en qué lugar se dibuja cada imagen, y extrae los JPEG (o PNG para imágenes sin comprimir en JPEG).
class PdfImg {
  final int obj;
  final double top, bottom, w, h; // top/bottom: distancia desde el borde superior de la página (en puntos)
  PdfImg(this.obj, this.top, this.bottom, this.w, this.h);
}

class _O {
  String? dict;
  int sa = -1, sb = -1; // inicio y fin de los datos (stream)
  String raw = '';
}

class PdfImageIndex {
  final Uint8List bytes;
  String s;
  final Map<int, _O> objs = {};
  final List<List<PdfImg>> pages = [];

  PdfImageIndex._(this.bytes) : s = latin1.decode(bytes);

  static final _objRx = RegExp(r'(\d+)\s+(\d+)\s+obj\b');
  static final _lenRx = RegExp(r'/Length\s+(\d+)\b(?!\s+\d+\s+R)');
  static final _lenRefRx = RegExp(r'/Length\s+(\d+)\s+\d+\s+R');
  static final _imgRx = RegExp(r'/Subtype\s*/Image');
  static final _nameRx = RegExp(r'/([^\s/<>\[\]()]+)\s+(\d+)\s+\d+\s+R');
  static final _refNumRx = RegExp(r'(\d+)\s+\d+\s+R');

  static PdfImageIndex? tryParse(Uint8List bytes) {
    try {
      final k = PdfImageIndex._(bytes);
      k._index();
      k._readPages();
      k.s = ''; // ya no se necesita; solo se conservan los bytes y los diccionarios
      return k.pages.isEmpty ? null : k;
    } catch (_) {
      return null; // si el PDF tiene una estructura rara, simplemente no se sacan imágenes
    }
  }

  static bool _ws(int x) => x == 32 || x == 10 || x == 13 || x == 9 || x == 0 || x == 12;
  static bool _delim(int x) => x == 47 || x == 91 || x == 93 || x == 40 || x == 41 || x == 60 || x == 62 || x == 37;

  // Fin de un diccionario << ... >> (con anidamiento)
  int _bal(String t, int i) {
    var d = 0, j = i;
    final n = t.length;
    while (j < n - 1) {
      final c = t.codeUnitAt(j);
      if (c == 40) {
        var depth = 1;
        j++;
        while (j < n && depth > 0) {
          final x = t.codeUnitAt(j);
          if (x == 92) { j += 2; continue; }
          if (x == 40) { depth++; } else if (x == 41) { depth--; }
          j++;
        }
        continue;
      }
      if (c == 60 && t.codeUnitAt(j + 1) == 60) { d++; j += 2; continue; }
      if (c == 62 && t.codeUnitAt(j + 1) == 62) {
        d--;
        j += 2;
        if (d == 0) return j;
        continue;
      }
      j++;
    }
    return n;
  }

  void _index() {
    var pos = 0;
    final n = s.length;
    while (pos < n) {
      final it = _objRx.allMatches(s, pos).iterator;
      if (!it.moveNext()) break;
      final m = it.current;
      final no = int.parse(m.group(1)!);
      var i = m.end;
      while (i < n && _ws(s.codeUnitAt(i))) { i++; }
      final o = _O();
      if (s.startsWith('<<', i)) {
        final e = _bal(s, i);
        final d = s.substring(i, e);
        o.dict = d;
        var k = e;
        while (k < n && _ws(s.codeUnitAt(k))) { k++; }
        if (s.startsWith('stream', k)) {
          k += 6;
          if (s.startsWith('\r\n', k)) {
            k += 2;
          } else if (k < n && (s.codeUnitAt(k) == 10 || s.codeUnitAt(k) == 13)) {
            k++;
          }
          int? ln;
          final lm = _lenRx.firstMatch(d);
          if (lm != null) {
            ln = int.parse(lm.group(1)!);
          } else {
            final rm = _lenRefRx.firstMatch(d);
            if (rm != null) {
              final ro = objs[int.parse(rm.group(1)!)];
              ln = ro == null ? null : int.tryParse(ro.raw.trim());
            }
          }
          ln ??= max(0, s.indexOf('endstream', k) - k);
          o.sa = k;
          o.sb = min(n, k + ln);
          pos = o.sb;
        } else {
          pos = k;
        }
      } else {
        var e = s.indexOf('endobj', i);
        if (e < 0) e = n;
        o.raw = s.substring(i, e);
        pos = e;
      }
      if (pos <= m.start) pos = m.end;
      objs[no] = o;
    }
  }

  int? _ref(String d, String key) {
    final m = RegExp('/$key\\s+(\\d+)\\s+\\d+\\s+R').firstMatch(d);
    return m == null ? null : int.parse(m.group(1)!);
  }

  String? _inline(String d, String key) {
    final m = RegExp('/$key\\s*<<').firstMatch(d);
    if (m == null) return null;
    final i = m.end - 2;
    return d.substring(i, _bal(d, i));
  }

  String? _dictOf(String d, String key) {
    final r = _ref(d, key);
    if (r != null) {
      final x = objs[r]?.dict;
      if (x != null) return x;
    }
    return _inline(d, key);
  }

  int? _int(String d, String key) {
    final m = RegExp('/$key\\s+(\\d+)').firstMatch(d);
    return m == null ? null : int.parse(m.group(1)!);
  }

  // Recorre el árbol de páginas en orden
  void _readPages() {
    final tail = s.substring(max(0, s.length - 8000));
    final rootRx = RegExp(r'/Root\s+(\d+)\s+\d+\s+R');
    final m = rootRx.firstMatch(tail) ?? rootRx.firstMatch(s);
    if (m == null) return;
    final rootDict = objs[int.parse(m.group(1)!)]?.dict;
    final top = rootDict == null ? null : _ref(rootDict, 'Pages');
    if (top == null) return;
    final seen = <int>{};
    void walk(int no, String? res, List<double>? mb, int depth) {
      final d = objs[no]?.dict;
      if (d == null || depth > 25 || !seen.add(no)) return;
      final rs = _dictOf(d, 'Resources') ?? res;
      final mm = RegExp(r'/MediaBox\s*\[\s*([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)').firstMatch(d);
      final box = mm == null ? mb : <double>[for (var q = 1; q <= 4; q++) double.parse(mm.group(q)!)];
      final km = RegExp(r'/Kids\s*\[([^\]]*)\]').firstMatch(d);
      if (km != null && RegExp(r'/Type\s*/Pages').hasMatch(d)) {
        for (final r in _refNumRx.allMatches(km.group(1)!)) {
          walk(int.parse(r.group(1)!), rs, box, depth + 1);
        }
      } else {
        final h = box == null ? 792.0 : box[3] - box[1];
        pages.add(_pageImages(d, rs, h));
      }
    }
    walk(top, null, null, 0);
  }

  Uint8List _stream(_O o) {
    final raw = Uint8List.sublistView(bytes, o.sa, o.sb);
    if (o.dict != null && o.dict!.contains('/FlateDecode')) {
      try {
        return Uint8List.fromList(zlib.decode(raw));
      } catch (_) {
        return Uint8List(0);
      }
    }
    return raw;
  }

  List<PdfImg> _pageImages(String d, String? res, double h) {
    final out = <PdfImg>[];
    final xo = res == null ? null : _dictOf(res, 'XObject');
    if (xo == null) return out;
    final names = <String, int>{};
    for (final m in _nameRx.allMatches(xo)) { names[m.group(1)!] = int.parse(m.group(2)!); }
    if (names.isEmpty) return out;
    final refs = <int>[];
    final cm = RegExp(r'/Contents\s*\[([^\]]*)\]').firstMatch(d);
    if (cm != null) {
      for (final r in _refNumRx.allMatches(cm.group(1)!)) { refs.add(int.parse(r.group(1)!)); }
    } else {
      final r = _ref(d, 'Contents');
      if (r != null) refs.add(r);
    }
    final bb = BytesBuilder();
    for (final r in refs) {
      final o = objs[r];
      if (o == null || o.sa < 0) continue;
      bb.add(_stream(o));
      bb.addByte(10);
    }
    _scan(bb.toBytes(), names, h, out);
    return out;
  }

  static List<double> _mul(List<double> m, List<double> n) => [
        m[0] * n[0] + m[1] * n[2],
        m[0] * n[1] + m[1] * n[3],
        m[2] * n[0] + m[3] * n[2],
        m[2] * n[1] + m[3] * n[3],
        m[4] * n[0] + m[5] * n[2] + n[4],
        m[4] * n[1] + m[5] * n[3] + n[5],
      ];

  static int _find(Uint8List c, String pat, int from) {
    final p = pat.codeUnits;
    for (var i = from; i + p.length <= c.length; i++) {
      var ok = true;
      for (var j = 0; j < p.length; j++) {
        if (c[i + j] != p[j]) { ok = false; break; }
      }
      if (ok) return i;
    }
    return -1;
  }

  // Lee el contenido de la página y anota cada imagen que se dibuja (operador Do) con su posición
  void _scan(Uint8List c, Map<String, int> names, double h, List<PdfImg> out) {
    var ctm = <double>[1, 0, 0, 1, 0, 0];
    final st = <List<double>>[];
    final nums = <double>[];
    String? name;
    var i = 0;
    final n = c.length;
    while (i < n) {
      final ch = c[i];
      if (_ws(ch)) { i++; continue; }
      if (ch == 37) {
        while (i < n && c[i] != 10 && c[i] != 13) { i++; }
        continue;
      }
      if (ch == 40) {
        var d = 1;
        i++;
        while (i < n && d > 0) {
          final x = c[i];
          if (x == 92) { i += 2; continue; }
          if (x == 40) { d++; } else if (x == 41) { d--; }
          i++;
        }
        continue;
      }
      if (ch == 60) {
        if (i + 1 < n && c[i + 1] == 60) {
          i += 2;
        } else {
          while (i < n && c[i] != 62) { i++; }
          i++;
        }
        continue;
      }
      if (ch == 62) { i += (i + 1 < n && c[i + 1] == 62) ? 2 : 1; continue; }
      if (ch == 91 || ch == 93) { i++; continue; }
      if (ch == 47) {
        var j = i + 1;
        while (j < n && !_ws(c[j]) && !_delim(c[j])) { j++; }
        name = String.fromCharCodes(c.sublist(i + 1, j));
        i = j;
        continue;
      }
      var j = i;
      while (j < n && !_ws(c[j]) && !_delim(c[j])) { j++; }
      if (j == i) { i++; continue; }
      final t = String.fromCharCodes(c.sublist(i, j));
      i = j;
      final v = double.tryParse(t);
      if (v != null) { nums.add(v); continue; }
      switch (t) {
        case 'q':
          st.add(List<double>.of(ctm));
          break;
        case 'Q':
          if (st.isNotEmpty) ctm = st.removeLast();
          break;
        case 'cm':
          if (nums.length >= 6) ctm = _mul(nums.sublist(nums.length - 6), ctm);
          break;
        case 'BI':
          final id = _find(c, 'ID', i);
          final ei = id < 0 ? -1 : _find(c, 'EI', id + 2);
          i = ei < 0 ? n : ei + 2;
          break;
        case 'Do':
          final nm = name;
          final no = nm == null ? null : names[nm];
          final o = no == null ? null : objs[no];
          final dd = o?.dict;
          if (no != null && dd != null && _imgRx.hasMatch(dd)) {
            final xs = <double>[ctm[4], ctm[0] + ctm[4], ctm[2] + ctm[4], ctm[0] + ctm[2] + ctm[4]];
            final ys = <double>[ctm[5], ctm[1] + ctm[5], ctm[3] + ctm[5], ctm[1] + ctm[3] + ctm[5]];
            final maxY = ys.reduce(max), minY = ys.reduce(min);
            out.add(PdfImg(no, h - maxY, h - minY, xs.reduce(max) - xs.reduce(min), maxY - minY));
          }
          break;
      }
      nums.clear();
      name = null;
    }
  }

  // ---- Extraer la imagen como archivo (jpg o png) ----
  ({String ext, Uint8List data})? image(int obj) {
    final o = objs[obj];
    final d = o?.dict;
    if (o == null || d == null || o.sa < 0) return null;
    try {
      if (RegExp(r'/Filter\s*(\[\s*)?/DCTDecode').hasMatch(d)) {
        if (d.contains('DeviceCMYK')) return null;
        return (ext: 'jpg', data: Uint8List.fromList(Uint8List.sublistView(bytes, o.sa, o.sb)));
      }
      if (!d.contains('/FlateDecode')) return null;
      if (RegExp(r'/(ASCII85Decode|ASCIIHexDecode|LZWDecode|RunLengthDecode|CCITTFaxDecode|JBIG2Decode|JPXDecode)').hasMatch(d)) return null;
      if (d.contains('/Indexed')) return null;
      final w = _int(d, 'Width'), h = _int(d, 'Height'), bpc = _int(d, 'BitsPerComponent');
      if (w == null || h == null || bpc != 8) return null;
      int comps;
      if (d.contains('/DeviceRGB')) {
        comps = 3;
      } else if (d.contains('/DeviceGray')) {
        comps = 1;
      } else {
        final im = RegExp(r'/ICCBased\s+(\d+)\s+\d+\s+R').firstMatch(d);
        final nn = im == null ? null : _int(objs[int.parse(im.group(1)!)]?.dict ?? '', 'N');
        if (nn == 3 || nn == 1) {
          comps = nn!;
        } else {
          return null;
        }
      }
      final pm = RegExp(r'/Predictor\s+(\d+)').firstMatch(d);
      if (pm == null && d.contains('/DecodeParms')) return null;
      final pred = pm == null ? 1 : int.parse(pm.group(1)!);
      final raw = Uint8List.sublistView(bytes, o.sa, o.sb);
      List<int> idat;
      if (pred >= 10) {
        // el PDF ya guarda las filas con filtros tipo PNG: se reutiliza el mismo bloque comprimido
        if ((_int(d, 'Columns') ?? 1) != w || (_int(d, 'Colors') ?? 1) != comps) return null;
        idat = raw;
      } else if (pred == 1) {
        final data = zlib.decode(raw);
        final rb = w * comps;
        if (data.length < rb * h) return null;
        final out = Uint8List((rb + 1) * h);
        for (var y = 0; y < h; y++) {
          out.setRange(y * (rb + 1) + 1, (y + 1) * (rb + 1), data, y * rb);
        }
        idat = zlib.encode(out);
      } else {
        return null;
      }
      return (ext: 'png', data: _png(w, h, comps == 3 ? 2 : 0, idat));
    } catch (_) {
      return null;
    }
  }

  static final List<int> _tbl = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1); }
    return c;
  });

  static int _crc(int c, List<int> data) {
    for (final b in data) { c = _tbl[(c ^ b) & 255] ^ (c >> 8); }
    return c;
  }

  static List<int> _be(int v) => [(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255];

  static Uint8List _png(int w, int h, int colorType, List<int> idat) {
    final out = BytesBuilder();
    out.add(const [137, 80, 78, 71, 13, 10, 26, 10]);
    void chunk(String type, List<int> data) {
      final t = type.codeUnits;
      out.add(_be(data.length));
      out.add(t);
      out.add(data);
      var c = _crc(0xFFFFFFFF, t);
      c = _crc(c, data);
      out.add(_be(c ^ 0xFFFFFFFF));
    }
    chunk('IHDR', [..._be(w), ..._be(h), 8, colorType, 0, 0, 0]);
    chunk('IDAT', idat);
    chunk('IEND', const <int>[]);
    return out.toBytes();
  }
}
