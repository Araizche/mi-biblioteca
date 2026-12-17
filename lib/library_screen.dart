import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:android_intent_plus/android_intent.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:window_manager/window_manager.dart';
import 'background.dart';
import 'cover_editor.dart';
import 'engines.dart';
import 'history.dart';
import 'novels.dart';
import 'stats.dart';
import 'reader_screen.dart';
import 'services.dart';
import 'store.dart';
import 'sync.dart';

const _pink = kPink; // rosa de la guía: sombras y barras de avance

// Un proceso en curso (traducción, conversión de PDF o transferencia) para la pestaña "Procesos"
class _P {
  final IconData icon;
  final String title, sub;
  final double? value;
  final List<Widget> actions;
  _P(this.icon, this.title, this.sub, this.value, this.actions);
}

class _Sample {
  final DateTime t;
  final double v;
  _Sample(this.t, this.v);
}

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override
  State<LibraryScreen> createState() => _LS();
}

class _LS extends State<LibraryScreen> {
  final _sk = GlobalKey<ScaffoldState>();
  String? _openList; // lista abierta dentro de la pestaña Listas
  bool busy = false;
  bool _offering = false;
  bool _searching = false;
  String _query = '';
  final _searchCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    importer.addListener(_onImporter);
  }

  @override
  void dispose() {
    importer.removeListener(_onImporter);
    _searchCtl.dispose();
    super.dispose();
  }

  // Avisos del importador: errores y libros en otro idioma (para ofrecer la traducción)
  void _onImporter() {
    if (!mounted) return;
    final e = importer.error;
    if (e != null) { importer.error = null; msg(e); }
    if (!_offering && importer.offers.isNotEmpty) {
      _offering = true;
      _drain();
    }
  }

  Future<void> _drain() async {
    while (importer.offers.isNotEmpty && mounted) {
      final b = importer.offers.removeAt(0);
      await _offer(b);
    }
    _offering = false;
  }

  void msg(String t) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t))); }

  Future<void> _import() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['epub', 'pdf'], allowMultiple: true);
    if (r == null) return;
    final targetList = _openList; // si se agrega desde dentro de una lista, el libro queda en esa lista
    final before = store.books.map((b) => b.sid).toSet();
    setState(() => busy = true);
    for (final f in r.files) {
      if (f.path == null) continue;
      try {
        final m = await importer.start(f.path!, Platform.isAndroid ? (f.identifier ?? '') : (f.path ?? ''));
        if (m != null) msg(m);
      } catch (e) {
        importStatus.value = '';
        msg('No pude abrir ${f.name}: ${e.toString().replaceFirst('Exception: ', '')}');
      }
    }
    if (targetList != null && store.sagas.contains(targetList)) {
      for (final b in store.books) { if (!before.contains(b.sid)) store.setSaga(b, targetList); }
    }
    store.change();
    if (mounted) setState(() => busy = false);
  }

  // Al detectar un libro que no está en español, ofrece traducirlo a un EPUB aparte
  Future<void> _offer(Book b) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: const Text('Este libro parece estar en otro idioma'),
      content: Text('"${b.title}"\n\nPuedo traducirlo a español y crear un EPUB nuevo en tu biblioteca. El original no se modifica. Tarda varios minutos y sigue en segundo plano: puedes seguir usando la app, pero ten en cuenta que debe quedarse abierta.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ahora no')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Traducir')),
      ],
    ));
    if (ok == true) { bookTr.run(b); msg('Traduciendo en segundo plano'); }
  }

  Future<void> _cover(Book b) async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image);
    if (r?.files.single.path == null || !mounted) return;
    final bytes = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => CoverEditor(path: r!.files.single.path!)));
    if (bytes == null) return;
    final dest = '${store.dir}/covers/${b.id}_${DateTime.now().millisecondsSinceEpoch}.png';
    await File(dest).writeAsBytes(bytes);
    b.cover = dest;
    store.change();
    syncNovelFromBook(b);
  }

  // Imagen de una lista (cuadrada, igual que en el historial)
  Future<void> _listImage(String name) async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = r?.files.single.path;
    if (path == null || !mounted) return;
    final bytes = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => CoverEditor(path: path, ratio: 1)));
    if (bytes == null) return;
    final d = Directory('${store.dir}/covers');
    if (!d.existsSync()) d.createSync(recursive: true);
    final dest = '${d.path}/lista_${DateTime.now().millisecondsSinceEpoch}.png';
    await File(dest).writeAsBytes(bytes);
    store.sagaImg[name] = dest;
    store.change();
  }

  Widget _listThumb(String name, double size) {
    final p = store.sagaImg[name];
    return GestureDetector(
      onTap: () => _listImage(name),
      child: Tooltip(
        message: 'Cambiar imagen',
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            width: size,
            height: size,
            child: p != null && File(p).existsSync()
                ? Image.file(File(p), fit: BoxFit.cover)
                : Container(color: kPinkLight, alignment: Alignment.center, child: Text(name.isEmpty ? '?' : name.substring(0, 1).toUpperCase(), style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: size * .45, color: kAccent))),
          ),
        ),
      ),
    );
  }

  Future<void> _editCover(Book b) async {
    if (b.cover == null || !File(b.cover!).existsSync()) { msg('Este libro aún no tiene imagen. Usa "Cambiar imagen" o "Usar primera página"'); return; }
    final bytes = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => CoverEditor(path: b.cover!)));
    if (bytes == null) return;
    final dest = '${store.dir}/covers/${b.id}_${DateTime.now().millisecondsSinceEpoch}.png';
    await File(dest).writeAsBytes(bytes);
    b.cover = dest;
    store.change();
    syncNovelFromBook(b);
  }

  Future<void> _firstPage(Book b) async {
    if (b.path.isEmpty) { msg('Primero tienes que tener el libro en este dispositivo'); return; }
    msg('Buscando la primera página...');
    final p = await autoCover(b);
    if (p == null) { msg('No pude generar la portada'); return; }
    b.cover = p;
    store.change();
  }

  // Ver origen: en la compu abre la carpeta del archivo; en el celular abre la app de Archivos
  Future<void> _showOrigin(Book b) async {
    try {
      if (Platform.isWindows) {
        final o = b.origin;
        final target = (o.isNotEmpty && File(o).existsSync()) ? o : b.path;
        await Process.run('explorer.exe', ['/select,', target]);
        if (target != o) msg('El archivo original ya no está en su lugar; te muestro la copia que guarda la app');
      } else if (Platform.isAndroid) {
        var folder = 'Download';
        final id = b.origin;
        if (id.contains('externalstorage.documents') && id.contains('/document/')) {
          final dec = Uri.decodeComponent(id.split('/document/').last);
          final m = RegExp(r'^primary:(.*)/[^/]+$').firstMatch(dec);
          if (m != null && m.group(1)!.isNotEmpty) folder = m.group(1)!;
        }
        await AndroidIntent(
          action: 'action_view',
          data: 'content://com.android.externalstorage.documents/document/primary%3A${Uri.encodeComponent(folder)}',
          type: 'vnd.android.document/directory',
        ).launch();
      }
    } catch (_) {
      msg('No pude abrir la carpeta');
    }
  }

  // Eliminar una lista: se borra en todos tus dispositivos (los libros se quedan)
  Future<void> _deleteList(String s) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: const Text('¿Eliminar la lista?'),
      content: Text('"$s" se borrará de todos tus dispositivos. Los libros no se borran.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar')),
      ],
    ));
    if (ok != true) return;
    store.deleteSaga(s);
    store.change();
  }

  Future<void> _rename(Book b) async {
    final c = TextEditingController(text: b.title);
    await showDialog(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)), 
      title: const Text('Cambiar nombre'),
      content: TextField(controller: c, autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () { if (c.text.trim().isNotEmpty) { b.title = c.text.trim(); store.change(); syncNovelFromBook(b); } Navigator.pop(ctx); }, child: const Text('Guardar')),
      ],
    ));
  }

  Future<void> _reparar(Book b) async {
    final note = ValueNotifier('Buscando bloques en inglés...');
    showDialog(context: context, barrierDismissible: false, builder: (_) => PopScope(canPop: false, child: AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: const Text('Reparando traducción'),
      content: ValueListenableBuilder<String>(valueListenable: note, builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const LinearProgressIndicator(), const SizedBox(height: 14), Text(v), const SizedBox(height: 8),
        const Text('Mantén la app abierta.', style: TextStyle(fontSize: 12)),
      ])),
    )));
    String res;
    try {
      final n = await repararTraduccion(b, (t) => note.value = t);
      res = n == 0 ? 'No encontré bloques en inglés.' : 'Se tradujeron $n bloques que estaban en inglés.';
    } catch (e) {
      res = e.toString().replaceFirst('Exception: ', '');
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    store.change();
    msg(res);
  }

  Future<void> _retraducir(Book b) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: const Text('Volver a traducir'),
      content: const Text('Se borra la traducción guardada y se hace de nuevo desde cero, con las reglas nuevas. La versión en español se reemplaza y conserva tu avance, subrayados y marcadores. Gasta cuota de Gemini.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Traducir de nuevo')),
      ],
    ));
    if (ok != true) return;
    unawaited(bookTr.runFresh(b));
    msg('Traduciendo de nuevo en segundo plano. Mantén la app abierta');
  }

  Future<void> _saga(Book b) async {
    final c = TextEditingController();
    await showDialog(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)), 
      title: const Text('Agregar a una lista'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ...store.sagas.map((s) => ListTile(leading: Icon(b.saga == s ? Icons.check_circle : Icons.circle_outlined), title: Text(s), onTap: () { store.setSaga(b, s); store.change(); Navigator.pop(ctx); })),
        if (b.saga != null) TextButton(onPressed: () { store.setSaga(b, null); store.change(); Navigator.pop(ctx); }, child: const Text('Quitar de la lista')),
        TextField(controller: c, decoration: const InputDecoration(hintText: 'O crea una lista nueva')),
      ])),
      actions: [TextButton(onPressed: () { final n = c.text.trim(); if (n.isNotEmpty) { store.setSaga(b, n); store.change(); } Navigator.pop(ctx); }, child: const Text('Listo'))],
    ));
  }

  Future<void> _newList() async {
    final c = TextEditingController();
    await showDialog(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)), 
      title: const Text('Nueva lista'),
      content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: 'Nombre de la lista o saga')),
      actions: [TextButton(onPressed: () { final n = c.text.trim(); if (n.isNotEmpty && !store.sagas.contains(n)) { store.addSaga(n); store.change(); } Navigator.pop(ctx); }, child: const Text('Crear'))],
    ));
  }

  Future<void> _key() async {
    final c = TextEditingController();
    await showDialog(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)), 
      title: const Text('Traductor natural (Gemini)'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('La app ya trae una clave integrada y no necesitas hacer nada. Solo pega aquí otra clave de aistudio.google.com/apikey si algún día quieres cambiarla. Déjalo vacío para volver a la clave integrada.', style: TextStyle(fontSize: 13)),
        const SizedBox(height: 10),
        TextField(controller: c, obscureText: true, decoration: const InputDecoration(hintText: 'Clave nueva (opcional)')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () { store.setKey(c.text); Navigator.pop(ctx); }, child: const Text('Guardar')),
      ],
    ));
  }

  Future<void> _export() async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(store.toJson())));
    final path = await FilePicker.platform.saveFile(dialogTitle: 'Guardar respaldo', fileName: 'respaldo_lectura.json', bytes: bytes);
    if (path != null && !isMobile) await File(path).writeAsBytes(bytes);
    msg('Respaldo guardado. Ponlo en Drive u OneDrive para el otro dispositivo');
  }

  Future<void> _importBackup() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    if (r?.files.single.path == null) return;
    store.merge(jsonDecode(await File(r!.files.single.path!).readAsString()));
    msg('Notas y progreso sincronizados');
  }

  bool _opening = false;
  Future<void> _askDownload(Book b) async {
    final cloud = store.inCloud(b.sid);
    if (!cloud && store.holdersOf(b.sid).isEmpty) { msg('Ningún dispositivo tiene este libro ahora'); return; }
    if (store.pending.containsKey(b.sid) || syncSvc.downloading.containsKey(b.sid)) { msg('Este libro ya está en camino'); return; }
    final from = cloud ? 'la nube' : store.holderName(b.sid);
    final mb = (b.cloudSize / 1048576).toStringAsFixed(1);
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: Text(cloud ? 'Descargar libro' : 'Pedir libro'),
      content: Text(cloud
          ? '"${b.title}" está guardado en la nube ($mb MB).\n\nSe descargará a este dispositivo. No hace falta que otro dispositivo esté encendido.'
          : '"${b.title}" está en tu $from ($mb MB).\n\nSe enviará de ese dispositivo a este. El otro dispositivo debe tener la app abierta y con internet. El archivo pasa por la nube solo un momento y se borra al terminar.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ahora no')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(cloud ? 'Descargar' : 'Pedir')),
      ],
    ));
    if (ok != true) return;
    try {
      await syncSvc.request(b);
      msg(cloud ? 'Descargando desde la nube' : 'Pedido enviado a tu $from');
    } catch (e) {
      msg('No se pudo pedir: ${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  // Qué traductores se usaron en este libro
  void _trHistory(Book b) {
    final total = b.trEngines.values.fold<int>(0, (a, c) => a + c);
    final l = b.trEngines.entries.toList()..sort((a, c) => c.value.compareTo(a.value));
    final d = b.trTs == 0 ? null : DateTime.fromMillisecondsSinceEpoch(b.trTs);
    final mixed = l.where((e) => !e.key.endsWith('(reparación)')).length > 1;
    showDialog(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: const Text('Historial de traducción'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(b.title, style: const TextStyle(fontWeight: FontWeight.w700)),
        if (d != null) Text('Terminada el ${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}', style: TextStyle(fontSize: 12, color: ink.withOpacity(.65))),
        const SizedBox(height: 10),
        Text(mixed ? 'En este libro se usó más de un traductor:' : 'Todo el libro se tradujo con un solo traductor:', style: const TextStyle(fontSize: 13)),
        const SizedBox(height: 8),
        for (final e in l) Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${e.key}: ${e.value} párrafos (${total == 0 ? 0 : (e.value * 100 / total).round()}%)', style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 3),
            ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(value: total == 0 ? 0 : e.value / total, minHeight: 5, backgroundColor: kPinkLight, color: _pink)),
          ]),
        ),
        const SizedBox(height: 4),
        Text('Cuenta los párrafos de cada motor. Los de "reparación" son los que se volvieron a traducir después.', style: TextStyle(fontSize: 11, color: ink.withOpacity(.65))),
      ])),
      actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
    ));
  }

  // En Windows, la X de la ventana solo minimiza; para salir de verdad se usa esta opción
  Future<void> _quit() async {
    if (bg.hasWork) {
      final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        title: const Text('Hay tareas en curso'),
        content: const Text('Si cierras ahora, las traducciones y envíos se pausan y continúan cuando abras la app otra vez.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Seguir abierta')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Cerrar')),
        ],
      ));
      if (ok != true) return;
    }
    await store.save();
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }

  Future<void> _uploadAll() async {
    if (!syncSvc.enabled) { msg('La sincronización no está configurada'); return; }
    final l = store.books.where((b) => b.path.isNotEmpty && b.load >= 1 && !store.inCloud(b.sid)).toList();
    if (l.isEmpty) { msg('Todos tus libros ya están en la nube'); return; }
    msg('Subiendo ${l.length} libros a la nube, uno por uno. Mantén la app abierta');
    for (final b in l) { await syncSvc.uploadCloud(b); if (!mounted) return; }
    msg('Listo: tus libros están en la nube');
  }

  Future<void> _deleteAll(Book b) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: const Text('¿Eliminar de todos lados?'),
      content: Text('"${b.title}" se borrará de este dispositivo y de tus otros dispositivos, junto con sus notas.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar')),
      ],
    ));
    if (ok != true) return;
    if (b.path.isNotEmpty) { try { File(b.path).deleteSync(); } catch (_) {} }
    if (store.inCloud(b.sid)) unawaited(syncSvc.removeCloud(b.sid));
    store.deletedBooks[b.sid] = DateTime.now().millisecondsSinceEpoch;
    store.books.remove(b);
    store.change();
  }

  Future<void> _open(Book b) async {
    if (_opening) return;
    if (b.path.isEmpty) { await _askDownload(b); return; }
    if (b.load < 1 && !File(b.path).existsSync()) { msg('Preparando el libro, espera unos segundos...'); return; }
    _opening = true;
    ScaffoldMessenger.of(context).clearSnackBars();
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ReaderScreen(book: b)));
    _opening = false;
    if (mounted) setState(() {});
  }

  void _action(Book b, String v) {
    if (v == 'editnovel') editNovel(context, b, _open);
    if (v == 'name') _rename(b);
    if (v == 'cover') _cover(b);
    if (v == 'ecover') _editCover(b);
    if (v == 'fp') _firstPage(b);
    if (v == 'origin') _showOrigin(b);
    if (v == 'list') _saga(b);
    if (v == 'dl') _askDownload(b);
    if (v == 'cpend') syncSvc.cancel(b);
    if (v == 'rm') { try { File(b.path).deleteSync(); } catch (_) {} b.path = ''; store.change(); msg('Quitado de este dispositivo. Sigue en tu otro dispositivo o en la nube'); }
    if (v == 'delall') _deleteAll(b);
    if (v == 'cup') { unawaited(syncSvc.uploadCloud(b)); msg('Subiendo a la nube. Mantén la app abierta'); }
    if (v == 'cupc') syncSvc.cancelUpload(b.sid);
    if (v == 'cdel') { unawaited(syncSvc.removeCloud(b.sid)); msg('Quitado de la nube. Los libros de tus dispositivos siguen ahí'); }
    if (v == 'tr') { if (b.path.isEmpty) { msg('Primero descarga el libro'); } else { bookTr.run(b); msg('Traduciendo en segundo plano. Mantén la app abierta'); } }
    if (v == 'cancel') bookTr.cancel(b.id);
    if (v == 'fix') _reparar(b);
    if (v == 'thist') _trHistory(b);
    if (v == 'tr2') _retraducir(b);
    if (v == 'del') { if (b.path.isNotEmpty) { try { File(b.path).deleteSync(); } catch (_) {} } store.books.remove(b); if (b.isNovel) { store.novels.removeWhere((n) => 'nv${n.id}' == b.id); } store.change(); }
  }

  Widget _coverImg(Book b, {double radius = 10, double? fontSize}) => ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Container(
          color: coverPastel(b.title),
          child: b.cover != null && File(b.cover!).existsSync()
              ? Image.file(File(b.cover!), fit: BoxFit.cover, width: double.infinity, height: double.infinity)
              : Center(child: Padding(padding: const EdgeInsets.all(8), child: Text(b.title, textAlign: TextAlign.center, maxLines: 5, overflow: TextOverflow.ellipsis, style: serif(fontSize ?? 15, color: kText)))),
        ),
      );

  // Opciones de un libro: hoja desde abajo con el título arriba y un ícono delgado en cada opción
  List<(String, String, IconData)> _bookOpts(Book b) {
    final remote = b.path.isEmpty;
    final pend = store.pending.containsKey(b.sid);
    return [
      if (remote)
        pend ? ('cpend', 'Cancelar pedido', Icons.close) : ('dl', store.inCloud(b.sid) ? 'Descargar de la nube' : 'Pedir a ${store.holderName(b.sid)}', Icons.cloud_download_outlined),
      if (b.isNovel) ('editnovel', 'Editar novela y capítulos', Icons.edit_note),
      ('name', 'Cambiar nombre', Icons.drive_file_rename_outline),
      ('cover', 'Cambiar imagen', Icons.image_outlined),
      ('ecover', 'Acomodar portada', Icons.crop_outlined),
      if (!remote) ('fp', 'Usar primera página como portada', Icons.auto_stories_outlined),
      if (!remote) ('origin', 'Ver origen', Icons.folder_open_outlined),
      ('list', 'Agregar a una lista', Icons.playlist_add),
      if (!remote)
        bookTr.active(b.id) ? ('cancel', 'Cancelar traducción', Icons.close) : ('tr', 'Traducir a español (crear EPUB)', Icons.translate),
      if (!remote && !bookTr.active(b.id) && store.books.any((x) => x.id == '${b.id}es')) ('tr2', 'Volver a traducir desde cero', Icons.refresh),
      if (b.trEngines.isNotEmpty) ('thist', 'Historial de traducción', Icons.history),
      if (!remote && b.lang == 'es' && b.id.endsWith('es')) ('fix', 'Reparar bloques en inglés', Icons.auto_fix_high_outlined),
      if (!remote && syncSvc.uploading.containsKey(b.sid)) ('cupc', 'Cancelar subida a la nube', Icons.cloud_off_outlined)
      else if (!remote && syncSvc.enabled) ('cup', store.inCloud(b.sid) ? 'Actualizar copia en la nube' : 'Guardar en la nube', Icons.cloud_upload_outlined),
      if (store.inCloud(b.sid)) ('cdel', 'Quitar de la nube', Icons.cloud_off_outlined),
      if (!remote && (b.cloudN > 0 || store.inCloud(b.sid))) ('rm', 'Quitar de este dispositivo', Icons.smartphone_outlined),
      if (b.cloudN > 0 || store.inCloud(b.sid)) ('delall', 'Eliminar de todos lados', Icons.delete_outline) else ('del', 'Eliminar', Icons.delete_outline),
    ];
  }

  void _bookSheet(Book b) {
    final opts = _bookOpts(b);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * .85),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 6), child: Text(b.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: serif(20))),
          Flexible(child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 12), children: [
            for (final o in opts)
              ListTile(
                dense: true,
                leading: Icon(o.$3, size: 22, color: (o.$1 == 'del' || o.$1 == 'delall') ? kAccent : kText2),
                title: Text(o.$2, style: sans(15, color: (o.$1 == 'del' || o.$1 == 'delall') ? kAccent : kText)),
                onTap: () { Navigator.pop(ctx); _action(b, o.$1); },
              ),
          ])),
        ]),
      )),
    );
  }

  Widget _card(Book b) {
        final running = bookTr.running(b.id);
    final tp = bookTr.progress[b.id] ?? 0;
    final st = bookTr.status[b.id];
    final remote = b.path.isEmpty;
    final dl = syncSvc.downloading[b.sid];
    final pend = store.pending.containsKey(b.sid);
    return GestureDetector(
      onTap: () => _open(b),
      onLongPress: () => _bookSheet(b),
      onSecondaryTap: () => _bookSheet(b),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Stack(children: [
          Positioned.fill(child: Container(
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), boxShadow: [BoxShadow(color: _pink.withOpacity(.55), blurRadius: 14, offset: const Offset(0, 6))]),
            child: _coverImg(b),
          )),
          if (running) Positioned.fill(child: IgnorePointer(child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Container(
            color: Colors.white.withOpacity(.72),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              SizedBox(width: 46, height: 46, child: CircularProgressIndicator(value: tp == 0 ? null : tp, strokeWidth: 4, color: _pink)),
              const SizedBox(height: 10),
              Text('${bookTr.isPaused(b.id) ? 'Pausada' : 'Traduciendo'}\n${(tp * 100).round()}%', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
            ]),
          )))),
          if (b.load < 1) Positioned(left: 0, right: 0, bottom: 0, child: IgnorePointer(child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            decoration: BoxDecoration(color: Colors.white.withOpacity(.88), borderRadius: const BorderRadius.vertical(bottom: Radius.circular(10))),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('Cargando ${(b.load * 100).round()}%  ·  ya puedes leer', textAlign: TextAlign.center, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
              const SizedBox(height: 5),
              ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(value: b.load, minHeight: 5, backgroundColor: kPinkLight, color: _pink)),
            ]),
          ))),
          if (!running && bookTr.queued(b.id)) Positioned.fill(child: IgnorePointer(child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Container(
            color: Colors.white.withOpacity(.7),
            child: const Center(child: Text('En cola\nde traducción', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
          )))),
          if (remote || dl != null) Positioned.fill(child: IgnorePointer(child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Container(
            color: Colors.white.withOpacity(.62),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              (dl != null || pend)
                  ? SizedBox(width: 46, height: 46, child: CircularProgressIndicator(value: (dl == null || dl == 0) ? null : dl, strokeWidth: 4, color: _pink))
                  : const Icon(Icons.cloud_download_outlined, size: 40, color: ink),
              const SizedBox(height: 8),
              Text(
                dl != null
                    ? 'Recibiendo\n${(dl * 100).round()}%'
                    : pend
                        ? 'Pedido enviado\nesperando a ${store.holderName(b.sid)}'
                        : '${store.inCloud(b.sid) ? 'En la nube' : 'En tu ${store.holderName(b.sid)}'}\n${(b.cloudSize / 1048576).toStringAsFixed(1)} MB',
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
              ),
            ]),
          )))),
          Positioned(top: 6, right: 6, child: GestureDetector(
            onTap: () => _bookSheet(b),
            child: Container(
              width: 30, height: 30,
              decoration: BoxDecoration(color: Colors.white.withOpacity(.72), shape: BoxShape.circle),
              child: const Icon(Icons.more_horiz, size: 18, color: kText2),
            ),
          )),
        ])),
        const SizedBox(height: 8),
        Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(13, weight: FontWeight.w800)),
        if (b.author.isNotEmpty) Text(b.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(11, color: kMute)),
        if (syncSvc.uploading.containsKey(b.sid)) Text('Subiendo a la nube ${((syncSvc.uploading[b.sid] ?? 0) * 100).round()}%', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700))
        else if (store.inCloud(b.sid)) Text('En la nube', style: TextStyle(fontSize: 10, color: ink.withOpacity(.55))),
        if (st != null && !running) Text(st, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: kAccent)),
      ]),
    );
  }

  Widget _continue() {
    if (_searching) return const SizedBox.shrink(); // solo se oculta mientras se busca
    Book? last;
    for (final b in store.books) { if (!b.isNovel && b.pct > 0 && b.pct < 1 && (last == null || b.upd > last.upd)) last = b; }
    if (last == null) return const SizedBox.shrink();
    final b = last;
    return GestureDetector(
      onTap: () => _open(b),
      child: Container(
        margin: const EdgeInsets.fromLTRB(20, 6, 20, 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(color: Colors.white.withOpacity(.6), borderRadius: BorderRadius.circular(18), border: Border.all(color: kLine.withOpacity(.7))),
        child: Row(children: [
          SizedBox(width: 40, height: 56, child: _coverImg(b, radius: 6, fontSize: 6)),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('CONTINUAR LEYENDO', style: sans(10, color: kMute, weight: FontWeight.w800, spacing: 1.6)),
            const SizedBox(height: 2),
            Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(15.5, weight: FontWeight.w800)),
            const SizedBox(height: 7),
            ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: b.pct, minHeight: 4, backgroundColor: kPinkLight, color: kPink)),
          ])),
          const SizedBox(width: 14),
          Text('${(b.pct * 100).round()}%', style: sans(13.5, color: kAccent, weight: FontWeight.w800)),
          const SizedBox(width: 2),
          const Icon(Icons.chevron_right, size: 20, color: kText2),
        ]),
      ),
    );
  }

  Widget _act(IconData i, String t, VoidCallback f) => TextButton.icon(
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: kText2),
        onPressed: f,
        icon: Icon(i, size: 18),
        label: Text(t, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
      );

  // Todo lo que está en proceso: traducciones, conversiones de PDF y transferencias
  // Los libros se acomodan por orden de lectura: el último que leíste o agregaste va primero.
  List<Book> _byReading(Iterable<Book> src) {
    final l = src.toList();
    final idx = {for (var i = 0; i < l.length; i++) l[i]: i};
    // Va primero lo último que leíste o que agregaste (lo nuevo queda arriba hasta que abras otro libro)
    int k(Book x) => x.upd > x.added ? x.upd : x.added;
    l.sort((a, b) => k(a) != k(b) ? k(b).compareTo(k(a)) : idx[a]!.compareTo(idx[b]!));
    return l;
  }

  final Map<String, List<_Sample>> _samples = {}; // avance de cada proceso, para calcular cuánto falta

  // Tiempo aproximado que falta, según qué tan rápido ha avanzado el proceso
  String _eta(String key, double? v, bool active) {
    if (!active || v == null) { _samples.remove(key); return ''; }
    final now = DateTime.now();
    final l = _samples.putIfAbsent(key, () => []);
    if (l.isNotEmpty && v < l.last.v) l.clear(); // volvió a empezar
    if (l.isEmpty || now.difference(l.last.t).inSeconds >= 3 || v != l.last.v) {
      if (l.isEmpty || now.difference(l.last.t).inSeconds >= 3) l.add(_Sample(now, v));
    }
    while (l.length > 2 && now.difference(l.first.t).inMinutes >= 3) { l.removeAt(0); }
    if (l.length > 60) l.removeAt(0);
    if (v >= .999) return '';
    final a = l.first, z = _Sample(now, v);
    final dt = z.t.difference(a.t).inSeconds, dv = z.v - a.v;
    if (dt < 10 || dv <= 0.002) return '  ·  calculando el tiempo...';
    final secs = ((1 - v) * dt / dv).round();
    if (secs < 60) return '  ·  falta menos de 1 min';
    final m = (secs / 60).round();
    if (m < 60) return '  ·  faltan ~$m min';
    final h = m ~/ 60, rm = m % 60;
    if (h < 24) return '  ·  faltan ~${h} h${rm == 0 ? '' : ' $rm min'}';
    final d = (h / 24).round();
    return '  ·  faltan ~$d ${d == 1 ? 'día' : 'días'}';
  }

  List<_P> _procItems() {
    final out = <_P>[];
    Book? bk(String id) => store.books.where((x) => x.id == id).firstOrNull;
    final ids = <String>[...bookTr.runningIds, ...bookTr.queue];
    final nRun = bookTr.runningIds.length;
    for (var k = 0; k < ids.length; k++) {
      final id = ids[k];
      final b = bk(id);
      if (b == null) continue;
      final run = bookTr.running(id), pa = bookTr.isPaused(id);
      final v = bookTr.progress[id] ?? store.trProgress[id] ?? 0.0;
      final pct = (v * 100).round();
      if (pa || !run) _samples.remove('tr:$id'); // en pausa o en cola: el cálculo vuelve a empezar al reanudar
      final sub = run
          ? (pa ? 'Traducción pausada · $pct%' : 'Traduciendo · $pct%${_eta('tr:$id', v, true)}')
          : (pa ? 'Traducción en pausa (en cola) · $pct%' : 'Traducción en cola · lugar ${k - nRun + 1}');
      out.add(_P(Icons.translate, b.title, sub, (run || pa) ? v : 0.0, [
        if (!run && !pa) _act(Icons.vertical_align_top, 'Priorizar', () => bookTr.prioritize(id)),
        pa ? _act(Icons.play_arrow, 'Reanudar', () => bookTr.resumeOne(id)) : _act(Icons.pause, 'Pausar', () => bookTr.pause(id)),
        _act(Icons.stop_circle_outlined, 'Detener', () => bookTr.cancel(id)),
      ]));
    }
    for (final e in bookTr.status.entries) {
      if (bookTr.active(e.key)) continue;
      final b = bk(e.key);
      if (b == null) continue;
      final id = e.key;
      out.add(_P(Icons.error_outline, b.title, e.value, null, [
        _act(Icons.refresh, 'Reanudar', () => bookTr.run(b)),
        _act(Icons.close, 'Descartar', () => bookTr.dismiss(id)),
      ]));
    }
    for (final e in importer.conv.entries) {
      final st = importer.convState(e.key);
      final b = bk(e.key);
      if (st.isEmpty || b == null) continue;
      final pct = (b.load * 100).round();
      final id = e.key;
      final etaPdf = _eta('pdf:$id', b.load, st == 'run');
      out.add(_P(Icons.picture_as_pdf_outlined, b.title,
          st == 'wait' ? 'Conversión en espera' : st == 'pause' ? 'Conversión pausada · $pct%' : 'Convirtiendo PDF · $pct%$etaPdf (ya puedes leer)', st == 'wait' ? 0.0 : b.load, [
        if (st == 'run') _act(Icons.pause, 'Pausar', () => importer.pauseConv(id)),
        if (st == 'pause') _act(Icons.play_arrow, 'Reanudar', () => importer.resumeConv(id)),
        _act(Icons.stop_circle_outlined, 'Detener', () => importer.cancelConv(id)),
      ]));
    }
    for (final b in store.books) {
      final d = syncSvc.downloading[b.sid];
      if (d != null) {
        out.add(_P(Icons.download_outlined, b.title, 'Recibiendo de tu otro dispositivo · ${(d * 100).round()}%${_eta('dl:${b.sid}', d, true)}', d, [_act(Icons.stop_circle_outlined, 'Detener', () => syncSvc.cancel(b))]));
      } else if (store.pending.containsKey(b.sid)) {
        out.add(_P(Icons.hourglass_top, b.title, 'Pedido enviado · esperando a ${store.holderName(b.sid)}', null, [_act(Icons.stop_circle_outlined, 'Detener', () => syncSvc.cancel(b))]));
      } else if (syncSvc.sending.contains(b.sid)) {
        out.add(_P(Icons.upload_outlined, b.title, 'Enviando a tu otro dispositivo', null, [_act(Icons.stop_circle_outlined, 'Detener', () => syncSvc.cancelSend(b.sid))]));
      }
    }
    final alive = <String>{
      for (final id in bookTr.runningIds) 'tr:$id',
      for (final e in importer.conv.entries) 'pdf:${e.key}',
      for (final b in store.books) 'dl:${b.sid}',
    };
    _samples.removeWhere((k, _) => !alive.contains(k));
    return out;
  }

  // Resumen debajo de "Continuar leyendo": toca para ir a la pestaña Procesos
  // Aviso cuando la nube se está llenando
  Widget _spaceBar() {
    final w = syncSvc.spaceWarn;
    if (w == null || _searching) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(color: kPinkLight, borderRadius: BorderRadius.circular(14), border: Border.all(color: kPink.withOpacity(.7))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.cloud_off_outlined, size: 18, color: kAccent),
        const SizedBox(width: 10),
        Expanded(child: Text(w, style: sans(12.5, weight: FontWeight.w600))),
      ]),
    );
  }

  Widget _queueBar() {
    final n = _procItems().length;
    if (n == 0 || _searching) return const SizedBox.shrink();
    return Builder(builder: (ctx) => GestureDetector(
      onTap: () => DefaultTabController.of(ctx).animateTo(2),
      child: Container(
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(color: Colors.white.withOpacity(.55), borderRadius: BorderRadius.circular(14), border: Border.all(color: kLine.withOpacity(.7))),
        child: Row(children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2.2, color: kPink)),
          const SizedBox(width: 12),
          Expanded(child: Text(n == 1 ? '1 proceso en curso' : '$n procesos en curso', style: sans(12.5, weight: FontWeight.w700))),
          Text('Ver', style: sans(12, color: kAccent, weight: FontWeight.w800)),
          const Icon(Icons.chevron_right, size: 18, color: kAccent),
        ]),
      ),
    ));
  }

  // Cada proceso va en una tarjeta blanca: portada chica, título, barra de avance, estado y botones
  Widget _procCard(_P p) {
    final bk = store.books.where((x) => x.title == p.title).firstOrNull;
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 6),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18), border: Border.all(color: kLine)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (bk != null) SizedBox(width: 38, height: 54, child: _coverImg(bk, radius: 6, fontSize: 6)) else Padding(padding: const EdgeInsets.only(top: 2), child: Icon(p.icon, size: 22, color: kText2)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: serif(16)),
            const SizedBox(height: 4),
            Text(p.sub, style: sans(11.5, color: kText2, weight: FontWeight.w600)),
            const SizedBox(height: 8),
            if (p.value != null || p.icon != Icons.error_outline)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(value: p.value, minHeight: 5, backgroundColor: kPinkLight, color: kPink)),
              ),
          ])),
        ]),
        Wrap(alignment: WrapAlignment.end, children: p.actions),
      ]),
    );
  }

  // Pestaña "Procesos"
  Widget _processes() {
    final items = _procItems();
    return ListView(padding: const EdgeInsets.fromLTRB(20, 12, 20, 100), children: [
      if (bookTr.busy)
        Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(color: kPinkLight, borderRadius: BorderRadius.circular(18)),
          child: Row(children: [
            const Icon(Icons.translate, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(
              activeEngine.value.isEmpty
                  ? 'Motor elegido: ${engineName(store.engine)}. Aún no ha terminado el primer bloque.'
                  : 'Traduciendo con: ${activeEngine.value}  (motor elegido: ${engineName(store.engine)})',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
          ]),
        ),
      ValueListenableBuilder<String>(
        valueListenable: translatorNote,
        builder: (_, v, __) => v.isEmpty
            ? const SizedBox.shrink()
            : Container(
                margin: const EdgeInsets.only(bottom: 4),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: const Color(0xFFFFF1D6), borderRadius: BorderRadius.circular(18)),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Icon(Icons.info_outline, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text(v, style: const TextStyle(fontSize: 12))),
                ]),
              ),
      ),
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: Colors.white.withOpacity(.72), borderRadius: BorderRadius.circular(22)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Expanded(child: Text('Traducciones a la vez', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [ButtonSegment(value: 1, label: Text('1')), ButtonSegment(value: 2, label: Text('2')), ButtonSegment(value: 3, label: Text('3'))],
              selected: {store.trParallel < 1 ? 1 : (store.trParallel > 3 ? 3 : store.trParallel)},
              onSelectionChanged: (s) => bookTr.setParallel(s.first),
            ),
          ]),
          const SizedBox(height: 4),
          Text('Si pausas una, la siguiente de la cola empieza sola. Con "Priorizar" una traducción en espera pasa al frente.', style: TextStyle(fontSize: 11, color: ink.withOpacity(.65))),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton.icon(onPressed: bookTr.busy ? bookTr.pauseAll : null, icon: const Icon(Icons.pause, size: 18), label: const Text('Pausar todo'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: bookTr.busy ? bookTr.resumeAll : null, icon: const Icon(Icons.play_arrow, size: 18), label: const Text('Reanudar todo'))),
          ]),
        ]),
      ),
      if (items.isEmpty)
        const Padding(padding: EdgeInsets.all(32), child: Text('No hay procesos en curso.\nAquí verás tus traducciones, PDF que se están convirtiendo y libros que se envían entre dispositivos.', textAlign: TextAlign.center))
      else
        for (final it in items) _procCard(it),
    ]);
  }

  Widget _grid(List<Book> bs) => GridView.builder(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 150, crossAxisSpacing: 10, mainAxisSpacing: 14, childAspectRatio: .57),
        itemCount: bs.length,
        itemBuilder: (_, i) => _card(bs[i]),
      );

  void _closeSearch() { _searching = false; _query = ''; _searchCtl.clear(); }

  // Resultados de la búsqueda: todos tus libros por título o autor
  Widget _searchResults() {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return Center(child: Text('Escribe el título o el autor', style: sans(14, color: kMute)));
    final r = _byReading(store.books.where((b) => b.title.toLowerCase().contains(q) || b.author.toLowerCase().contains(q)));
    if (r.isEmpty) return Center(child: Text('No encontré ese libro', style: sans(14, color: kMute)));
    return _grid(r);
  }

  Widget _header(TabController tc, int total, int reading) {
    if (_searching) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Row(children: [
          IconButton(icon: const Icon(Icons.arrow_back, color: kText2), tooltip: 'Cerrar búsqueda', onPressed: () => setState(_closeSearch)),
          Expanded(child: TextField(
            controller: _searchCtl,
            autofocus: true,
            style: sans(16),
            decoration: InputDecoration(hintText: 'Buscar por título o autor', hintStyle: sans(15, color: kMute), border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none),
            onChanged: (v) => setState(() => _query = v),
          )),
          if (_query.isNotEmpty) IconButton(icon: const Icon(Icons.close, color: kText2), onPressed: () => setState(() { _query = ''; _searchCtl.clear(); })),
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 8, 2),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Mi Librería', style: serif(32, height: 1.15)),
          const SizedBox(height: 2),
          Row(children: [
            Icon(syncSvc.syncing ? Icons.sync : (syncSvc.ok ? Icons.cloud_done_outlined : Icons.cloud_off_outlined), size: 13, color: kMute),
            const SizedBox(width: 4),
            Flexible(child: Text('$total libros  ·  $reading en curso  ·  ${syncSvc.status}', maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(11, color: kMute))),
          ]),
        ])),
        IconButton(icon: const Icon(Icons.search, color: kText2), tooltip: 'Buscar', onPressed: () => setState(() => _searching = true)),
        IconButton(icon: const Icon(Icons.more_vert, color: kText2), tooltip: 'Extras', onPressed: () => _extrasSheet(tc)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([store, bookTr, syncSvc, importer, translatorNote, activeEngine]),
        builder: (_, __) {
          final shelf = _byReading(store.books.where((b) => !b.isNovel && b.saga == null)); // las novelas armadas a mano tienen su propio apartado, y los libros que están en una lista solo se ven dentro de ella
          final reading = shelf.where((b) => b.pct > 0 && b.pct < 1).length;
          final procN = _procItems().length;
          return PopScope(
            canPop: _openList == null && !_searching,
            onPopInvoked: (didPop) { if (!didPop) setState(() { if (_searching) { _closeSearch(); } else { _openList = null; } }); },
            child: DefaultTabController(
            length: 5,
            child: Scaffold(
              backgroundColor: kBg,
              // Botón redondo abajo a la derecha: agrega un libro, o crea una lista en la pestaña Listas
              floatingActionButton: Builder(builder: (bctx) {
                final tc = DefaultTabController.of(bctx);
                return ListenableBuilder(
                  listenable: tc,
                  builder: (_, __) {
                    if (_searching) return const SizedBox.shrink();
                    final inList = tc.index == 1 && _openList != null && store.sagas.contains(_openList);
                    final newList = tc.index == 1 && !inList;
                    if (tc.index != 0 && !inList && !newList) return const SizedBox.shrink();
                    if (busy && !newList) {
                      return FloatingActionButton.extended(
                        heroTag: null,
                        onPressed: null,
                        backgroundColor: kPink,
                        foregroundColor: kAccent,
                        elevation: 2,
                        icon: const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: kAccent)),
                        label: ValueListenableBuilder<String>(
                          valueListenable: importStatus,
                          builder: (_, v, __) => Text(v.isEmpty ? 'Procesando...' : v, style: sans(13, color: kAccent, weight: FontWeight.w800)),
                        ),
                      );
                    }
                    return FloatingActionButton(
                      heroTag: null,
                      tooltip: newList ? 'Nueva lista' : 'Agregar libro',
                      onPressed: newList ? _newList : _import,
                      backgroundColor: kPink,
                      foregroundColor: kAccent,
                      elevation: 2,
                      shape: const CircleBorder(),
                      child: const Icon(Icons.add, size: 28),
                    );
                  },
                );
              }),
              body: SafeArea(child: Column(children: [
                Builder(builder: (bctx) => _header(DefaultTabController.of(bctx), shelf.length, reading)),
                // Pestañas solo con texto; la activa lleva una píldora rosita
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 6),
                  child: TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                    indicator: BoxDecoration(color: kPinkLight, borderRadius: BorderRadius.circular(30)),
                    indicatorSize: TabBarIndicatorSize.tab,
                    indicatorPadding: const EdgeInsets.symmetric(horizontal: 2),
                    dividerColor: Colors.transparent,
                    splashFactory: NoSplash.splashFactory,
                    labelColor: kAccent,
                    unselectedLabelColor: kText2,
                    labelStyle: sans(14, weight: FontWeight.w800),
                    unselectedLabelStyle: sans(14, weight: FontWeight.w600),
                    onTap: (_) { if (_searching) setState(_closeSearch); },
                    tabs: [
                      const Tab(height: 36, child: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Libros'))),
                      const Tab(height: 36, child: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Listas'))),
                      Tab(height: 36, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text(procN == 0 ? 'Procesos' : 'Procesos ($procN)'))),
                      const Tab(height: 36, child: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Historial'))),
                      const Tab(height: 36, child: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Novelas'))),
                    ],
                  ),
                ),
                _continue(),
                _spaceBar(),
                _queueBar(),
                Expanded(child: _searching
                    ? _searchResults()
                    : TabBarView(children: [
                        shelf.isEmpty
                            ? Center(child: Padding(padding: const EdgeInsets.all(32), child: Text('Toca el botón + para subir un EPUB o PDF', textAlign: TextAlign.center, style: sans(14, color: kMute))))
                            : _grid(shelf),
                        _lists(),
                        _processes(),
                        HistoryView(openBook: _open),
                        NovelsView(openBook: _open, card: _card),
                      ])),
              ])),
            ),
          ));
        },
      );

  // Extras: hoja desde abajo con cada opción y su ícono delgado
  void _extrasSheet(TabController tc) {
    Widget item(BuildContext ctx, IconData i, String t, VoidCallback f) => ListTile(
          dense: true,
          leading: Icon(i, size: 22, color: kText2),
          title: Text(t, style: sans(15)),
          onTap: () { Navigator.pop(ctx); f(); },
        );
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * .85),
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 4), child: Text('Extras', style: serif(24))),
          Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text('Todo lo que no es leer.', style: sans(12, color: kMute))),
          item(ctx, Icons.query_stats, 'Resumen y estadísticas de lectura', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const StatsScreen()))),
          const Divider(height: 12, color: kLine),
          item(ctx, Icons.sync, 'Sincronizar ahora', () => syncSvc.sync()),
          item(ctx, Icons.file_upload_outlined, 'Exportar respaldo', _export),
          item(ctx, Icons.file_download_outlined, 'Importar respaldo', _importBackup),
          item(ctx, Icons.cloud_upload_outlined, 'Subir todos mis libros a la nube', _uploadAll),
          Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 6), child: Text('Nube: ${(store.cloudBytes / 1048576).toStringAsFixed(0)} MB de ${(SyncService.cloudLimit / 1048576).round()} MB gratis (${store.cloud.values.where((c) => c['del'] != true).length} libros)', style: sans(11, color: kMute))),
          const Divider(height: 12, color: kLine),
          item(ctx, Icons.translate, 'Motor de traducción (${engineName(store.engine)})', () => showEngineDialog(context)),
          item(ctx, Icons.key_outlined, 'Clave del traductor (opcional)', _key),
          item(ctx, Icons.layers_outlined, store.bgKeep ? 'Segundo plano: activado' : 'Segundo plano: desactivado', () { store.bgKeep = !store.bgKeep; store.change(); }),
          if (Platform.isWindows) item(ctx, Icons.power_settings_new, 'Cerrar la aplicación por completo', _quit),
          const SizedBox(height: 12),
        ])),
      )),
    );
  }

  Widget _lists() {
    final open = _openList;
    if (open != null && store.sagas.contains(open)) {
      final bs = _byReading(store.books.where((b) => b.saga == open));
      return Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 12, 0),
          child: Row(children: [
            IconButton(icon: const Icon(Icons.arrow_back), tooltip: 'Volver a las listas', onPressed: () => setState(() => _openList = null)),
            _listThumb(open, 56),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(open, maxLines: 1, overflow: TextOverflow.ellipsis, style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 26, height: 1.1)),
              Text('${bs.length} libros  ·  toca la imagen para cambiarla', style: TextStyle(fontSize: 12, color: ink.withOpacity(.65))),
            ])),
            IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Eliminar lista', onPressed: () => _deleteList(open)),
          ]),
        ),
        Expanded(
          child: bs.isEmpty
              ? const Center(child: Padding(padding: EdgeInsets.all(32), child: Text('Esta lista está vacía. Usa los tres puntos de un libro para agregarlo aquí.', textAlign: TextAlign.center)))
              : _grid(bs),
        ),
      ]);
    }
    return ListView(padding: const EdgeInsets.fromLTRB(20, 12, 20, 100), children: [
        for (final s in store.sagas)
          Container(
            margin: const EdgeInsets.only(top: 12),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20), border: Border.all(color: kLine)),
            child: ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              contentPadding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              leading: _listThumb(s, 56),
              title: Text(s, style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 20)),
              subtitle: Text('${store.books.where((b) => b.saga == s).length} libros'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _deleteList(s)),
                const Icon(Icons.chevron_right),
              ]),
              onTap: () => setState(() => _openList = s),
            ),
          ),
        if (store.sagas.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Aún no hay listas. Crea una aquí o usa los tres puntos de un libro.')),
      ]);
  }
}
