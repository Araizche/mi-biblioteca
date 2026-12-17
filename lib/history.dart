import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import 'cover_editor.dart';
import 'store.dart';

const _rose = kAccent;
const _pastel = kPink;

Color _statusColor(String s) {
  switch (s) {
    case 'abandonado': return const Color(0xFFB8A9C9);
    case 'por empezar': return const Color(0xFF9ECBFF);
    case 'terminado': return const Color(0xFF8FD3B0);
    default: return kPink;
  }
}

TextStyle _bebas(double size, Color c) => GoogleFonts.bebasNeue(fontSize: size, color: c, height: 1.05, letterSpacing: .5);

const _starOn = Color(0xFFFFA6C9);
const _starOff = Color(0xFFF3E4EB);

// Estrellas con medias estrellas (como Letterboxd): toca la mitad izquierda para media estrella
class Stars extends StatelessWidget {
  final double value, size;
  final ValueChanged<double>? onChanged;
  const Stars({super.key, required this.value, this.size = 26, this.onChanged});

  // Se dibuja con un trazo propio (no con un icono), así siempre se ve
  Widget _one(int i) => CustomPaint(size: Size(size, size), painter: _StarPainter(value >= i + 1 ? 1 : (value >= i + .5 ? .5 : 0)));

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < 5; i++)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: onChanged == null ? null : (d) {
              final v = d.localPosition.dx < size / 2 ? i + .5 : i + 1.0;
              onChanged!(v == value ? 0 : v);
            },
            child: _one(i),
          ),
      ]);
}

class _StarPainter extends CustomPainter {
  final double fill; // 0, .5 o 1
  _StarPainter(this.fill);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2 + size.height * .03);
    final r = size.width / 2 * .94, r2 = r * .5;
    final path = Path();
    for (var k = 0; k < 10; k++) {
      final ang = -math.pi / 2 + k * math.pi / 5;
      final rr = k.isEven ? r : r2;
      final pt = Offset(c.dx + rr * math.cos(ang), c.dy + rr * math.sin(ang));
      if (k == 0) { path.moveTo(pt.dx, pt.dy); } else { path.lineTo(pt.dx, pt.dy); }
    }
    path.close();
    canvas.drawPath(path, Paint()..color = _starOff..style = PaintingStyle.fill);
    canvas.drawPath(path, Paint()..color = const Color(0xFFEBC3D5)..style = PaintingStyle.stroke..strokeWidth = 1.2..strokeJoin = StrokeJoin.round);
    if (fill > 0) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, size.width * fill, size.height));
      canvas.drawPath(path, Paint()..color = _starOn..style = PaintingStyle.fill);
      canvas.drawPath(path, Paint()..color = _starOn..style = PaintingStyle.stroke..strokeWidth = 1.5..strokeJoin = StrokeJoin.round);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _StarPainter o) => o.fill != fill;
}

Widget _histImage(Hist h, double size) => ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: size,
        height: size,
        child: h.img.isNotEmpty && File(h.img).existsSync()
            ? Image.file(File(h.img), fit: BoxFit.cover)
            : Container(color: kPinkLight, alignment: Alignment.center, child: Text('IMAGEN', style: _bebas(size / 5, _pastel))),
      ),
    );

