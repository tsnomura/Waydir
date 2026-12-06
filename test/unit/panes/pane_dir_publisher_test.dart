import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/features/panes/pane_dir_publisher.dart';

void main() {
  late Directory root;
  late Directory first;
  late Directory second;

  setUp(() {
    root = Directory.systemTemp.createTempSync('pane_dir_publisher_test');
    first = Directory(p.join(root.path, 'first'))..createSync();
    second = Directory(p.join(root.path, 'second'))..createSync();
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('publishes the path as text and as a link that follows it', () {
    PaneDirPublisher.publish(root.path, 'link-a', first.path);

    expect(
      File(p.join(root.path, 'link-a.txt')).readAsStringSync(),
      first.path,
    );
    final link = Link(p.join(root.path, 'link-a'));
    expect(link.targetSync(), first.path);

    PaneDirPublisher.publish(root.path, 'link-a', second.path);

    expect(link.targetSync(), second.path);
    expect(Link(p.join(root.path, '.link-a.link')).existsSync(), isFalse);
  });

  test('keeps the last link for a path that is not a local directory', () {
    PaneDirPublisher.publish(root.path, 'link-b', first.path);
    PaneDirPublisher.publish(root.path, 'link-b', 'sftp://host/srv/data');

    expect(
      File(p.join(root.path, 'link-b.txt')).readAsStringSync(),
      'sftp://host/srv/data',
    );
    expect(Link(p.join(root.path, 'link-b')).targetSync(), first.path);
  });
}
