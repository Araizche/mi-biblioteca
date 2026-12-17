import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:android_intent_plus/android_intent.dart';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'store.dart';

// Exporta las notas de una novela:
//  - Windows: un archivo de Word (.docx) con cada nota como un punto de lista
//  - Samsung (Android): se manda a Samsung Notes; si no está instalada, se abre el menú de compartir

String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
// Conserva los saltos de línea y los renglones en blanco de la nota
String _keep(String s) => s.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n').map((l) => l.trimRight()).join('\n').trim();
String _one(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

// Notas con texto propio (no solo subrayados), en el orden del libro
List<Note> notesOf(Book b) {
  final l = b.notes.where((n) => n.note.trim().isNotEmpty || n.text.trim().isNotEmpty).toList();
  l.sort((a, c) => a.ch != c.ch ? a.ch.compareTo(c.ch) : a.p != c.p ? a.p.compareTo(c.p) : a.start.compareTo(c.start));
  return l;
}

Uint8List _docx(Book b, List<Note> ns, bool withText) {
  final body = StringBuffer();
  for (final n in ns) {
    body.write('<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr><w:spacing w:after="100"/></w:pPr>');
    final nt = _keep(n.note), q = _one(n.text);
    if (nt.isNotEmpty) body.write('<w:r>${nt.split('\n').map((l) => '<w:t xml:space="preserve">${_esc(l)}</w:t>').join('<w:br/>')}</w:r>');
    if (q.isNotEmpty) body.write('<w:r><w:rPr><w:i/><w:color w:val="7A5F6F"/></w:rPr><w:t xml:space="preserve">${nt.isNotEmpty ? '  —  ' : ''}«${_esc(q)}»</w:t></w:r>');
    body.write('</w:p>');
  }
  const ns0 = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"';
  final files = <String, String>{
    '[Content_Types].xml': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/></Types>',
    '_rels/.rels': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
    'word/_rels/document.xml.rels': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>',
    'word/numbering.xml': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:numbering $ns0>'
        '<w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/><w:lvlJc w:val="left"/>'
        '<w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:hint="default"/></w:rPr></w:lvl></w:abstractNum>'
        '<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>',
    'word/document.xml': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document $ns0><w:body>$body<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>',
  };
  final a = Archive();
  files.forEach((name, xml) {
    final bytes = utf8.encode(xml);
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder().encode(a)!);
}

String _plain(Book b, List<Note> ns, bool withText) {
  final sb = StringBuffer();
  for (final n in ns) {
    final nt = _keep(n.note), q = _one(n.text);
    sb.write('• ${[if (nt.isNotEmpty) nt, if (q.isNotEmpty) '«$q»'].join(nt.contains('\n') ? '\n' : '  —  ')}');
    sb.write('\n');
  }
  return sb.toString().trimRight();
}

Future<void> exportBookNotes(BuildContext context, Book pick) async {
  void msg(String t) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t))); }
  final ns = notesOf(pick);
  if (ns.isEmpty) { msg('Esta novela todavía no tiene notas ni subrayados'); return; }
  const withText = false;
  try {
    if (Platform.isAndroid) {
      final text = _plain(pick, ns, withText);
      try {
        // directo a Samsung Notes
        await AndroidIntent(
          action: 'action_send',
          package: 'com.samsung.android.app.notes',
          type: 'text/plain',
          arguments: {'android.intent.extra.TEXT': text},
        ).launch();
      } catch (_) {
        // si no está Samsung Notes, se abre el menú de compartir
        await Share.share(text);
        msg('No encontré Samsung Notes; elige una app para guardar las notas');
      }
    } else if (Platform.isIOS) {
      // en iPhone se abre el menú de compartir: elige Notas (o la app que prefieras)
      await Share.share(_plain(pick, ns, withText));
    } else {
      final bytes = _docx(pick, ns, withText);
      final safe = pick.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').trim();
      var path = await FilePicker.platform.saveFile(dialogTitle: 'Guardar notas', fileName: '$safe - notas.docx', type: FileType.custom, allowedExtensions: ['docx']);
      if (path == null) return;
      if (!path.toLowerCase().endsWith('.docx')) path = '$path.docx';
      await File(path).writeAsBytes(bytes);
      msg('Notas guardadas en un archivo de Word');
    }
  } catch (e) {
    msg('No pude exportar las notas: ${e.toString().replaceFirst('Exception: ', '')}');
  }
}