// Todos los géneros usados en el historial (para elegirlos otra vez sin escribirlos)
List<String> allGenres([Iterable<String> extra = const []]) {
  final m = <String, String>{};
  for (final h in store.hist) { for (final g in h.genres) { m.putIfAbsent(g.toLowerCase(), () => g); } }
  for (final g in extra) { m.putIfAbsent(g.toLowerCase(), () => g); }
  return m.values.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

Widget _genrePill(String g, {bool small = false}) => Container(
      padding: EdgeInsets.symmetric(horizontal: small ? 8 : 14, vertical: small ? 1 : 6),
      decoration: BoxDecoration(color: const Color(0xFFD9CCF5), borderRadius: BorderRadius.circular(small ? 9 : 14)),
      child: Text(g.toUpperCase(), style: _bebas(small ? 12 : 16, Colors.white)),
    );

class HistoryView extends StatefulWidget {
  final void Function(Book) openBook;
  const HistoryView({super.key, required this.openBook});
  @override
  State<HistoryView> createState() => _HV();
}

class _HV extends State<HistoryView> {
  void Function(Book) get openBook => widget.openBook;
  double fRating = 0; // puntuación mínima
  final Set<String> fStatus = {}, fGenre = {};

  bool get _filtering => fRating > 0 || fStatus.isNotEmpty || fGenre.isNotEmpty;

  bool _pass(Hist h) {
    if (fRating > 0 && h.rating < fRating) return false;
    if (fStatus.isNotEmpty && !fStatus.contains(h.status)) return false;
    if (fGenre.isNotEmpty && !h.genres.any((g) => fGenre.map((x) => x.toLowerCase()).contains(g.toLowerCase()))) return false;
    return true;
  }

  Widget _fab(IconData icon, String tip, VoidCallback f, {bool on = false}) => Material(
        color: on ? const Color(0xFFFFC8DD) : Colors.white,
        shape: const CircleBorder(),
        elevation: 4,
        shadowColor: _pastel,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: f,
          child: Tooltip(message: tip, child: SizedBox(width: 54, height: 54, child: Icon(icon, color: ink))),
        ),
      );

  Future<void> _filter() async {
    var r = fRating;
    final st = {...fStatus};
    final ge = {...fGenre};
    final pool = allGenres(fGenre);
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kBg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('FILTRAR', style: _bebas(30, _rose)),
              const SizedBox(height: 14),
              Text('PUNTUACIÓN MÍNIMA', style: _bebas(18, ink.withOpacity(.7))),
              const SizedBox(height: 4),
              Row(children: [
                Stars(value: r, size: 38, onChanged: (v) => set(() => r = v)),
                const SizedBox(width: 12),
                Text(r == 0 ? 'Cualquiera' : '${r.toString().replaceAll('.0', '')} o más'),
              ]),
              const SizedBox(height: 16),
              Text('ESTADO', style: _bebas(18, ink.withOpacity(.7))),
              Wrap(spacing: 8, children: [
                for (final x in kHistStatus)
                  FilterChip(label: Text(x), selected: st.contains(x), selectedColor: _statusColor(x).withOpacity(.7), onSelected: (v) => set(() => v ? st.add(x) : st.remove(x))),
              ]),
              const SizedBox(height: 16),
              Text('GÉNERO', style: _bebas(18, ink.withOpacity(.7))),
              if (pool.isEmpty) const Text('Aún no hay géneros. Se crean al añadirlos a una entrada.', style: TextStyle(fontSize: 12)),
              Wrap(spacing: 8, children: [
                for (final x in pool)
                  FilterChip(label: Text(x), selected: ge.contains(x), selectedColor: const Color(0xFFCDB4FF).withOpacity(.7), onSelected: (v) => set(() => v ? ge.add(x) : ge.remove(x))),
              ]),
              const SizedBox(height: 18),
              Row(children: [
                TextButton(onPressed: () => set(() { r = 0; st.clear(); ge.clear(); }), child: const Text('Limpiar')),
                const Spacer(),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Aplicar')),
              ]),
            ]),
          ),
        ),
      ),
    );
    if (ok == true && mounted) setState(() { fRating = r; fStatus..clear()..addAll(st); fGenre..clear()..addAll(ge); });
  }

  @override
  Widget build(BuildContext context) {
    final all = store.hist.reversed.toList();
    final items = all.where(_pass).toList();
    return Stack(children: [
      ListView(padding: const EdgeInsets.fromLTRB(20, 12, 20, 160), children: [
        if (_filtering) Align(
          alignment: Alignment.centerLeft,
          child: ActionChip(avatar: const Icon(Icons.close, size: 16), label: Text('Filtro activo: ${items.length} de ${all.length}'), onPressed: () => setState(() { fRating = 0; fStatus.clear(); fGenre.clear(); })),
        ),
        for (final h in items) _card(context, h),
        if (all.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Aún no hay nada en tu historial. Toca el botón + para registrar una novela.', textAlign: TextAlign.center)),
        if (all.isNotEmpty && items.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Ninguna entrada coincide con el filtro.', textAlign: TextAlign.center)),
      ]),
      Positioned(
        right: 20,
        bottom: 24,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _fab(Icons.add, 'Añadir', () => editHist(context, null)),
          const SizedBox(height: 12),
          _fab(Icons.filter_list, 'Filtrar', _filter, on: _filtering),
        ]),
      ),
    ]);
  }

  String? _dragId;
  double _dragDx = 0;

  Future<void> _confirmDelete(BuildContext context, Hist h) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)), 
        title: Text(h.title.isEmpty ? 'Eliminar entrada' : 'Eliminar "${h.title}"'),
        content: const Text('Se quitará del historial en todos tus dispositivos.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar'))],
      ),
    );
    if (ok != true) return;
    store.hist.remove(h);
    if (!store.deletedNotes.contains(h.id)) store.deletedNotes.add(h.id);
    store.change();
  }

  // Mantén presionada una entrada unos segundos y desliza a la izquierda para eliminarla
  Widget _card(BuildContext context, Hist h) {
    final dragging = _dragId == h.id;
    final dx = dragging ? _dragDx : 0.0;
    final armed = dx < -90;
    return GestureDetector(
      onLongPressStart: (_) { HapticFeedback.mediumImpact(); setState(() { _dragId = h.id; _dragDx = 0; }); },
      onLongPressMoveUpdate: (d) => setState(() => _dragDx = d.offsetFromOrigin.dx.clamp(-400.0, 0.0)),
      onLongPressCancel: () => setState(() { _dragId = null; _dragDx = 0; }),
      onLongPressEnd: (_) {
        final was = _dragDx;
        setState(() { _dragId = null; _dragDx = 0; });
        if (was < -90) _confirmDelete(context, h);
      },
      child: Stack(children: [
        if (dragging) Positioned(
          top: 8, left: 0, right: 0, bottom: 0,
          child: Container(
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 28),
            decoration: BoxDecoration(color: armed ? const Color(0xFFE79BB8) : _pastel, borderRadius: BorderRadius.circular(18)),
            child: Text(armed ? 'SUELTA PARA ELIMINAR' : 'DESLIZA PARA ELIMINAR', style: _bebas(17, Colors.white)),
          ),
        ),
        Transform.translate(offset: Offset(dx, 0), child: _cardBody(context, h)),
      ]),
    );
  }

  // Tarjeta compacta, del tamaño de la barra de "Continuar leyendo"
  Widget _cardBody(BuildContext context, Hist h) => Container(
        margin: const EdgeInsets.only(top: 8),
        decoration: BoxDecoration(color: Colors.white.withOpacity(.85), borderRadius: BorderRadius.circular(18), border: Border.all(color: kLine)),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => editHist(context, h),
          child: Padding(
            padding: const EdgeInsets.all(9),
            child: LayoutBuilder(builder: (ctx, c) {
              final wide = c.maxWidth > 640;
              final img = wide ? 72.0 : 62.0;
              final goBtn = OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: kAccent,
                  side: const BorderSide(color: _pastel, width: 1.2),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  padding: EdgeInsets.symmetric(horizontal: wide ? 14 : 9, vertical: wide ? 10 : 7),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _goNovel(context, h),
                child: Text(wide ? 'IR A LA NOVELA' : 'IR A LA\nNOVELA', textAlign: TextAlign.center, style: _bebas(wide ? 15 : 12, kAccent)),
              );
              final info = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(h.title.isEmpty ? 'SIN NOMBRE' : h.title.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis, style: _bebas(wide ? 24 : 20, _rose)),
                const SizedBox(height: 2),
                Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                    decoration: BoxDecoration(color: _statusColor(h.status), borderRadius: BorderRadius.circular(9)),
                    child: Text('ESTADO: ${h.status.toUpperCase()}', style: _bebas(12, Colors.white)),
                  ),
                  Text('${h.read} / ${h.total} CAPS', style: _bebas(13, ink)),
                ]),
                const SizedBox(height: 3),
                Wrap(spacing: 5, runSpacing: 3, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Stars(value: h.rating, size: 15),
                  for (final g in h.genres.take(3)) _genrePill(g, small: true),
                ]),
              ]);
              return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                _histImage(h, img),
                const SizedBox(width: 9),
                Expanded(child: info),
                const SizedBox(width: 6),
                goBtn,
              ]);
            }),
          ),
        ),
      );

  // "Ir a la novela": abre lo que se eligió en el formulario (una novela de la biblioteca o un link)
  Future<void> _goNovel(BuildContext context, Hist h) async {
    if (h.bookSid != null) {
      final i = store.books.indexWhere((x) => x.sid == h.bookSid);
      if (i >= 0) { openBook(store.books[i]); return; }
    }
    if (h.link.isNotEmpty) {
      try { await launchUrl(Uri.parse(h.link), mode: LaunchMode.externalApplication); } catch (_) {}
      return;
    }
    editHist(context, h); // todavía no tiene destino: se elige en el formulario
  }
}

