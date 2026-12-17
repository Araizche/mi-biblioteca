import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'store.dart';

// Nombres de los motores de traducción que se pueden elegir
const kEngines = <String>['auto', 'gemini', 'deepl'];

String engineName(String e) {
  switch (e) {
    case 'gemini': return 'Solo Gemini';
    case 'deepl': return 'Solo DeepL';
    default: return 'Automático';
  }
}

String engineHelp(String e) {
  switch (e) {
    case 'gemini': return 'La mejor calidad y sigue tus reglas de traducción. Si se acaba la cuota, se detiene.';
    case 'deepl': return 'Traducción literal y rápida. No sigue tus reglas (honoríficos, rayas de diálogo).';
    default: return 'Gemini; si falla o se acaba la cuota, DeepL.';
  }
}

// Parte un texto largo en pedazos de máximo [max] caracteres, cortando donde termina una oración
List<String> splitText(String text, int max) {
  final t = text.trim();
  if (t.length <= max) return [t];
  final sentences = RegExp(r'[^.!?…]+[.!?…]+["”»’)\]]*\s*|[^.!?…]+$').allMatches(t).map((m) => m.group(0)!).toList();
  if (sentences.join().length != t.length) {
    // por si algo raro en la puntuación: se corta por tamaño
    return [for (var i = 0; i < t.length; i += max) t.substring(i, i + max > t.length ? t.length : i + max)];
  }
  final out = <String>[];
  var cur = '';
  for (var s in sentences) {
    while (s.length > max) {
      if (cur.isNotEmpty) { out.add(cur.trim()); cur = ''; }
      var cut = s.lastIndexOf(' ', max);
      if (cut < max * .5) cut = max;
      out.add(s.substring(0, cut).trim());
      s = s.substring(cut);
    }
    if (cur.length + s.length > max && cur.isNotEmpty) { out.add(cur.trim()); cur = ''; }
    cur += s;
  }
  if (cur.trim().isNotEmpty) out.add(cur.trim());
  return out.where((x) => x.isNotEmpty).toList();
}

// Servicio de LTEngine (traductor local). La dirección se cambia desde Extras, "Motor de traducción".
class TranslationService {
  static String get base {
    var u = store.ltUrl.trim();
    if (u.isEmpty) u = 'http://localhost:5050';
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
    while (u.endsWith('/')) { u = u.substring(0, u.length - 1); }
    return u;
  }

  static String get _noAnswer =>
      'No hay respuesta de LTEngine en $base. Revisa que esté encendido (ejecuta Iniciar_LTEngine.bat en la PC). '
      '${Platform.isAndroid ? 'En el celular la dirección debe ser la IP de tu PC (por ejemplo http://192.168.1.50:5050), no localhost, y la PC y el celular deben estar en la misma red Wi-Fi.' : 'Si usa otro puerto, cámbialo en Extras, "Motor de traducción".'}';

  static DateTime _upAt = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _upVal = false;

  // Chequeo rápido (3 s): ¿hay algo escuchando en esa dirección?
  static Future<bool> up() async {
    if (DateTime.now().difference(_upAt).inSeconds < 60) return _upVal;
    try {
      await http.get(Uri.parse(base)).timeout(const Duration(seconds: 3));
      _upVal = true;
    } catch (_) {
      _upVal = false;
    }
    _upAt = DateTime.now();
    return _upVal;
  }

  // Chequeo de salud completo: hace una traducción de prueba. null = todo bien; si no, el aviso para mostrar.
  static Future<String?> check() async {
    try {
      final r = await http
          .post(Uri.parse('$base/translate'), headers: {'content-type': 'application/json'}, body: jsonEncode({'q': 'Hello', 'source': 'en', 'target': 'es'}))
          .timeout(const Duration(seconds: 60));
      if (r.statusCode != 200) return 'LTEngine respondió con un error (código ${r.statusCode}) en $base.';
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      if (j is! Map || (j['translatedText'] ?? '').toString().trim().isEmpty) return 'LTEngine respondió, pero sin traducción. Revisa que el modelo esté cargado.';
      _upVal = true;
      _upAt = DateTime.now();
      return null;
    } on TimeoutException {
      return 'LTEngine tardó demasiado en responder en $base. Si acaba de encenderse, el modelo puede estar cargando: espera un momento y vuelve a probar.';
    } catch (_) {
      _upVal = false;
      _upAt = DateTime.now();
      return _noAnswer;
    }
  }

  static Future<String> translate(String text, {String source = 'auto'}) async {
    try {
      final r = await http
          .post(Uri.parse('$base/translate'), headers: {'content-type': 'application/json'}, body: jsonEncode({'q': text, 'source': source, 'target': 'es'}))
          .timeout(const Duration(minutes: 5));
      if (r.statusCode != 200) throw Exception('LTEngine respondió con un error (código ${r.statusCode})');
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      final t = (j is Map ? (j['translatedText'] ?? '') : '').toString().trim();
      if (t.isEmpty) throw Exception('LTEngine devolvió una traducción vacía');
      return t;
    } on TimeoutException {
      throw Exception('LTEngine tardó demasiado en traducir un bloque');
    } on SocketException {
      throw Exception(_noAnswer);
    } on http.ClientException {
      throw Exception(_noAnswer);
    }
  }
}

// Ollama (o cualquier servicio compatible con la API de OpenAI): modelo local que SÍ recibe tus instrucciones
class OllamaService {
  static String get base {
    var u = store.llmUrl.trim();
    if (u.isEmpty) u = 'http://localhost:11434/v1';
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
    while (u.endsWith('/')) { u = u.substring(0, u.length - 1); }
    return u;
  }

