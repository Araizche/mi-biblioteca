import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'cover_editor.dart';
import 'epub_tools.dart';
import 'services.dart' show readChaptersAsync;
import 'store.dart';

const _pink = kPink;

// Cada salto de línea es un párrafo nuevo
List<String> _paras(String t) => t.split(RegExp(r'\r?\n')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

Future<void> _build(String dest, String title, String author, List<Chap> chs, [String? from]) => Isolate.run(() => buildEpub(dest, title, author, chs, imagesFrom: from));

// Convierte la novela en un libro de la biblioteca (y lo actualiza cada vez que cambia)
Future<void> publishNovel(Novel n) async {
  final dir = Directory('${store.dir}/books');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final title = n.title.trim().isEmpty ? 'Sin nombre' : n.title.trim();
  final dest = '${dir.path}/novela_${n.id}_${DateTime.now().millisecondsSinceEpoch}.epub'; // nombre nuevo cada vez: así el lector no usa una copia vieja
  final chs = n.chapters.isEmpty
      ? [Chap('Aún sin capítulos', ['Esta novela todavía no tiene capítulos.', 'Añade el primero desde los tres puntos de la portada, con "Añadir capítulo".'])]
      : [for (final c in n.chapters) Chap(c.title.trim().isEmpty ? 'Capítulo' : c.title.trim(), _paras(c.text).isEmpty ? [' '] : _paras(c.text))];
  await _build(dest, title, n.author.trim(), chs);
  final id = 'nv${n.id}';
  final i = store.books.indexWhere((x) => x.id == id);
  final cover = n.cover.isEmpty ? null : n.cover;
  if (i < 0) {
    store.books.add(Book(id: id, title: title, author: n.author.trim(), path: dest, lang: 'es', cover: cover));
  } else {
    final b = store.books[i];
    final old = b.path;
    b.path = dest;
    b.title = title;
    b.author = n.author.trim();
    if (cover != null) b.cover = cover;
    if (old.isNotEmpty && old != dest) { try { File(old).deleteSync(); } catch (_) {} }
  }
  store.change();
}

Novel? novelFor(Book b) {
  if (!b.isNovel) return null;
  final i = store.novels.indexWhere((n) => 'nv${n.id}' == b.id);
  return i < 0 ? null : store.novels[i];
}

// Si se cambia el nombre o la portada desde los tres puntos de la biblioteca, la novela se entera
void syncNovelFromBook(Book b) {
  final n = novelFor(b);
  if (n == null) return;
  n.title = b.title;
  n.cover = b.cover ?? '';
  store.change();
}

// "Añadir capítulo" desde los tres puntos
Future<void> addChapterTo(BuildContext context, Book b) async {
  final n = novelFor(b);
  if (n == null) return;
  final ok = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => ChapterEditor(novel: n, index: null)));
  if (ok != true) return;
  n.ts = DateTime.now().millisecondsSinceEpoch;
  store.change();
  try { await publishNovel(n); } catch (_) {}
}

// "Añadir capítulo" en un libro normal de la biblioteca: se agrega al final y el libro se vuelve a armar conservando sus imágenes
Future<void> addChapterToBook(BuildContext context, Book b) async {
  void say(String t) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t))); }
  if (b.path.isEmpty || !File(b.path).existsSync()) { say('Primero tienes que tener el libro en este dispositivo'); return; }
  if (b.load < 1) { say('Espera a que termine de prepararse el libro'); return; }
  final List<Chap> chs;
  try { chs = await readChaptersAsync(b.path); } catch (_) { say('No pude leer el libro'); return; }
  // libro temporal solo para que el título sugerido sea "Capítulo N"
  final tmp = Novel(id: 'tmp', chapters: [for (var i = 0; i < chs.length; i++) NChap('', '')]);
  if (!context.mounted) return;
  final ok = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => ChapterEditor(novel: tmp, index: null)));
  if (ok != true) return;
  final c = tmp.chapters.last;
  final paras = _paras(c.text);
  final all = [...chs, Chap(c.title.trim().isEmpty ? 'Capítulo ${chs.length + 1}' : c.title.trim(), paras.isEmpty ? [' '] : paras)];
  final old = b.path;
  final dir = Directory('${store.dir}/books');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final safe = b.title.replaceAll(RegExp(r'[^\w\- ]'), '').trim();
  final dest = '${dir.path}/${safe.isEmpty ? 'libro' : safe}_${DateTime.now().millisecondsSinceEpoch}.epub';
  try {
    await _build(dest, b.title, b.author, all, old);
  } catch (e) {
    say('No pude añadir el capítulo: ${e.toString().replaceFirst('Exception: ', '')}');
    return;
  }
  b.path = dest;
  if (old != dest && old.startsWith(dir.path)) { try { File(old).deleteSync(); } catch (_) {} }
  store.change();
  say('Capítulo añadido');
}

