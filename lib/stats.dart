import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'store.dart';

const _pink = kPink;
const _deep = Color(0xFFE8A3BE);
const _lilac = Color(0xFFCDB4FF);
const _mint = Color(0xFF8FD3B0);
const _sky = Color(0xFF9ECBFF);
const _gray = Color(0xFFB8A9C9);

String _fmt(int s) {
  if (s < 60) return '$s s';
  final m = s ~/ 60;
  if (m < 60) return '$m min';
  final h = m ~/ 60, r = m % 60;
  return r == 0 ? '$h h' : '$h h $r min';
}

Color _statusColor(String s) => s == 'abandonado' ? _gray : s == 'por empezar' ? _sky : s == 'terminado' ? _mint : _pink;

// Anillo con porciones (se dibuja creciendo)
class _Donut extends CustomPainter {
  final List<double> values;
  final List<Color> colors;
  final double t;
  _Donut(this.values, this.colors, this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * .13;
    final rect = Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    final total = values.fold<double>(0, (a, b) => a + b);
    final base = Paint()..style = PaintingStyle.stroke..strokeWidth = stroke..color = kPinkLight;
    canvas.drawArc(rect, 0, math.pi * 2, false, base);
    if (total <= 0) return;
    final gap = values.where((v) => v > 0).length > 1 ? .05 : 0.0;
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      if (values[i] <= 0) continue;
      final sweep = (values[i] / total) * math.pi * 2 * t;
      final p = Paint()..style = PaintingStyle.stroke..strokeWidth = stroke..strokeCap = StrokeCap.round..color = colors[i];
      final s = math.max(0.0, sweep - gap);
      if (s > 0) canvas.drawArc(rect, start + gap / 2, s, false, p);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _Donut o) => o.t != t || o.values != values;
}

class StatsScreen extends StatelessWidget {
  const StatsScreen({super.key});

