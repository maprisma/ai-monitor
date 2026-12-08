import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/desktop_look.dart';

void main() {
  Map<String, dynamic> look({String accent = '#3584e4', double radius = 8}) => {
        'desktop': 'kde',
        'colors': {'background': '#1e1e1e', 'accent': accent},
        'fonts': ['Inter', 11],
        'radius': radius,
      };

  test('a freshly read but equal look counts as the same (no rebuild)', () {
    expect(sameDesktopLook(look(), look()), isTrue);
    expect(sameDesktopLook(const <String, dynamic>{}, <String, dynamic>{}), isTrue);
  });

  test('any change in the look counts', () {
    expect(sameDesktopLook(look(), look(accent: '#ff0000')), isFalse);
    expect(sameDesktopLook(look(), look(radius: 12)), isFalse);
    expect(sameDesktopLook(look(), {...look(), 'extra': true}), isFalse);
    expect(sameDesktopLook(look(), {...look(), 'fonts': ['Inter', 12]}), isFalse);
    expect(sameDesktopLook(const <String, dynamic>{}, look()), isFalse);
    expect(sameDesktopLook({'a': null}, {'b': null}), isFalse);
  });
}