void editNovel(BuildContext context, Book b, void Function(Book) openBook) {
  final n = novelFor(b);
  if (n == null) return;
  Navigator.push(context, MaterialPageRoute(builder: (_) => NovelEditor(n: n, openBook: openBook)));
}

// Se ve igual que la biblioteca general: portadas en cuadrícula, con sus tres puntitos
class NovelsView extends StatelessWidget {
  final void Function(Book) openBook;
  final Widget Function(Book) card;
  const NovelsView({super.key, required this.openBook, required this.card});

  @override
  Widget build(BuildContext context) {
    // arriba va lo último que leíste o a lo que le añadiste un capítulo
    final pairs = <(Book, int)>[];
    for (final n in store.novels) {
      final i = store.books.indexWhere((x) => x.id == 'nv${n.id}');
      if (i >= 0) pairs.add((store.books[i], store.books[i].upd > n.ts ? store.books[i].upd : n.ts));
    }
    pairs.sort((a, b) => b.$2.compareTo(a.$2));
    final books = [for (final p in pairs) p.$1];
    return Stack(children: [
      books.isEmpty
          ? const Center(child: Padding(padding: EdgeInsets.all(32), child: Text('Aquí armas tus propias novelas: pones portada y nombre, y vas añadiendo capítulos desde los tres puntos de cada portada. Toca el botón + para empezar.', textAlign: TextAlign.center)))
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 150, childAspectRatio: .57, crossAxisSpacing: 10, mainAxisSpacing: 14),
              itemCount: books.length,
              itemBuilder: (_, i) => card(books[i]),
            ),
      Positioned(
        right: 20,
        bottom: 24,
        child: Material(
          color: kPink,
          shape: const CircleBorder(),
          elevation: 2,
          shadowColor: _pink,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => NovelEditor(n: null, openBook: openBook))),
            child: const Tooltip(message: 'Nueva novela', child: SizedBox(width: 54, height: 54, child: Icon(Icons.add, color: kAccent))),
          ),
        ),
      ),
    ]);
  }
}

Widget _cover(String path, double w, double h) => ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: w,
        height: h,
        child: path.isNotEmpty && File(path).existsSync()
            ? Image.file(File(path), fit: BoxFit.cover)
            : Container(color: kPinkLight, alignment: Alignment.center, child: Text('PORTADA', style: TextStyle(fontSize: w / 7, letterSpacing: 1, color: kAccent, fontWeight: FontWeight.w700))),
      ),
    );

class NovelEditor extends StatefulWidget {
  final Novel? n;
  final void Function(Book) openBook;
  const NovelEditor({super.key, required this.n, required this.openBook});
  @override
  State<NovelEditor> createState() => _NE();
}

class _NE extends State<NovelEditor> {
  late final Novel n = widget.n ?? Novel(id: DateTime.now().microsecondsSinceEpoch.toRadixString(36));
  late final TextEditingController name = TextEditingController(text: n.title);
  late final TextEditingController author = TextEditingController(text: n.author);
  bool busy = false;

  @override
  void dispose() {
    name.dispose();
    author.dispose();
    super.dispose();
  }

