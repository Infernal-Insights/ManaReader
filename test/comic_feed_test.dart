import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/comic_feed.dart';

void main() {
  final source = Uri.parse('https://comics.example/updates/rss.xml');
  ComicFeed read(String xml) => parseComicFeed(xml, source);
  ComicFeed rss(String items) => read(
    '<rss version="2.0"><channel><title>One &amp; Two</title>$items</channel></rss>',
  );

  test('RSS uses embedded pages in order and keeps the first hover note', () {
    final feed = rss('''
      <item><guid isPermaLink="false">page-7</guid>
        <title>  Seven  </title><link>/strip/7</link>
        <description><![CDATA[
          <img src="beacon.gif" width="1" height="1">
          <img src="photo.jpg" class="avatar">
          <img src="//cdn.example/p1.jpg" title="A &amp; B" alt="Seven">
          <img src="https://cdn.example/p1.jpg#same">
          <img src="loading.gif" data-src="../p2.png?quality=high">
        ]]></description>
      </item>
      <item><guid>page-7</guid><link>/duplicate</link></item>
      <item><link>/news/8</link><description>Visit our site</description></item>
    ''');
    expect(feed.title, 'One & Two');
    expect(feed.entries.map((e) => e.id), [
      'page-7',
      'https://comics.example/news/8',
    ]);
    final strip = feed.entries.first;
    expect(strip.title, 'Seven');
    expect(strip.link.toString(), 'https://comics.example/strip/7');
    expect(strip.note, 'A & B');
    expect(strip.images.map((url) => url.toString()), [
      'https://cdn.example/p1.jpg',
      'https://comics.example/p2.png?quality=high',
    ]);
    expect(feed.entries.last.images, isEmpty);
    expect(feed.entries.last.enclosure, isNull);
  });

  test(
    'Explicit media beats inline art, ignores thumbnails and resolves namespaced RSS',
    () {
      final feed = rss('''
      <item xmlns:media="http://search.yahoo.com/mrss/">
        <media:thumbnail url="tiny.jpg"/>
        <media:group><media:content url="comic.webp"/></media:group>
        <enclosure url="more" type="image/png"/>
        <description>&lt;img src="preview.png"&gt;</description>
      </item>
      <item xmlns:content="http://purl.org/rss/1.0/modules/content/">
        <description>&lt;img src="preview.png"&gt;</description>
        <content:encoded>&lt;img src="page.png" alt="Title"&gt;</content:encoded>
      </item>
      <item><guid>https://comics.example/episode</guid>
        <enclosure url="episode.CBZ?edition=1" type="application/octet-stream"/>
        <description>&lt;img src="cover.png"&gt;</description>
      </item>
    ''');
      expect(feed.entries.first.images.map((i) => i.path), [
        '/updates/comic.webp',
        '/updates/more',
      ]);
      expect(feed.entries[1].images.single.path, '/updates/page.png');
      expect(feed.entries[1].note, 'Title');
      expect(feed.entries.last.enclosure?.query, 'edition=1');
      expect(feed.entries.last.link?.path, '/episode');
      expect(feed.entries.last.images, isEmpty);
    },
  );

  test(
    'Atom honors alternate links, enclosures, xml:base and inline XHTML',
    () {
      final feed = read('''
      <feed xmlns="http://www.w3.org/2005/Atom" xml:base="/archive/">
        <title>Comics</title>
        <entry xml:base="2025/">
          <id>tag:comics.example,2025:book</id>
          <link rel="self" href="self.xml"/>
          <link rel="alternate" href="chapter/"/>
          <link rel="enclosure" href="edition.pdf"/>
        </entry>
        <entry>
          <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">
            <img src="strip.png"/>
          </div></content>
        </entry>
        <entry><content type="html">&lt;img src="page.gif"&gt;</content></entry>
      </feed>
    ''');
      expect(feed.entries.first.id, 'tag:comics.example,2025:book');
      expect(feed.entries.first.link?.path, '/archive/2025/chapter/');
      expect(feed.entries.first.enclosure?.path, '/archive/2025/edition.pdf');
      expect(feed.entries[1].images.single.path, '/archive/strip.png');
      expect(feed.entries.last.images.single.path, '/archive/page.gif');
    },
  );

  test('Posts without GUIDs get stable identities across refreshes', () {
    const first = '<item><enclosure url="one.zip"/></item>';
    const second = '<item><enclosure url="two.zip"/></item>';
    final entries = rss(first + second + first).entries;
    expect(entries, hasLength(2));
    expect(entries.first.id, rss(second + first).entries.last.id);
    expect(entries.first.id, isNot(entries.last.id));
  });

  test('Unsupported or nonpublic media never become downloadable', () {
    final post = rss('''
      <item><link>/post</link>
        <enclosure url="https://127.0.0.1/archive.zip"/>
        <enclosure url="/broken-%FF.cbz"/>
        <enclosure url="/installer.exe"/>
        <description><![CDATA[
          <img src="file:///C:/a.png"><img src="data:image/png,abc">
          <img src="http://comics.example/insecure.jpg">
          <img src="https://user:pass@cdn.example/a.jpg">
          <img src="https://[::1]/a.jpg"><img src="//10.2.3.4/hello.png">
        ]]></description>
      </item>
      <item><link>javascript:alert(1)</link></item>''').entries.single;
    expect(post.link?.path, '/post');
    expect(post.images, isEmpty);
    expect(post.enclosure, isNull);
    for (final host in [
      'localhost',
      'home.local',
      'printer',
      '127.1',
      '0x7f000001',
      '100.64.0.1',
      '172.16.0.1',
      '192.168.0.1',
      '169.254.169.254',
      '[::ffff:127.0.0.1]',
      '[fc00::1]',
      '[fe80::1]',
      '[ff02::1]',
    ]) {
      expect(
        isPublicFeedUri(Uri.parse('https://$host/rss')),
        isFalse,
        reason: host,
      );
    }
    expect(isPublicFeedAddress(InternetAddress('8.8.8.8')), isTrue);
    expect(
      isPublicFeedAddress(InternetAddress('2606:4700:4700::1111')),
      isTrue,
    );
    expect(isPublicFeedUri(source), isTrue);
  });

  test('Caps the post list without creating incomplete comics', () {
    final items = List.generate(202, (i) => '<item><link>/$i</link></item>');
    expect(rss(items.join()).entries, hasLength(200));
    final pages = List.generate(101, (i) => '<enclosure url="$i.png"/>');
    expect(() => rss('<item>${pages.join()}</item>'), throwsFormatException);
  });

  test('Rejects malformed, deeply nested, oversized or DTD-bearing feeds', () {
    for (final xml in [
      '<html/>',
      '<rss><channel></rss>',
      '<!DOCTYPE rss><rss><channel/></rss>',
      '<rss><channel>${'<x>' * 64}${'</x>' * 64}</channel></rss>',
      ' ' * ((2 << 20) + 1),
    ]) {
      expect(() => read(xml), throwsFormatException);
    }
    expect(
      () => parseComicFeed('<feed/>', Uri.parse('http://example.org')),
      throwsFormatException,
    );
  });
}
