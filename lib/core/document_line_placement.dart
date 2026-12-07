typedef DocumentLinePlacement = ({String anchorId, bool before});

int documentLineInsertionIndex(
  List<Map<String, dynamic>> lines,
  DocumentLinePlacement? placement,
) {
  if (placement == null) return lines.length;
  final anchor = lines.indexWhere(
    (line) => line['id']?.toString() == placement.anchorId,
  );
  if (anchor == -1) {
    throw StateError('The selected invoice item is no longer available.');
  }
  return placement.before ? anchor : anchor + 1;
}