  // guarda la novela y actualiza el libro de la biblioteca
  Future<void> _commit() async {
    n.title = name.text.trim();
    n.author = author.text.trim();
    n.ts = DateTime.now().millisecondsSinceEpoch;
    final empty = n.title.isEmpty && n.cover.isEmpty && n.chapters.isEmpty;
    if (empty) return;
    if (!store.novels.contains(n)) store.novels.add(n);
    store.change();
    try { await publishNovel(n); } catch (_) {}
  }

  Future<void> _pickCover() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image);
    final p = r?.files.single.path;
    if (p == null || !mounted) return;
    final bytes = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => CoverEditor(path: p)));
    if (bytes == null) return;
    final d = Directory('${store.dir}/covers');
    if (!d.existsSync()) d.createSync(recursive: true);
    final dest = '${d.path}/novela_${DateTime.now().millisecondsSinceEpoch}.png';
    await File(dest).writeAsBytes(bytes);
    setState(() => n.cover = dest);
    final bi = store.books.indexWhere((x) => x.id == 'nv${n.id}');
    if (bi >= 0) store.books[bi].cover = dest;
    await _commit();
  }

  Future<void> _chapter(int? i) async {
    final ok = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => ChapterEditor(novel: n, index: i)));
    if (ok == true) {
      setState(() => busy = true);
      await _commit();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _removeChapter(int i) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)), 
        title: Text('Eliminar "${n.chapters[i].title}"'),
        content: const Text('Se quitará este capítulo de la novela. Las notas que hayas hecho en capítulos posteriores podrían moverse de lugar.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar'))],
      ),
    );
    if (ok != true) return;
    setState(() { n.chapters.removeAt(i); busy = true; });
    await _commit();
    if (mounted) setState(() => busy = false);
  }

  Future<void> _deleteNovel() async {
    final bi = store.books.indexWhere((x) => x.id == 'nv${n.id}');
    final act = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Eliminar novela'),
        children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'only'), child: const Text('Quitar de aquí (el libro se queda en la biblioteca)')),
          if (bi >= 0) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'all'), child: const Text('Eliminar también el libro de la biblioteca')),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        ],
      ),
    );
    if (act == null) return;
    if (act == 'all' && bi >= 0) {
      final b = store.books[bi];
      if (b.path.isNotEmpty) { try { File(b.path).deleteSync(); } catch (_) {} }
      store.books.removeAt(bi);
    }
    store.novels.remove(n);
    store.change();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final bi = store.books.indexWhere((x) => x.id == 'nv${n.id}');
    return PopScope(
      onPopInvoked: (_) { _commit(); },
      child: Scaffold(
        backgroundColor: kBg,
        appBar: AppBar(
          title: Text(widget.n == null ? 'Nueva novela' : 'Editar novela'),
          actions: [
            if (store.novels.contains(n)) IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Eliminar novela', onPressed: _deleteNovel),
            if (bi >= 0) TextButton(onPressed: () async { await _commit(); if (mounted) { Navigator.pop(context); widget.openBook(store.books[store.books.indexWhere((x) => x.id == 'nv${n.id}')]); } }, child: const Text('Leer')),
            Padding(padding: const EdgeInsets.only(right: 12), child: FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Listo'))),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ReorderableListView.builder(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
                buildDefaultDragHandles: false,
                header: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Center(child: GestureDetector(onTap: _pickCover, child: _cover(n.cover, 130, 195))),
                  Center(child: TextButton.icon(onPressed: _pickCover, icon: const Icon(Icons.image_outlined), label: Text(n.cover.isEmpty ? 'Elegir portada' : 'Cambiar portada'))),
                  const SizedBox(height: 6),
                  TextField(
                    controller: name,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(labelText: 'Nombre de la novela', filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: author,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(labelText: 'Autor (opcional)', filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
                  ),
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(child: Text('CAPÍTULOS (${n.chapters.length})', style: TextStyle(fontSize: 12, letterSpacing: 2, fontWeight: FontWeight.w700, color: ink.withOpacity(.6)))),
                    if (busy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  ]),
                  const SizedBox(height: 6),
                  FilledButton.tonalIcon(onPressed: () => _chapter(null), icon: const Icon(Icons.add), label: const Text('Añadir capítulo')),
                  if (n.chapters.isEmpty) const Padding(padding: EdgeInsets.fromLTRB(4, 14, 4, 4), child: Text('Cuando añadas el primer capítulo, la novela aparece en tu biblioteca para leerla. Cada capítulo nuevo se suma solo.', style: TextStyle(fontSize: 12))),
                  const SizedBox(height: 6),
                ]),
                itemCount: n.chapters.length,
                onReorder: (a, b) async {
                  if (b > a) b -= 1;
                  setState(() { final c = n.chapters.removeAt(a); n.chapters.insert(b, c); busy = true; });
                  await _commit();
                  if (mounted) setState(() => busy = false);
                },
                itemBuilder: (_, i) {
                  final c = n.chapters[i];
                  return Container(
                    key: ValueKey('${n.id}-$i-${c.title}-${c.text.length}'),
                    margin: const EdgeInsets.only(top: 8),
                    decoration: BoxDecoration(color: Colors.white.withOpacity(.85), borderRadius: BorderRadius.circular(18)),
                    child: ListTile(
                      onTap: () => _chapter(i),
                      leading: ReorderableDragStartListener(index: i, child: const Padding(padding: EdgeInsets.all(6), child: Icon(Icons.drag_handle))),
                      title: Text(c.title.isEmpty ? 'Capítulo ${i + 1}' : c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${c.text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length} palabras', style: const TextStyle(fontSize: 11)),
                      trailing: IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Eliminar capítulo', onPressed: () => _removeChapter(i)),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ChapterEditor extends StatefulWidget {
  final Novel novel;
  final int? index;
  const ChapterEditor({super.key, required this.novel, this.index});
  @override
  State<ChapterEditor> createState() => _CHE();
}

class _CHE extends State<ChapterEditor> {
  late final TextEditingController title = TextEditingController(text: widget.index == null ? 'Capítulo ${widget.novel.chapters.length + 1}' : widget.novel.chapters[widget.index!].title);
  late final TextEditingController text = TextEditingController(text: widget.index == null ? '' : widget.novel.chapters[widget.index!].text);

  @override
  void dispose() {
    title.dispose();
    text.dispose();
    super.dispose();
  }

  Future<void> _file() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['txt', 'md']);
    final p = r?.files.single.path;
    if (p == null) return;
    try {
      var s = utf8.decode(await File(p).readAsBytes(), allowMalformed: true);
      if (s.startsWith('\uFEFF')) s = s.substring(1);
      setState(() => text.text = s);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No pude leer ese archivo. Prueba con un .txt en UTF-8 o pega el texto.')));
    }
  }

  void _save() {
    if (text.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('El capítulo está vacío')));
      return;
    }
    final c = NChap(title.text.trim().isEmpty ? 'Capítulo ${(widget.index ?? widget.novel.chapters.length) + 1}' : title.text.trim(), text.text);
    if (widget.index == null) {
      widget.novel.chapters.add(c);
    } else {
      widget.novel.chapters[widget.index!] = c;
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: kBg,
        appBar: AppBar(
          title: Text(widget.index == null ? 'Nuevo capítulo' : 'Editar capítulo'),
          actions: [Padding(padding: const EdgeInsets.only(right: 12), child: FilledButton(onPressed: _save, child: const Text('Guardar')))],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(children: [
                  TextField(controller: title, decoration: InputDecoration(labelText: 'Título del capítulo', filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none))),
                  const SizedBox(height: 10),
                  Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: _file, icon: const Icon(Icons.upload_file), label: const Text('Cargar desde un archivo .txt'))),
                  Expanded(
                    child: TextField(
                      controller: text,
                      maxLines: null,
                      expands: true,
                      textAlignVertical: TextAlignVertical.top,
                      keyboardType: TextInputType.multiline,
                      decoration: InputDecoration(hintText: 'Pega aquí el texto del capítulo. Cada salto de línea será un párrafo nuevo.', filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      );
}