  static String get model => store.llmModel.trim().isEmpty ? 'gemma3:4b' : store.llmModel.trim();

  static String get _noAnswer =>
      'No hay respuesta de Ollama en $base. Revisa que Ollama esté abierto (debe verse su icono junto al reloj de Windows). '
      '${Platform.isAndroid ? 'En el celular la dirección debe ser la IP de tu PC (por ejemplo http://192.168.1.50:11434/v1), no localhost.' : 'Si cambiaste el puerto, ajústalo en Extras, "Motor de traducción".'}';

  static DateTime _upAt = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _upVal = false;

  // Chequeo rápido (3 s): ¿hay algo escuchando?
  static Future<bool> up() async {
    if (DateTime.now().difference(_upAt).inSeconds < 60) return _upVal;
    try {
      await http.get(Uri.parse(base)).timeout(const Duration(seconds: 3));
      _upVal = true;
    } catch (_) {
      _upVal = false;
    }
    _upAt = DateTime.now();
    return _upVal;
  }

  static DateTime _prioAt = DateTime.fromMillisecondsSinceEpoch(0);

  // Windows: baja la prioridad del procesador de Ollama para que la PC siga fluida (se repite porque Ollama reinicia su proceso)
  static void _lowerPriority() {
    if (!Platform.isWindows || !store.resLow) return;
    if (DateTime.now().difference(_prioAt).inSeconds < 45) return;
    final h = Uri.tryParse(base)?.host ?? '';
    if (h != 'localhost' && h != '127.0.0.1') return;
    _prioAt = DateTime.now();
    try {
      Process.run('powershell', ['-NoProfile', '-Command', r"Get-Process | Where-Object { $_.ProcessName -match 'ollama|llama' } | ForEach-Object { try { $_.PriorityClass = 'BelowNormal' } catch {} }"]).timeout(const Duration(seconds: 10)).catchError((_) => ProcessResult(0, 0, '', ''));
    } catch (_) {}
  }

  static bool get _limited => store.resThreads > 0 || store.resKeep != '5m';

  // Con límites activos se usa la interfaz propia de Ollama (/api/chat), que sí acepta hilos y tiempo de carga
  static Future<String?> _chatNative(String system, String user, Duration timeout) async {
    if (!base.endsWith('/v1')) return null;
    final root = base.substring(0, base.length - 3);
    final r = await http
        .post(Uri.parse('$root/api/chat'),
            headers: {'content-type': 'application/json', if (store.llmKey.trim().isNotEmpty) 'authorization': 'Bearer ${store.llmKey.trim()}'},
            body: jsonEncode({
              'model': model,
              'stream': false,
              'keep_alive': store.resKeep,
              'messages': [
                {'role': 'system', 'content': system},
                {'role': 'user', 'content': user},
              ],
              'options': {'temperature': 0.3, if (store.resThreads > 0) 'num_thread': store.resThreads},
            }))
        .timeout(timeout);
    if (r.statusCode == 404 && utf8.decode(r.bodyBytes).contains('not found')) throw Exception('Ollama no tiene el modelo "$model". Descárgalo con: ollama pull $model');
    if (r.statusCode != 200) return null; // no es Ollama o no entendió: se usa la vía normal
    try {
      final t = (jsonDecode(utf8.decode(r.bodyBytes))['message']['content'] ?? '').toString().replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
      return t.isEmpty ? null : t;
    } catch (_) {
      return null;
    }
  }

  // Una conversación: instrucciones del sistema + texto. Devuelve la respuesta del modelo.
  static Future<String> chat(String system, String user, {Duration timeout = const Duration(minutes: 10)}) async {
    _lowerPriority();
    try {
      if (_limited) {
        final n = await _chatNative(system, user, timeout);
        if (n != null) return n;
      }
      final r = await http
          .post(Uri.parse('$base/chat/completions'),
              headers: {'content-type': 'application/json', if (store.llmKey.trim().isNotEmpty) 'authorization': 'Bearer ${store.llmKey.trim()}'},
              body: jsonEncode({
                'model': model,
                'messages': [
                  {'role': 'system', 'content': system},
                  {'role': 'user', 'content': user},
                ],
                'temperature': 0.3,
                'stream': false,
              }))
          .timeout(timeout);
      if (r.statusCode == 404) throw Exception('Ollama no tiene el modelo "$model". Descárgalo con: ollama pull $model');
      if (r.statusCode != 200) throw Exception('Ollama respondió con un error (código ${r.statusCode})');
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      var t = '';
      try { t = (j['choices'][0]['message']['content'] ?? '').toString(); } catch (_) {}
      t = t.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim(); // algunos modelos "piensan" en voz alta
      if (t.isEmpty) throw Exception('Ollama devolvió una respuesta vacía');
      return t;
    } on TimeoutException {
      throw Exception('Ollama tardó demasiado en responder');
    } on SocketException {
      throw Exception(_noAnswer);
    } on http.ClientException {
      throw Exception(_noAnswer);
    }
  }

  // null = todo bien; si no, el aviso para mostrar
  static Future<String?> check() async {
    try {
      final t = await chat('Eres un traductor. Responde solo con la traducción al español.', 'Hello', timeout: const Duration(seconds: 120));
      if (t.isEmpty) return 'Ollama respondió, pero sin texto.';
      _upVal = true;
      _upAt = DateTime.now();
      return null;
    } catch (e) {
      _upVal = false;
      _upAt = DateTime.now();
      return e.toString().replaceFirst('Exception: ', '');
    }
  }
}

// Ventana para elegir con qué motor traducir
Future<void> showEngineDialog(BuildContext context) async {
  var sel = store.engine;
  await showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: const Text('Motor de traducción'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Elige con qué se traduce. Puedes cambiarlo cuando quieras; vale para las novelas, el lector y los PDF.', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            for (final e in kEngines)
              InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setS(() => sel = e),
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 3),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: sel == e ? const Color(0xFFFFC8DD).withOpacity(.55) : Colors.transparent,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(sel == e ? Icons.check_circle : Icons.circle_outlined, color: kAccent),
                    const SizedBox(width: 10),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(engineName(e), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                      Text(engineHelp(e), style: TextStyle(fontSize: 12, color: ink.withOpacity(.7))),
                    ])),
                  ]),
                ),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () { store.engine = sel; store.change(); Navigator.pop(ctx); }, child: const Text('Guardar')),
      ],
    )),
  );
}


