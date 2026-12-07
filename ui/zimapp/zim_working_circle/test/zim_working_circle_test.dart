import 'package:flutter_test/flutter_test.dart';
import 'package:zim_working_circle/zim_working_circle.dart';

void main() {
  test('package:zim_working_circle resolves and exports the work-moments API',
      () {
    // Guards the package rename: the app imports this entry point through
    // `package:zim_working_circle/zim_working_circle.dart`, so a broken
    // pubspec name or export list fails here instead of at app build time.
    expect(WApis, isA<Type>());
  });
}
