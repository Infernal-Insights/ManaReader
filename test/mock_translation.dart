import 'package:http/testing.dart';
import 'package:mana_reader/local_librarian.dart';

// Exercise Windows model requests on all runners with an in-memory client.
class MockTranslation extends LocalLibrarian {
  MockTranslation({required MockClient client, super.window})
    : super(client: client);

  @override
  bool get supportsTranslation => true;
}