// ---------- Uso de recursos del traductor local ----------
Future<void> showResourcesDialog(BuildContext context) async {
  var pause = store.resPause, threads = store.resThreads, slots = store.resSlots, keep = store.resKeep, low = store.resLow;
  final cores = Platform.numberOfProcessors.clamp(2, 64);
  const keeps = ['30s', '1m', '5m', '15m'];
  if (!keeps.contains(keep)) keep = '5m';
  void apply(int p, int t, int s, String k, bool l) { pause = p; threads = t; slots = s; keep = k; low = l; }
  String preset() {
    if (pause == 0 && threads == 0 && slots == 3 && keep == '5m' && !low) return 'Normal';
    if (pause == 3 && threads == (cores ~/ 2) && slots == 1 && keep == '1m' && low) return 'Suave';
    if (pause == 10 && threads == 2 && slots == 1 && keep == '30s' && low) return 'Mínimo';
    return 'Personalizado';
  }
  await showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) => AlertDialog(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent, titleTextStyle: serif(22), 
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: const Text('Uso de recursos'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Limita cuánto trabaja tu equipo al traducir con Ollama. La traducción tarda más, pero la PC queda libre para otras cosas. Vale solo para este dispositivo.', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 10),
            Wrap(spacing: 8, children: [
              for (final n in ['Normal', 'Suave', 'Mínimo'])
                ChoiceChip(
                  label: Text(n),
                  selected: preset() == n,
                  onSelected: (_) => setS(() {
                    if (n == 'Normal') apply(0, 0, 3, '5m', false);
                    if (n == 'Suave') apply(3, cores ~/ 2, 1, '1m', true);
                    if (n == 'Mínimo') apply(10, 2, 1, '30s', true);
                  }),
                ),
            ]),
            const SizedBox(height: 4),
            Text('Ahora: ${preset()}', style: TextStyle(fontSize: 11, color: ink.withOpacity(.65))),
            const Divider(height: 24),
            Text('Descanso entre bloques: ${pause == 0 ? 'sin descanso' : '$pause s'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            Slider(value: pause.toDouble(), min: 0, max: 30, divisions: 30, onChanged: (v) => setS(() => pause = v.round())),
            const Text('La tarjeta y el procesador descansan entre un bloque y otro: bajan el calor y el ruido del ventilador.', style: TextStyle(fontSize: 11)),
            const SizedBox(height: 12),
            Text('Hilos del procesador (Ollama): ${threads == 0 ? 'automático' : '$threads de $cores'}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            Slider(value: threads.toDouble(), min: 0, max: cores.toDouble(), divisions: cores, onChanged: (v) => setS(() => threads = v.round())),
            const SizedBox(height: 4),
            Text('Bloques a la vez por libro: $slots', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            Slider(value: slots.toDouble(), min: 1, max: 3, divisions: 2, onChanged: (v) => setS(() => slots = v.round())),
            const Text('Con Ollama siempre se usa 1, porque la tarjeta solo traduce de uno en uno.', style: TextStyle(fontSize: 11)),
            const SizedBox(height: 8),
            Row(children: [
              const Expanded(child: Text('Mantener el modelo cargado', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
              DropdownButton<String>(value: keep, items: [for (final k in keeps) DropdownMenuItem(value: k, child: Text(k))], onChanged: (v) => setS(() => keep = v ?? keep)),
            ]),
            const Text('Cuando no hay trabajo, Ollama suelta la memoria de la tarjeta después de este tiempo.', style: TextStyle(fontSize: 11)),
            if (Platform.isWindows) SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Prioridad baja de Ollama', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              subtitle: const Text('Windows le da el procesador a tus otros programas primero. Solo funciona con Ollama en esta misma PC.', style: TextStyle(fontSize: 11)),
              value: low,
              onChanged: (v) => setS(() => low = v),
            ),
            const SizedBox(height: 8),
            Text('No se puede poner un tope exacto de porcentaje a la tarjeta de video desde la app. Lo que más baja su uso es el descanso entre bloques.', style: TextStyle(fontSize: 11, color: ink.withOpacity(.65))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () {
          store.resPause = pause; store.resThreads = threads; store.resSlots = slots; store.resKeep = keep; store.resLow = low;
          store.change();
          Navigator.pop(ctx);
        }, child: const Text('Guardar')),
      ],
    )),
  );
}
