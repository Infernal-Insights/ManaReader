import 'dart:convert';

import 'package:xml/xml.dart';

import 'catalog.dart' show identify;
import 'mana_format.dart';
import 'tablet_optimizer.dart';

/// Supplies metadata for a new archive. Source ComicInfo.xml is preserved by
/// the optimizer. A synthesized copy helps other CBZ readers display labels.
Map<String, List<int>> tabletExportEntries(
  TabletBook source,
  List<TabletPage> pages, {
  required bool includeManifest,
  String? series,
  String? issue,
}) {
  final original = source.manifest;
  final comicInfo = source.comicInfo;
  final xmlText = comicInfo == null
      ? null
      : utf8.decode(comicInfo, allowMalformed: true);
  final guessed = identify(source.filename, xmlText);
  final bookSeries =
      _label(series) ??
      _label(original?.series) ??
      (xmlText == null ? _label(original?.title) : null) ??
      _label(guessed.series) ??
      'Comic';
  final bookIssue = _label(issue) ?? _label(original?.issue) ?? guessed.issue;
  final title = _label(series) != null || _label(issue) != null
      ? _title(bookSeries, bookIssue)
      : _label(original?.title) ?? _title(bookSeries, bookIssue);
  final rtl = original?.rtl ?? _comicInfoRtl(xmlText);
  final entries = <String, List<int>>{};
  if (comicInfo == null) {
    final number = RegExp(
      r'^(?:#|Vol\. |Ch\. )?(\d+(?:\.\d+)?)$',
    ).firstMatch(bookIssue)?[1];
    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8"');
    builder.element(
      'ComicInfo',
      nest: () {
        builder.element('Title', nest: title);
        builder.element('Series', nest: bookSeries);
        if (number != null) builder.element('Number', nest: number);
        if (rtl) builder.element('Manga', nest: 'YesAndRightToLeft');
        builder.element('PageCount', nest: pages.length.toString());
        if (source.coverIndex case final index?) {
          builder.element(
            'Pages',
            nest: () {
              builder.element(
                'Page',
                attributes: {'Image': index.toString(), 'Type': 'FrontCover'},
              );
            },
          );
        }
      },
    );
    entries['ComicInfo.xml'] = utf8.encode(
      builder.buildDocument().toXmlString(),
    );
  }
  if (!includeManifest) return entries;

  final order = <Map<String, Object>>[];
  final previous = {
    for (final page in original?.pages ?? <ManaPage>[]) page.path: page,
  };
  final ids = previous.values.map((p) => p.id).whereType<String>().toSet();
  for (final (index, page) in pages.indexed) {
    final from = previous[page.originalName];
    final number = index + 1;
    var id = from?.id ?? 'page-$number';
    if (from?.id == null) {
      while (!ids.add(id)) {
        id = '_$id';
      }
    }
    order.add({
      'href': manaHref(page.name),
      'type': page.mime,
      'id': id,
      if (page.width > 0) 'width': page.width,
      if (page.height > 0) 'height': page.height,
      if (source.coverIndex == index) 'rel': 'cover',
      if (from?.placement case final placement?)
        'properties': {'page': placement},
    });
  }
  entries[manaMarker] = utf8.encode('1\n');
  entries[manaManifestName] = utf8.encode(
    jsonEncode({
      '@context': manaContext,
      'metadata': {
        'conformsTo': [divinaProfile, manaProfile],
        'identifier': source.editionId,
        'title': _label(title) ?? 'Comic',
        'belongsTo': {
          'series': {'name': bookSeries},
        },
        'numberOfPages': pages.length,
        'readingProgression': rtl ? 'rtl' : 'ltr',
        if (original?.scrolled == true) 'layout': 'scrolled',
        if (bookIssue.isNotEmpty) manaIssueProperty: bookIssue,
      },
      'readingOrder': order,
      if (source.separateCover case final cover?)
        'resources': [
          {
            'rel': 'cover',
            'href': manaHref(cover),
            'type': manaMediaType(cover),
          },
        ],
    }),
  );
  return entries;
}

String _title(String series, String issue) =>
    issue.isEmpty ? series : '$series $issue';

String? _label(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  final text = value.trim();
  return text.length <= 512 ? text : String.fromCharCodes(text.runes.take(256));
}

bool _comicInfoRtl(String? xml) {
  if (xml == null) return false;
  try {
    return XmlDocument.parse(
          xml,
        ).rootElement.getElement('Manga')?.innerText.trim() ==
        'YesAndRightToLeft';
  } on XmlException {
    return false;
  }
}