Future<void> editHist(BuildContext context, Hist? h) => Navigator.push(context, MaterialPageRoute(builder: (_) => HistEditor(h: h)));

class HistEditor extends StatefulWidget {
  final Hist? h;
  const HistEditor({super.key, this.h});
  @override
  State<HistEditor> createState() => _HE();
}

class _HE extends State<HistEditor> {
  late final TextEditingController name = TextEditingController(text: widget.h?.title ?? '');
  late final TextEditingController read = TextEditingController(text: '${widget.h?.read ?? 0}');
  late final TextEditingController total = TextEditingController(text: '${widget.h?.total ?? 0}');
  late double rating = widget.h?.rating ?? 0;
  late String status = widget.h?.status ?? 'en curso';
  late String img = widget.h?.img ?? '';
  late String? bookSid = widget.h?.bookSid;
  late final List<String> genres = List<String>.of(widget.h?.genres ?? []);
  final TextEditingController gen = TextEditingController();
  late final TextEditingController link = TextEditingController(text: widget.h?.link ?? '');


  @override
  void dispose() {
    name.dispose();
    read.dispose();
    total.dispose();
    link.dispose();
    gen.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image);
    final p = r?.files.single.path;
    if (p == null || !mounted) return;
    await _edit(p);
  }

  Future<void> _edit(String path) async {
    final bytes = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => CoverEditor(path: path, ratio: 1)));
    if (bytes == null) return;
    final d = Directory('${store.dir}/hist');
    if (!d.existsSync()) d.createSync(recursive: true);
    final dest = '${d.path}/${DateTime.now().microsecondsSinceEpoch}.png';
    await File(dest).writeAsBytes(bytes);
    if (mounted) setState(() => img = dest);
  }

  void _save() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final h = widget.h ?? Hist(id: 'h$now${now.hashCode.toRadixString(36)}');
    h.title = name.text.trim();
    h.rating = rating;
    h.status = status;
    h.read = int.tryParse(read.text) ?? 0;
    h.total = int.tryParse(total.text) ?? 0;
    h.img = img;
    h.genres = List<String>.of(genres);
    var l = link.text.trim();
    if (l.isNotEmpty && !l.contains('://')) l = 'https://$l';
    h.link = l;
    h.bookSid = l.isNotEmpty ? null : bookSid;
    h.ts = now;
    if (widget.h == null) store.hist.add(h);
    store.change();
    Navigator.pop(context);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)), 
        title: const Text('Eliminar del historial'),
        content: const Text('Se quitará esta entrada en todos tus dispositivos.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar'))],
      ),
    );
    if (ok != true) return;
    final h = widget.h!;
    store.hist.remove(h);
    if (!store.deletedNotes.contains(h.id)) store.deletedNotes.add(h.id);
    store.change();
    if (mounted) Navigator.pop(context);
  }

  void _addGenre(String raw) {
    final g = raw.trim();
    if (g.isEmpty) return;
    if (genres.any((x) => x.toLowerCase() == g.toLowerCase())) { gen.clear(); return; }
    if (genres.length >= 3) return;
    setState(() { genres.add(g); gen.clear(); });
  }

  Future<void> _pickBook() async {
    final sel = await showDialog<Book>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Elige una novela'),
        children: [
          if (store.books.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('Aún no tienes libros en la biblioteca.')),
          for (final x in store.books) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, x), child: Text(x.title, maxLines: 2, overflow: TextOverflow.ellipsis)),
        ],
      ),
    );
    if (sel != null) setState(() { bookSid = sel.sid; link.text = ''; });
  }

  Widget _num(String label, TextEditingController c) => Expanded(
        child: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(labelText: label, filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final tmp = Hist(id: 'x', img: img);
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: Text(widget.h == null ? 'Nueva entrada' : 'Editar entrada'),
        actions: [
          if (widget.h != null) IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Eliminar', onPressed: _delete),
          Padding(padding: const EdgeInsets.only(right: 12), child: FilledButton(onPressed: _save, child: const Text('Guardar'))),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(padding: const EdgeInsets.all(20), children: [
              Center(child: GestureDetector(onTap: _pickImage, child: _histImage(tmp, 170))),
              const SizedBox(height: 8),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                TextButton.icon(onPressed: _pickImage, icon: const Icon(Icons.image_outlined), label: Text(img.isEmpty ? 'Adjuntar imagen' : 'Cambiar imagen')),
                if (img.isNotEmpty) TextButton.icon(onPressed: () => _edit(img), icon: const Icon(Icons.crop), label: const Text('Acomodar')),
              ]),
              const SizedBox(height: 10),
              TextField(
                controller: name,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(labelText: 'Nombre de la novela', filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
              ),
              const SizedBox(height: 18),
              Text('PUNTUACIÓN', style: _bebas(18, ink.withOpacity(.7))),
              const SizedBox(height: 4),
              Row(children: [
                Stars(value: rating, size: 42, onChanged: (v) => setState(() => rating = v)),
                const SizedBox(width: 12),
                Text(rating == 0 ? 'Sin puntuar' : '${rating.toString().replaceAll('.0', '')} / 5', style: const TextStyle(fontSize: 14)),
              ]),
              const SizedBox(height: 6),
              const Text('Toca la mitad izquierda de una estrella para media estrella. Toca la misma puntuación otra vez para quitarla.', style: TextStyle(fontSize: 11)),
              const SizedBox(height: 18),
              Row(children: [_num('Caps leídos', read), const SizedBox(width: 12), _num('Caps totales', total)]),
              const SizedBox(height: 18),
              Text('ESTADO', style: _bebas(18, ink.withOpacity(.7))),
              const SizedBox(height: 4),
              Wrap(spacing: 8, runSpacing: 4, children: [
                for (final s in kHistStatus)
                  ChoiceChip(
                    label: Text(s),
                    selected: status == s,
                    selectedColor: _statusColor(s).withOpacity(.7),
                    onSelected: (_) => setState(() => status = s),
                  ),
              ]),
              const SizedBox(height: 22),
              Text('GÉNERO (máximo 3)', style: _bebas(18, ink.withOpacity(.7))),
              const SizedBox(height: 6),
              if (genres.isNotEmpty) Wrap(spacing: 8, runSpacing: 4, children: [
                for (final g in genres) InputChip(label: Text(g), backgroundColor: const Color(0xFFCDB4FF).withOpacity(.5), onDeleted: () => setState(() => genres.remove(g))),
              ]),
              Builder(builder: (_) {
                final pool = allGenres(genres).where((g) => !genres.any((x) => x.toLowerCase() == g.toLowerCase())).toList();
                if (pool.isEmpty || genres.length >= 3) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(spacing: 8, runSpacing: 0, children: [for (final g in pool) ActionChip(label: Text(g), onPressed: () => _addGenre(g))]),
                );
              }),
              const SizedBox(height: 8),
              TextField(
                controller: gen,
                enabled: genres.length < 3,
                textCapitalization: TextCapitalization.sentences,
                onSubmitted: _addGenre,
                decoration: InputDecoration(
                  labelText: genres.length < 3 ? 'Añadir un género nuevo' : 'Ya elegiste 3 géneros',
                  suffixIcon: IconButton(icon: const Icon(Icons.add), onPressed: () => _addGenre(gen.text)),
                  filled: true, fillColor: Colors.white,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 22),
              Text('IR A LA NOVELA', style: _bebas(18, ink.withOpacity(.7))),
              const SizedBox(height: 6),
              if (bookSid != null) Builder(builder: (_) {
                final i = store.books.indexWhere((x) => x.sid == bookSid);
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                  decoration: BoxDecoration(color: kPinkLight, borderRadius: BorderRadius.circular(16)),
                  child: Row(children: [
                    const Icon(Icons.menu_book_outlined, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text(i >= 0 ? store.books[i].title : 'Novela de tu biblioteca', maxLines: 1, overflow: TextOverflow.ellipsis)),
                    IconButton(icon: const Icon(Icons.close, size: 18), tooltip: 'Quitar', onPressed: () => setState(() => bookSid = null)),
                  ]),
                );
              }),
              OutlinedButton.icon(onPressed: _pickBook, icon: const Icon(Icons.library_books_outlined), label: const Text('Elegir de mi biblioteca')),
              const SizedBox(height: 10),
              TextField(
                controller: link,
                keyboardType: TextInputType.url,
                onChanged: (v) { if (v.trim().isNotEmpty && bookSid != null) setState(() => bookSid = null); },
                decoration: InputDecoration(labelText: 'o un link de página externa', hintText: 'https://...', prefixIcon: const Icon(Icons.link), filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