  Widget _card(String title, Widget child, {EdgeInsets? pad}) => Container(
        margin: const EdgeInsets.only(top: 16),
        padding: pad ?? const EdgeInsets.fromLTRB(18, 16, 18, 18),
        decoration: BoxDecoration(color: Colors.white.withOpacity(.88), borderRadius: BorderRadius.circular(26), boxShadow: [BoxShadow(color: _pink.withOpacity(.14), blurRadius: 18, offset: const Offset(0, 8))]),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 11, letterSpacing: 3, fontWeight: FontWeight.w700, color: ink.withOpacity(.55))),
          const SizedBox(height: 14),
          child,
        ]),
      );

  Widget _dot(Color c, String label, int n) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Container(width: 12, height: 12, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
          Text('$n', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 18)),
        ]),
      );

  Widget _heroPill(String v, String l) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(color: Colors.white.withOpacity(.55), borderRadius: BorderRadius.circular(18)),
          child: Column(children: [
            Text(v, style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 20, color: ink)),
            const SizedBox(height: 2),
            Text(l, textAlign: TextAlign.center, style: TextStyle(fontSize: 10.5, color: ink.withOpacity(.75))),
          ]),
        ),
      );

  Widget _hbar(String label, String value, double frac, Color c) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        height: 40,
        child: LayoutBuilder(builder: (ctx, cs) => Stack(children: [
          Container(decoration: BoxDecoration(color: const Color(0xFFFFF1F7), borderRadius: BorderRadius.circular(14))),
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: frac.clamp(0.02, 1.0)),
            duration: const Duration(milliseconds: 700),
            curve: Curves.easeOutCubic,
            builder: (_, t, __) => Container(width: cs.maxWidth * t, decoration: BoxDecoration(color: c.withOpacity(.55), borderRadius: BorderRadius.circular(14))),
          ),
          Positioned.fill(child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(children: [
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 15))),
              Text(value, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
            ]),
          )),
        ])),
      );

  @override
  Widget build(BuildContext context) {
    final books = store.books;
    final started = books.where((b) => b.pct > 0).toList();
    final finished = started.where((b) => b.pct >= .99).length;
    final reading = started.length - finished;
    final notStarted = books.length - started.length;
    var chRead = 0, chKnown = 0;
    for (final b in started) {
      final done = b.pct >= .99;
      final total = b.chTotal;
      chRead += (done && total > 0) ? total : b.ch + 1;
      if (total > 0) chKnown += total;
    }
    var hl = 0, nt = 0, mk = 0;
    for (final b in books) {
      hl += b.notes.where((n) => n.marked).length;
      nt += b.notes.where((n) => n.note.trim().isNotEmpty).length;
      mk += b.marks.length;
    }

    final allLog = store.allLog, allBook = store.allBook; // lectura de todos tus dispositivos
    final now = DateTime.now();
    final today0 = DateTime(now.year, now.month, now.day);
    int dayOf(DateTime d) => allLog[Store.dayKey(d)] ?? 0;
    int day(int back) => dayOf(today0.subtract(Duration(days: back)));
    final total = allLog.values.fold<int>(0, (a, b) => a + b);
    final today = day(0);
    var week = 0;
    for (var i = 0; i < 7; i++) { week += day(i); }
    var streak = 0;
    var k = day(0) > 0 ? 0 : 1;
    while (k < 400 && day(k) > 0) { streak++; k++; }
    final bars = [for (var i = 6; i >= 0; i--) (today0.subtract(Duration(days: i)), day(i))];
    final maxBar = bars.map((e) => e.$2).fold<int>(0, (a, b) => a > b ? a : b);

    // calendario de 12 semanas (lunes a domingo)
    const weeks = 12;
    final firstMonday = today0.subtract(Duration(days: (today0.weekday - 1) + 7 * (weeks - 1)));
    var maxDay = 0;
    for (var w = 0; w < weeks; w++) { for (var d = 0; d < 7; d++) { final v = dayOf(firstMonday.add(Duration(days: w * 7 + d))); if (v > maxDay) maxDay = v; } }
    Color heat(int v) {
      if (v <= 0 || maxDay == 0) return const Color(0xFFFFEAF2);
      final r = v / maxDay;
      return r > .75 ? _deep : r > .5 ? _pink : r > .25 ? const Color(0xFFF8B4CF) : const Color(0xFFFFD3E3);
    }

    final top = allBook.entries.where((e) => e.value > 0).toList()..sort((a, b) => b.value.compareTo(a.value));
    String titleOf(String sid) {
      final i = books.indexWhere((b) => b.sid == sid);
      return i < 0 ? 'Libro que ya no está' : books[i].title;
    }

    final h = store.hist;
    final rated = h.where((e) => e.rating > 0).toList();
    final avgRating = rated.isEmpty ? 0.0 : rated.fold<double>(0, (a, e) => a + e.rating) / rated.length;
    final hRead = h.fold<int>(0, (a, e) => a + e.read);
    final byStatus = {for (final s in kHistStatus) s: h.where((e) => e.status == s).length};
    final genres = <String, int>{};
    for (final e in h) { for (final g in e.genres) { genres[g] = (genres[g] ?? 0) + 1; } }
    final topGenres = genres.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final hist10 = List<int>.filled(10, 0);
    for (final e in rated) { hist10[((e.rating * 2).round() - 1).clamp(0, 9)]++; }
    final maxHist = hist10.fold<int>(0, (a, b) => a > b ? a : b);

    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(title: const Text('Resumen y estadísticas')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 40), children: [
              // ---- Portada del resumen ----
              Container(
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(30),
                  gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFFFFC8DD), Color(0xFFCDB4FF)]),
                  boxShadow: [BoxShadow(color: _lilac.withOpacity(.45), blurRadius: 24, offset: const Offset(0, 12))],
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('TU LECTURA', style: TextStyle(fontSize: 11, letterSpacing: 3, fontWeight: FontWeight.w700, color: ink.withOpacity(.6))),
                  const SizedBox(height: 6),
                  Text(total == 0 ? 'Empezando' : _fmt(total), style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 46, height: 1.05, color: ink)),
                  Text(total == 0 ? 'Tu tiempo de lectura aparecerá aquí' : 'de lectura registrada', style: TextStyle(fontSize: 13, color: ink.withOpacity(.75))),
                  const SizedBox(height: 16),
                  Row(children: [
                    _heroPill('$streak ${streak == 1 ? 'día' : 'días'}', 'racha seguida'),
                    const SizedBox(width: 8),
                    _heroPill(_fmt(today), 'hoy'),
                    const SizedBox(width: 8),
                    _heroPill(_fmt(week), 'esta semana'),
                  ]),
                ]),
              ),

              // ---- Biblioteca (anillo) ----
              _card('TU BIBLIOTECA', Row(children: [
                SizedBox(
                  width: 150,
                  height: 150,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 900),
                    curve: Curves.easeOutCubic,
                    builder: (_, t, __) => Stack(alignment: Alignment.center, children: [
                      CustomPaint(size: const Size(150, 150), painter: _Donut([finished.toDouble(), reading.toDouble(), notStarted.toDouble()], const [_mint, _pink, _lilac], t)),
                      Column(mainAxisSize: MainAxisSize.min, children: [
                        Text('${books.length}', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 34, height: 1)),
                        Text('libros', style: TextStyle(fontSize: 12, color: ink.withOpacity(.7))),
                      ]),
                    ]),
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(child: Column(children: [
                  _dot(_mint, 'Terminados', finished),
                  _dot(_pink, 'En curso', reading),
                  _dot(_lilac, 'Sin empezar', notStarted),
                ])),
              ])),

              // ---- Capítulos ----
              _card('CAPÍTULOS LEÍDOS', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('$chRead', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 44, height: 1)),
                  const SizedBox(width: 8),
                  Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(chKnown > 0 ? 'de $chKnown capítulos de tus libros empezados' : 'capítulos en tus libros empezados', style: TextStyle(fontSize: 12, color: ink.withOpacity(.7)))),
                ]),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: chKnown > 0 ? (chRead / chKnown).clamp(0.0, 1.0) : 0.0),
                    duration: const Duration(milliseconds: 800),
                    curve: Curves.easeOutCubic,
                    builder: (_, v, __) => LinearProgressIndicator(value: v, minHeight: 12, backgroundColor: kPinkLight, color: _pink),
                  ),
                ),
              ])),

              // ---- Últimos 7 días ----
              _card('ÚLTIMOS 7 DÍAS', SizedBox(
                height: 150,
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  for (final e in bars)
                    Expanded(
                      child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                        Text(e.$2 == 0 ? '' : _fmt(e.$2), style: const TextStyle(fontSize: 9)),
                        const SizedBox(height: 3),
                        TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: maxBar == 0 ? 6 : (6 + 90 * e.$2 / maxBar)),
                          duration: const Duration(milliseconds: 700),
                          curve: Curves.easeOutCubic,
                          builder: (_, hh, __) => Container(
                            height: hh,
                            margin: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: e.$2 == 0 ? const [Color(0xFFFFEAF2), Color(0xFFFFEAF2)] : (e.$1 == today0 ? const [_deep, _pink] : const [Color(0xFFF8B4CF), _pink])),
                            ),
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(const ['L', 'M', 'M', 'J', 'V', 'S', 'D'][e.$1.weekday - 1], style: TextStyle(fontSize: 11, fontWeight: e.$1 == today0 ? FontWeight.w800 : FontWeight.w500)),
                      ]),
                    ),
                ]),
              )),

              // ---- Calendario ----
              _card('CALENDARIO DE LECTURA', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                LayoutBuilder(builder: (ctx, cs) {
                  final cell = ((cs.maxWidth - 22) / weeks) - 4;
                  return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Column(children: [
                      for (final d in const ['L', 'M', 'M', 'J', 'V', 'S', 'D'])
                        Container(width: 18, height: cell + 4, alignment: Alignment.centerLeft, child: Text(d, style: TextStyle(fontSize: 9, color: ink.withOpacity(.55)))),
                    ]),
                    for (var w = 0; w < weeks; w++)
                      Column(children: [
                        for (var d = 0; d < 7; d++)
                          Builder(builder: (_) {
                            final date = firstMonday.add(Duration(days: w * 7 + d));
                            final future = date.isAfter(today0);
                            return Container(
                              width: cell,
                              height: cell,
                              margin: const EdgeInsets.all(2),
                              decoration: BoxDecoration(color: future ? Colors.transparent : heat(dayOf(date)), borderRadius: BorderRadius.circular(5)),
                            );
                          }),
                      ]),
                  ]);
                }),
                const SizedBox(height: 10),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  Text('menos ', style: TextStyle(fontSize: 10, color: ink.withOpacity(.6))),
                  for (final c in const [Color(0xFFFFEAF2), Color(0xFFFFD3E3), Color(0xFFF8B4CF), _pink, _deep])
                    Container(width: 12, height: 12, margin: const EdgeInsets.symmetric(horizontal: 2), decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(4))),
                  Text(' más', style: TextStyle(fontSize: 10, color: ink.withOpacity(.6))),
                ]),
                const SizedBox(height: 6),
                Text('El tiempo se cuenta desde que instalaste esta versión, solo en este dispositivo y solo mientras lees (si dejas la lectura quieta un rato, deja de contar).', style: TextStyle(fontSize: 10.5, color: ink.withOpacity(.6))),
              ])),

              if (top.isNotEmpty)
                _card('LO QUE MÁS HAS LEÍDO', Column(children: [
                  for (final e in top.take(4)) _hbar(titleOf(e.key), _fmt(e.value), e.value / top.first.value, _pink),
                ])),

              // ---- Subrayados, notas, marcadores ----
              _card('SUBRAYADOS Y NOTAS', Row(children: [
                for (final e in [(hl, 'subrayados', _pink), (nt, 'notas', _lilac), (mk, 'marcadores', _sky)])
                  Expanded(
                    child: Column(children: [
                      Container(
                        width: 78,
                        height: 78,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: e.$3.withOpacity(.35), shape: BoxShape.circle, border: Border.all(color: e.$3, width: 3)),
                        child: Text('${e.$1}', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 26)),
                      ),
                      const SizedBox(height: 8),
                      Text(e.$2, style: const TextStyle(fontSize: 12)),
                    ]),
                  ),
              ])),

              // ---- Historial ----
              _card('HISTORIAL DE LECTURA', h.isEmpty
                  ? const Text('Aún no hay entradas en tu historial.', style: TextStyle(fontSize: 12))
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${h.length}', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 36, height: 1)),
                          Text('novelas registradas', style: TextStyle(fontSize: 12, color: ink.withOpacity(.7))),
                        ])),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('$hRead', style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 36, height: 1)),
                          Text('capítulos leídos', style: TextStyle(fontSize: 12, color: ink.withOpacity(.7))),
                        ])),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(rated.isEmpty ? '-' : avgRating.toStringAsFixed(1).replaceAll('.0', ''), style: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 36, height: 1, color: _deep)),
                          Text('puntuación promedio', style: TextStyle(fontSize: 12, color: ink.withOpacity(.7))),
                        ])),
                      ]),
                      const SizedBox(height: 18),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox(height: 16, child: Row(children: [
                          for (final s in kHistStatus)
                            if ((byStatus[s] ?? 0) > 0) Expanded(flex: byStatus[s]!, child: Container(color: _statusColor(s))),
                        ])),
                      ),
                      const SizedBox(height: 10),
                      Wrap(spacing: 14, runSpacing: 4, children: [
                        for (final s in kHistStatus)
                          Row(mainAxisSize: MainAxisSize.min, children: [
                            Container(width: 10, height: 10, decoration: BoxDecoration(color: _statusColor(s), shape: BoxShape.circle)),
                            const SizedBox(width: 6),
                            Text('$s ${byStatus[s]}', style: const TextStyle(fontSize: 12)),
                          ]),
                      ]),
                      if (rated.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        Text('Cómo las has puntuado', style: TextStyle(fontSize: 12, color: ink.withOpacity(.7))),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 90,
                          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                            for (var i = 0; i < 10; i++)
                              Expanded(
                                child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                                  if (hist10[i] > 0) Text('${hist10[i]}', style: const TextStyle(fontSize: 9)),
                                  const SizedBox(height: 2),
                                  TweenAnimationBuilder<double>(
                                    tween: Tween(begin: 0, end: maxHist == 0 ? 4 : (4 + 56 * hist10[i] / maxHist)),
                                    duration: const Duration(milliseconds: 700),
                                    curve: Curves.easeOutCubic,
                                    builder: (_, hh, __) => Container(height: hh, margin: const EdgeInsets.symmetric(horizontal: 2), decoration: BoxDecoration(color: hist10[i] == 0 ? const Color(0xFFFFEAF2) : _pink, borderRadius: BorderRadius.circular(6))),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(i.isOdd ? '${(i + 1) ~/ 2}' : '', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                                ]),
                              ),
                          ]),
                        ),
                        Center(child: Text('estrellas', style: TextStyle(fontSize: 10, color: ink.withOpacity(.55)))),
                      ],
                      if (topGenres.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        Text('Tus géneros', style: TextStyle(fontSize: 12, color: ink.withOpacity(.7))),
                        const SizedBox(height: 8),
                        for (final g in topGenres.take(6)) _hbar(g.key, '${g.value}', g.value / topGenres.first.value, _lilac),
                      ],
                    ])),
            ]),
          ),
        ),
      ),
    );
  }
}
