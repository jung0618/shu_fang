import 'package:flutter_test/flutter_test.dart';
import 'package:shufang_flutter/services/revision_delta.dart';

void main() {
  test('compares an application to the original and the proposal', () {
    final direct = RevisionDelta.compare('甲', '乙', '乙');
    final edited = RevisionDelta.compare('甲', '乙', '丙');
    final reverted = RevisionDelta.compare('甲', '乙', '甲');
    final identical = RevisionDelta.compare('甲', '甲', '甲');

    expect((direct.edited, direct.unchanged), (false, false));
    expect((edited.edited, edited.unchanged), (true, false));
    expect((reverted.edited, reverted.unchanged), (true, true));
    expect((identical.edited, identical.unchanged), (false, true));
  });

  test(
    'counts Unicode graphemes including combining marks and joined emoji',
    () {
      final delta = RevisionDelta.compare('e\u0301', '甲👩🏽‍💻', '🇨🇳乙\r\n');

      expect(delta.originalLength, 1);
      expect(delta.proposedLength, 2);
      expect(delta.appliedLength, 3);
    },
  );

  test('counts Chinese and English punctuation relative to the original', () {
    final delta = RevisionDelta.compare('甲，乙。', '「甲」, [乙]?!', '甲乙+👩🏽‍💻');

    expect(delta.proposedPunctuationDelta, 5);
    expect(delta.appliedPunctuationDelta, -2);
    expect(RevisionDelta.compare('', '', '').appliedPunctuationDelta, 0);
  });
}
