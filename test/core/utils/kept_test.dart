import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/utils/kept.dart';

void main() {
  test('worked out again only when what it comes from changes', () {
    final kept = Kept<int>();
    var made = 0;
    int of(List<Object?> from) => kept.of(from, () => ++made);
    final stops = {'IDFM:70001'};

    expect(of([stops, 'Nation', null]), 1);
    expect(of([stops, ['Na', 'tion'].join(), null]), 1);
    expect(of([stops, 'Châtelet', null]), 2);
    expect(of([stops, 'Châtelet', 0]), 3);
    // A set made again is another one: going through it would cost what is saved
    expect(of([{'IDFM:70001'}, 'Châtelet', 0]), 4);
  });
}
