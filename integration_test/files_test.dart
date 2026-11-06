import 'dart:io';

import 'package:btox/attachments/attachments.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('an attachment opens', (tester) async {
    final path = newAttachmentPath(await attachmentsDirectory(), 'hello.txt');
    await File(path).writeAsString('Hello');
    expect(await openAttachment(path, 'hello.txt'), isTrue);
  });
}
