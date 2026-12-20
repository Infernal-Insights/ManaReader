import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/review_labels.dart';

void main() {
  test(
    'retain series grouping and recover distinct volume and chapter names',
    () {
      expect(
        reviewFilename(
          'River v05 - The Long Way Home (Part II) [Publisher] {r2}.epub',
        ),
        (series: 'River', issue: 'Vol. 5 · The Long Way Home (Part II)'),
      );
      expect(reviewFilename('The North - Volume 2 - A Friend in Winter.epub'), (
        series: 'The North',
        issue: 'Vol. 2 · A Friend in Winter',
      ));
      expect(reviewFilename('[Team] Glass Garden Ch.2 - Flower Arc.cbz'), (
        series: 'Glass Garden',
        issue: 'Ch. 2 · Flower Arc',
      ));
      expect(reviewFilename("River v01 - ${'a' * 100}.cbz"), (
        series: 'River',
        issue: 'Vol. 1',
      ));
    },
  );

  test('keep both ends of ranges and distinguish a pair from a range', () {
    expect(reviewFilename('A Book Vol. 1-3 [English].zip'), (
      series: 'A Book',
      issue: 'Vol. 1–3',
    ));
    expect(reviewFilename('Storm v01 C001-004 (x3200) [Group].zip'), (
      series: 'Storm',
      issue: 'Vol. 1 · Ch. 1–4',
    ));
    expect(reviewFilename('Night Chapter 3.5–7 + Epilogue.cbz'), (
      series: 'Night',
      issue: 'Ch. 3.5–7 + Epilogue',
    ));
    expect(reviewFilename('A Story Vol. 12 & 15.cbz'), (
      series: 'A Story',
      issue: 'Vol. 12 & 15',
    ));
    expect(reviewFilename('Sky (Part II).zip'), (
      series: 'Sky',
      issue: 'Part II',
    ));
    expect(reviewFilename('Story： Part 4.cbz'), (
      series: 'Story',
      issue: 'Part 4',
    ));
    expect(reviewFilename('Blue Arc, Ep. 005.pdf'), (
      series: 'Blue Arc',
      issue: 'Ep. 5',
    ));
  });

  test('drop only supported release suffixes and keep meaningful numbers', () {
    for (final file in [
      'Mission_3_x3200_FAKKU.zip',
      'Mission 3 x3200 Updated FAKKU.cbz',
      '578923_[Team] Mission 3 [English] {books.example}.zip',
      '[Team] Mission 3 {North Scanlations}.zip',
    ]) {
      expect(reviewFilename(file), (
        series: 'Mission 3',
        issue: '',
      ), reason: file);
    }
    expect(reviewFilename('No Turning Back 86 [Team] (2023).zip'), (
      series: 'No Turning Back',
      issue: '#86',
    ));
  });

  test('the model can help with a scanner credit or lowercase words only', () {
    Labels run(String file, String text) =>
        checkedLocalTitle(file, reviewFilename(file), text);
    expect(
      run('[Team] River Walk {Lighthouse}.zip', 'River Walk').series,
      'River Walk',
    );
    expect(
      run('[Team] River Walk {Lighthouse}.zip', 'River').series,
      'River Walk {Lighthouse}',
    );
    expect(
      run('[Team] Story {Deluxe Edition}.zip', 'Story').series,
      'Story {Deluxe Edition}',
    );
    expect(run('Story {Moonrise}.zip', 'Story').series, 'Story {Moonrise}');
    expect(
      run('conversion_log.txt', 'Conversion Log').series,
      'conversion log',
    );
    expect(
      run('[Team] Library {Vol. 2}.zip', 'Library').series,
      'Library {Vol 2}',
    );
    expect(run('night_train.cbz', 'Night Train').series, 'Night Train');
    expect(run('Night Train.cbz', 'NIGHT TRAIN').series, 'Night Train');
    expect(run('DiGiTAL x RPG.zip', 'Digital X Rpg').series, 'DiGiTAL x RPG');
  });

  test('clean names, years and existing issue information stay intact', () {
    for (final file in [
      'Backstabbed in a Backwater Dungeon v05 [Publisher].epub',
      '[R2] C101 Summer Book.cbz',
      'Year 2024.pdf',
      '86 Eighty-Six v04.epub',
      'Fahrenheit 451 v03.cbz',
      'One Volume 4 - Digital.zip',
      'The Last Part.cbz',
      'Second Episode.cbz',
      'Night Train v02 c03.5.cbz',
      'Season 180 - SE01 (2023).cbz',
      '2020-10 - The Journey.zip',
      'Project x3200.cbz',
    ]) {
      expect(reviewFilename(file), identify(file), reason: file);
    }
  });
}
