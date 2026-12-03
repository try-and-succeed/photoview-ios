/// The words of a filter the user typed, lower-cased, empty ones dropped.
///
/// "Haus  Kueche" becomes `['haus', 'kueche']`: every word is looked for on
/// its own (see [matchesAllWords]), so the order the user types them in and
/// the spaces between them do not matter.
List<String> filterWords(String filter) => [
  for (final word in filter.toLowerCase().split(RegExp(r'\s+')))
    if (word.isNotEmpty) word,
];

/// Whether every one of [words] occurs somewhere in [fields], each as a
/// substring of any field and ignoring case.
///
/// "Haus Kueche" finds "NebenKuechenkoch im Kellerhausflur": both words are
/// in there, in another order and inside other words. No words match
/// everything, so an empty filter shows all.
///
/// [words] must come from [filterWords], already lower-cased.
bool matchesAllWords(List<String> words, Iterable<String?> fields) {
  if (words.isEmpty) return true;
  final haystacks = [
    for (final field in fields)
      if (field != null && field.isNotEmpty) field.toLowerCase(),
  ];
  return words.every((word) => haystacks.any((h) => h.contains(word)));
}

/// The word of [words] most likely to narrow a search down: the longest, the
/// first of them on a tie. Null without words.
///
/// What a server that only knows one substring is asked for, before the
/// answer is narrowed to all the words here.
String? mostSelectiveWord(List<String> words) {
  String? best;
  for (final word in words) {
    if (best == null || word.length > best.length) best = word;
  }
  return best;
}
