import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'services.dart';
import 'store.dart';
import 'sync.dart';

// Mantiene la app trabajando con la pantalla apagada o minimizada (Android: servicio con aviso en la barra)
class Background {
  static const _ch = MethodChannel('mi_biblioteca/bg');
  bool _on = false;
  Timer? _t;

  bool get hasWork => bookTr.busy || importer.conv.isNotEmpty || syncSvc.sending.isNotEmpty || syncSvc.downloading.isNotEmpty || store.pending.isNotEmpty;

  String get text {
    if (bookTr.current != null) {
      final b = store.books.where((x) => x.id == bookTr.current).firstOrNull;
      final pct = ((bookTr.progress[bookTr.current] ?? 0) * 100).round();
      return 'Traduciendo "${b?.title ?? ''}" $pct%${bookTr.queue.isEmpty ? '' : ' (+${bookTr.queue.length} en cola)'}';
    }
    if (syncSvc.downloading.isNotEmpty) return 'Recibiendo un libro...';
    if (syncSvc.sending.isNotEmpty) return 'Enviando un libro...';
    return 'Esperando un libro de otro dispositivo';
  }

  // Los avisos de la app (Android 13+) necesitan permiso: se pide una vez
  void start() {
    if (!Platform.isAndroid) return;
    _ch.invokeMethod('ask').catchError((_) => null);
    _t = Timer.periodic(const Duration(seconds: 5), (_) => _check());
  }

  void stopAll() { _t?.cancel(); }

  Future<void> _check() async {
    final work = store.bgKeep && hasWork;
    try {
      if (work && !_on) {
        _on = true;
        await _ch.invokeMethod('start', {'text': text});
      } else if (work && _on) {
        await _ch.invokeMethod('update', {'text': text});
      } else if (!work && _on) {
        _on = false;
        await _ch.invokeMethod('stop');
      }
    } catch (_) {}
  }
}

final bg = Background();
