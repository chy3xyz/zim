import 'package:flutter_test/flutter_test.dart';
import 'package:zim_organization/zim_organization.dart';

void main() {
  test('package:zim_organization resolves and exports the organization API',
      () {
    // Guards the package rename: the app imports this entry point through
    // `package:zim_organization/zim_organization.dart`, so a broken pubspec
    // name or export list fails here instead of at app build time.
    expect(OApis, isA<Type>());
  });
}
