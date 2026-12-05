class ReceiptPayeeMatcher {
  static final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);
  static final _hasNumber = RegExp(r'\p{N}', unicode: true);
  static const _ignored = {
    'the',
    'of',
    'and',
    'inc',
    'llc',
    'ltd',
    'corp',
    'corporation',
    'company',
    'co',
  };

  static List<String> _words(String name) => [
    for (final match in _word.allMatches(name.toLowerCase())) match.group(0)!,
  ];

  /// Returns the strongest matches. Only a single result can safely select a
  /// saved payee. Keep numbering and branch names significant.
  static List<Map<String, dynamic>> candidates(
    String receiptName,
    Iterable<Map<String, dynamic>> payees,
  ) {
    final words = _words(receiptName);
    if (words.isEmpty) return const [];
    final name = words.join();
    final terms = words.where((word) => !_ignored.contains(word)).toList();
    final termSet = terms.toSet();
    final exact = <Map<String, dynamic>>[];
    final sameTerms = <Map<String, dynamic>>[];
    final addedWords = <Map<String, dynamic>>[];
    for (final payee in payees) {
      if (payee['active'] == false || payee['id']?.toString().isNotEmpty != true) {
        continue;
      }
      final candidate = _words(payee['name']?.toString() ?? '');
      if (candidate.join() == name) {
        exact.add(payee);
        continue;
      }
      final savedTerms = candidate
          .where((word) => !_ignored.contains(word))
          .toList();
      if (terms.isEmpty || savedTerms.isEmpty) continue;
      final savedSet = savedTerms.toSet();
      final receiptOnly = termSet.difference(savedSet);
      final savedOnly = savedSet.difference(termSet);
      if (receiptOnly.isEmpty && savedOnly.isEmpty) {
        sameTerms.add(payee);
        continue;
      }
      if (savedTerms.first != terms.first ||
          (receiptOnly.isNotEmpty && savedOnly.isNotEmpty)) {
        continue;
      }
      final shorter = receiptOnly.isEmpty ? terms : savedTerms;
      final extra = receiptOnly.isEmpty ? savedOnly : receiptOnly;
      if ((shorter.length > 1 || shorter.first.length >= 4) &&
          extra.length <= 2 &&
          !extra.any(_hasNumber.hasMatch)) {
        addedWords.add(payee);
      }
    }
    if (exact.isNotEmpty) return exact;
    if (sameTerms.isNotEmpty) return sameTerms;
    return addedWords;
  }
}
