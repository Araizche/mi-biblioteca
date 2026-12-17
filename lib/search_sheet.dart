import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:webview_flutter/webview_flutter.dart' as wf;
import 'package:webview_windows/webview_windows.dart' as ww;
import 'store.dart';

// Ventana de búsqueda dentro de la app: caja editable y la página real de Google (sin Gemini, sin cuota)
class SearchSheet extends StatefulWidget {
  final String text, title;
  const SearchSheet({super.key, required this.text, required this.title});
  @override
  State<SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<SearchSheet> {
  late final TextEditingController q = TextEditingController(text: widget.text);
  wf.WebViewController? _a; // Android
  ww.WebviewController? _w; // Windows
  bool _ready = false;
  String _err = '';
  int tab = 0; // 0 todo, 1 imágenes, 2 traducir
  double _dy = 0; // cuánto se ha bajado la ventana al arrastrar la barra de arriba

  static const _ua = 'Mozilla/5.0 (Linux; Android 14; SM-S926B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36';

  String _url() {
    final t = q.text.trim();
    switch (tab) {
      case 1: return Uri.https('www.google.com', '/search', {'q': t, 'hl': 'es', 'tbm': 'isch'}).toString();
      case 2: return Uri.https('translate.google.com', '/', {'sl': 'auto', 'tl': 'es', 'text': t, 'op': 'translate'}).toString();
      default: return Uri.https('www.google.com', '/search', {'q': t, 'hl': 'es'}).toString();
    }
  }

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      if (Platform.isWindows) {
        final c = ww.WebviewController();
        await c.initialize();
        await c.setBackgroundColor(Colors.white);
        await c.loadUrl(_url());
        _w = c;
      } else {
        _a = wf.WebViewController()
          ..setJavaScriptMode(wf.JavaScriptMode.unrestricted)
          ..setUserAgent(_ua)
          ..loadRequest(Uri.parse(_url()));
      }
      if (mounted) setState(() => _ready = true);
    } catch (e) {
      if (mounted) setState(() => _err = e.toString());
    }
  }

  @override
  void dispose() {
    q.dispose();
    _w?.dispose();
    super.dispose();
  }

  void _go() {
    if (q.text.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    final u = _url();
    if (_w != null) _w!.loadUrl(u);
    if (_a != null) _a!.loadRequest(Uri.parse(u));
  }

  void _add(String w) {
    final cur = q.text.trim();
    if (!cur.toLowerCase().contains(w.toLowerCase())) q.text = '$cur $w';
    q.selection = TextSelection.collapsed(offset: q.text.length);
    if (tab == 2) tab = 0;
    setState(() {});
    _go();
  }

  void _back() {
    if (_w != null) _w!.goBack();
    if (_a != null) _a!.goBack();
  }

  List<String> get _hints => ['significado', 'personaje', 'novela', if (widget.title.isNotEmpty && widget.title.length <= 45) widget.title];

  Widget _view() {
    if (_err.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Text(Platform.isWindows
            ? 'No pude abrir el visor web. En Windows necesita "WebView2 Runtime" de Microsoft (gratis, viene con Edge). Instálalo y vuelve a abrir la app.\n\n$_err'
            : 'No pude abrir el visor web.\n\n$_err'),
      );
    }
    if (!_ready) return const Center(child: CircularProgressIndicator());
    if (_w != null) return ww.Webview(_w!);
    return wf.WebViewWidget(
      controller: _a!,
      // el visor se queda con todos los deslizamientos (arriba/abajo, lados y pellizco)
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<VerticalDragGestureRecognizer>(() => VerticalDragGestureRecognizer()),
        Factory<HorizontalDragGestureRecognizer>(() => HorizontalDragGestureRecognizer()),
        Factory<ScaleGestureRecognizer>(() => ScaleGestureRecognizer()),
        Factory<TapGestureRecognizer>(() => TapGestureRecognizer()),
        Factory<LongPressGestureRecognizer>(() => LongPressGestureRecognizer()),
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Transform.translate(
      offset: Offset(0, _dy),
      child: Container(
      decoration: const BoxDecoration(color: kBg, borderRadius: BorderRadius.vertical(top: Radius.circular(30))),
      padding: EdgeInsets.fromLTRB(16, 10, 16, 12 + bottom),
      child: Column(children: [
        // Desliza esta barra hacia abajo para cerrar. El resto de la ventana desliza la página.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragUpdate: (d) => setState(() => _dy = (_dy + d.delta.dy).clamp(0.0, 900.0)),
          onVerticalDragEnd: (d) {
            if (_dy > 90 || (d.primaryVelocity ?? 0) > 700) {
              Navigator.pop(context);
            } else {
              setState(() => _dy = 0);
            }
          },
          child: SizedBox(
          height: 44,
          child: Stack(alignment: Alignment.center, children: [
            Container(width: 44, height: 5, decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(3))),
            Align(alignment: Alignment.centerRight, child: IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.close), tooltip: 'Cerrar', onPressed: () => Navigator.pop(context))),
          ]),
        )),
        const SizedBox(height: 2),
        TextField(
          controller: q,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _go(),
          style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 20, color: ink),
          decoration: InputDecoration(
            hintText: 'Palabra o frase a buscar',
            filled: true,
            fillColor: Colors.white,
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), tooltip: 'Buscar', onPressed: _go),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
          ),
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.arrow_back, size: 20), tooltip: 'Atrás', onPressed: _back),
            for (final e in const [['Todo', 0], ['Imágenes', 1], ['Traducir', 2]])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(e[0] as String, style: const TextStyle(fontSize: 12)),
                  selected: tab == e[1],
                  onSelected: (_) { setState(() => tab = e[1] as int); _go(); },
                ),
              ),
            const SizedBox(width: 6),
            for (final w in _hints)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ActionChip(visualDensity: VisualDensity.compact, label: Text('+ $w', style: const TextStyle(fontSize: 12)), onPressed: () => _add(w)),
              ),
          ]),
        ),
        const SizedBox(height: 6),
        Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(18), child: ColoredBox(color: Colors.white, child: _view()))),
      ]),
    ));
  }
}
