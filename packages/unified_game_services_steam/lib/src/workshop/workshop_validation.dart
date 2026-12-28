import 'workshop_models.dart';

/// Throws [ArgumentError] when [update] breaks a Steam limit, before any
/// call is made.
void validateWorkshopUpdate(WorkshopItemUpdate update) {
  final title = update.title;
  if (title != null && title.runes.length > WorkshopItemUpdate.maxTitleLength) {
    throw ArgumentError.value(
      title.runes.length,
      'title',
      'longer than ${WorkshopItemUpdate.maxTitleLength} characters',
    );
  }
  final description = update.description;
  if (description != null &&
      description.runes.length > WorkshopItemUpdate.maxDescriptionLength) {
    throw ArgumentError.value(
      description.runes.length,
      'description',
      'longer than ${WorkshopItemUpdate.maxDescriptionLength} characters',
    );
  }
  final metadata = update.metadata;
  if (metadata != null) {
    final size = _utf8Length(metadata);
    if (size > WorkshopItemUpdate.maxMetadataBytes) {
      throw ArgumentError.value(
        size,
        'metadata',
        'larger than ${WorkshopItemUpdate.maxMetadataBytes} bytes',
      );
    }
  }
  for (final tag in update.tags ?? const <String>[]) {
    if (tag.isEmpty || tag.contains(',')) {
      throw ArgumentError.value(tag, 'tags', 'empty or contains a comma');
    }
  }
}

int _utf8Length(String s) {
  var n = 0;
  for (final r in s.runes) {
    n += r < 0x80
        ? 1
        : r < 0x800
        ? 2
        : r < 0x10000
        ? 3
        : 4;
  }
  return n;
}
