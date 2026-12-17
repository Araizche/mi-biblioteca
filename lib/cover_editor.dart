import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'theme.dart';
import 'package:flutter/rendering.dart';

// Acomodar la imagen: se ve la foto completa detrás del marco, tú eliges qué parte queda dentro.
// El marco siempre conserva su forma (ratio). La imagen nunca se estira ni deja bordes vacíos:
// lo más que se puede alejar es hasta que cubra todo el marco.
class CoverEditor extends StatefulWidget {
  final String path;
  final double ratio; // ancho / alto del marco (2/3 para portadas, 1 para cuadrado)
  const CoverEditor({super.key, required this.path, this.ratio = 2 / 3});
  @override
  State<CoverEditor> createState() => _CE();
}

class _CE extends State<CoverEditor> {
  final key = GlobalKey();
  Size? isz; // tamaño real de la foto
  double s = 1, ox = 0, oy = 0, _s0 = 1, _fw = 1, _fh = 1;
  bool saving = false;
  String err = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final fr = await codec.getNextFrame();
      final sz = Size(fr.image.width.toDouble(), fr.image.height.toDouble());
      fr.image.dispose();
      if (mounted) setState(() => isz = sz);
    } catch (e) {
      if (mounted) setState(() => err = 'No pude abrir la imagen');
    }
  }

  // tamaño base: la foto cubre justo todo el marco
  double get _base => isz == null ? 1 : math.max(_fw / isz!.width, _fh / isz!.height);

  void _clamp() {
    if (isz == null) return;
    final dw = isz!.width * _base * s, dh = isz!.height * _base * s;
    final mx = math.max(0.0, (dw - _fw) / 2), my = math.max(0.0, (dh - _fh) / 2);
    ox = ox.clamp(-mx, mx);
    oy = oy.clamp(-my, my);
  }

  void _setScale(double v) { s = v.clamp(1.0, 8.0); _clamp(); }

  void _reset() => setState(() { s = 1; ox = 0; oy = 0; });

  Future<void> _save() async {
    setState(() => saving = true);
    final b = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await b.toImage(pixelRatio: 3);
    final d = await img.toByteData(format: ui.ImageByteFormat.png);
    if (mounted) Navigator.pop(context, d!.buffer.asUint8List());
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Acomodar imagen'),
          actions: [Padding(padding: const EdgeInsets.only(right: 12), child: FilledButton(onPressed: (saving || isz == null) ? null : _save, child: const Text('Guardar')))],
        ),
        body: SafeArea(child: Column(children: [
          Expanded(child: Center(child: Padding(
            padding: const EdgeInsets.all(18),
            child: AspectRatio(
              aspectRatio: widget.ratio,
              child: LayoutBuilder(builder: (ctx, c) {
                _fw = c.maxWidth;
                _fh = c.maxHeight;
                if (err.isNotEmpty) return Center(child: Text(err));
                if (isz == null) return const Center(child: CircularProgressIndicator());
                _clamp();
                final dw = isz!.width * _base * s, dh = isz!.height * _base * s;
                return Listener(
                  onPointerSignal: (e) { if (e is PointerScrollEvent) setState(() => _setScale(s - e.scrollDelta.dy / 600)); },
                  child: GestureDetector(
                    onScaleStart: (_) => _s0 = s,
                    onScaleUpdate: (d) => setState(() {
                      s = (_s0 * d.scale).clamp(1.0, 8.0);
                      ox += d.focalPointDelta.dx;
                      oy += d.focalPointDelta.dy;
                      _clamp();
                    }),
                    child: Container(
                      decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), boxShadow: [BoxShadow(color: kAccent.withOpacity(.35), blurRadius: 24, offset: const Offset(0, 10))]),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: RepaintBoundary(
                          key: key,
                          child: SizedBox(
                            width: _fw, height: _fh,
                            child: Stack(clipBehavior: Clip.hardEdge, children: [
                              Positioned(
                                left: (_fw - dw) / 2 + ox,
                                top: (_fh - dh) / 2 + oy,
                                width: dw,
                                height: dh,
                                child: Image.file(File(widget.path), fit: BoxFit.fill, filterQuality: FilterQuality.high),
                              ),
                            ]),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
          ))),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(children: [
              Row(children: [
                const SizedBox(width: 60, child: Text('Zoom', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
                Expanded(child: Slider(value: s.clamp(1.0, 8.0), min: 1, max: 8, onChanged: (v) => setState(() => _setScale(v)))),
                TextButton(onPressed: _reset, child: const Text('Restablecer')),
              ]),
              const Text('Arrastra la imagen para elegir qué parte queda. Pellizca, usa el zoom o la rueda del mouse para acercar. El marco conserva su forma y la imagen nunca deja bordes vacíos.', textAlign: TextAlign.center, style: TextStyle(fontSize: 11)),
            ]),
          ),
        ])),
      );
}
