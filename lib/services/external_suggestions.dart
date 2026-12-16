import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'chapter_save_queue.dart';

typedef ExternalSuggestion = ({String before, String after, String reason});

String suggestionsPath(ChapterAddress a) {
  final id = sha256.convert(utf8.encode('${a.book}\u0000${a.chapter}'));
  return '${a.root}/.shufang/suggestions/$id.json';
}

String anchorStatus(String text, String before) {
  final first = text.indexOf(before);
  if (first < 0) return '原句已变化或未找到';
  if (text.indexOf(before, first + 1) >= 0) return '原句重复，请核对位置';
  return '原句唯一匹配';
}

List<ExternalSuggestion> parseSuggestions(String body, ChapterAddress a) {
  const invalid = FormatException('建议文件格式或章节不符');
  final data = jsonDecode(body);
  if (data is! Map ||
      data['version'] != 1 ||
      data['book'] != a.book ||
      data['chapter'] != a.chapter) {
    throw invalid;
  }
  final items = data['items'];
  if (items is! List || items.length > 100) throw invalid;
  String field(dynamic value) {
    if (value is! String || value.trim().isEmpty || value.length > 8192) {
      throw invalid;
    }
    return value;
  }

  return [
    for (final item in items)
      if (item is Map)
        (
          before: field(item['before']),
          after: field(item['after']),
          reason: field(item['reason']),
        )
      else
        throw invalid,
  ];
}

Future<List<ExternalSuggestion>> readSuggestions(ChapterAddress a) async {
  final file = File(suggestionsPath(a));
  for (final folder in [file.parent.parent, file.parent]) {
    final type = await FileSystemEntity.type(folder.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return [];
    if (type != FileSystemEntityType.directory) throw const FormatException();
  }
  final type = await FileSystemEntity.type(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return [];
  if (type != FileSystemEntityType.file) throw const FormatException();
  const limit = 1024 * 1024;
  final bytes =
      await file.openRead(0, limit + 1).expand((chunk) => chunk).toList();
  if (bytes.length > limit) throw const FormatException();
  return parseSuggestions(utf8.decode(bytes), a);
}
