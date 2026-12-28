// A whole chat as plain text, to copy or save: what was asked, each step the model took, its reasoning and its answer.

String _when(Object? t) {
  if (t is! num) return '';
  final d = DateTime.fromMillisecondsSinceEpoch((t * 1000).round());
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

/// Everything in [chat] as Markdown. [computer] is the name of the computer that holds it.
String chatAsText(Map<String, dynamic> chat, {String computer = ''}) {
  final out = StringBuffer();
  final title = '${chat['title'] ?? ''}'.trim();
  out.writeln('# ${title.isEmpty ? 'Local Chat' : title}');
  out.writeln();
  out.writeln([
    if (computer.isNotEmpty) 'Computer: $computer',
    if ('${chat['model'] ?? ''}'.isNotEmpty) 'Model: ${chat['model']}',
    if (chat['ctx'] is num) 'Memory: ${(chat['ctx'] as num) ~/ 1024}K',
    if (chat['used'] is num) 'Used: ${chat['used']} tokens',
  ].join(' · '));
  for (final raw in chat['shown'] as List? ?? const []) {
    final i = (raw as Map).cast<String, dynamic>();
    final role = '${i['role']}';
    final notes = [for (final n in i['notes'] as List? ?? const []) '$n'];
    final when = _when(i['time']);
    out.writeln();
    if (role == 'user') {
      out.writeln('## You${when.isEmpty ? '' : ' ($when)'}');
      out.writeln();
      for (final f in i['files'] as List? ?? const []) {
        final m = f as Map;
        out.writeln('[Attached: ${m['name']} (${m['kind']})]');
      }
      if ('${i['text'] ?? ''}'.isNotEmpty) out.writeln('${i['text']}');
      for (final n in notes) {
        out.writeln('[Note: $n]');
      }
      continue;
    }
    final what = role == 'compact' ? 'Summary that replaced the chat' : 'Answer';
    out.writeln('## $what: ${[
      if ('${i['model'] ?? ''}'.isNotEmpty) '${i['model']}',
      if (i['seconds'] is num) '${i['seconds']} s',
      if (when.isNotEmpty) when,
      if (i['stopped'] == true) 'stopped early',
    ].join(', ')}');
    if (notes.isNotEmpty) {
      out.writeln();
      out.writeln('Steps and notes:');
      for (final n in notes) {
        out.writeln('- $n');
      }
    }
    final thinking = '${i['thinking'] ?? ''}'.trim();
    if (thinking.isNotEmpty) {
      out.writeln();
      out.writeln('Reasoning:');
      out.writeln(thinking.split('\n').map((l) => '> $l').join('\n'));
    }
    out.writeln();
    out.writeln('${i['text'] ?? ''}'.trim().isEmpty ? '(no answer text)' : '${i['text']}'.trim());
    if ('${i['error'] ?? ''}'.isNotEmpty) out.writeln('\n[Error: ${i['error']}]');
  }
  return out.toString();
}

/// A file name for a saved chat.
String chatFileName(Map<String, dynamic> chat) {
  final t = '${chat['title'] ?? ''}'.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim().replaceAll(RegExp(r'\s+'), ' ');
  return '${t.isEmpty ? 'Local Chat' : (t.length > 50 ? t.substring(0, 50).trim() : t)}.md';
}
