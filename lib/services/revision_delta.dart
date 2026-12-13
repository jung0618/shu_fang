import 'package:flutter/widgets.dart';

/// Aggregate changes between an original passage, a proposal and its application.
final class RevisionDelta {
  const RevisionDelta._({
    required this.edited,
    required this.unchanged,
    required this.originalLength,
    required this.proposedLength,
    required this.appliedLength,
    required this.proposedPunctuationDelta,
    required this.appliedPunctuationDelta,
  });

  factory RevisionDelta.compare(
    String original,
    String proposed,
    String applied,
  ) {
    final originalPunctuation = _punctuation.allMatches(original).length;
    return RevisionDelta._(
      edited: applied != proposed,
      unchanged: applied == original,
      originalLength: original.characters.length,
      proposedLength: proposed.characters.length,
      appliedLength: applied.characters.length,
      proposedPunctuationDelta:
          _punctuation.allMatches(proposed).length - originalPunctuation,
      appliedPunctuationDelta:
          _punctuation.allMatches(applied).length - originalPunctuation,
    );
  }

  static final _punctuation = RegExp(
    r'''[,.!?;:'"()\[\]{}<>-]|[，。！？；：、‘’“”（）［］【】｛｝《》〈〉「」『』〔〕…—–·．～]''',
  );

  final bool edited;
  final bool unchanged;
  final int originalLength;
  final int proposedLength;
  final int appliedLength;
  final int proposedPunctuationDelta;
  final int appliedPunctuationDelta;
}
