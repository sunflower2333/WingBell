import 'package:flutter_test/flutter_test.dart';
import 'package:wingbell/main.dart';
import 'package:wingbell/inbox.dart';
import 'package:wingbell/push.dart';

void main() {
  testWidgets('A new installation offers both pairing methods', (tester) async {
    await tester.pumpWidget(const WingBell());
    expect(find.text('WingBell'), findsOneWidget);
    expect(find.text('扫描配对二维码'), findsOneWidget);
    expect(find.text('一次性配对码'), findsOneWidget);
  });
  test('Reject non-HTTPS origins, user info, paths and queries', () {
    expect(serverUri('https://push.example.com/').host, 'push.example.com');
    for (final v in [
      'http://example.org',
      'https://foo@bar',
      'https://example.org/mcp',
      'https://x?t=1',
    ]) {
      expect(() => serverUri(v), throwsFormatException);
    }
  });
  test('Map sub-brands and leave other devices eligible for FCM', () {
    expect(vendor('Redmi'), 'xiaomi');
    expect(vendor('OnePlus'), 'oppo');
    expect(vendor('iQOO'), 'vivo');
    expect(vendor('Honor'), 'honor');
    expect(vendor('HUAWEI'), 'huawei');
    expect(vendor('Google'), '');
  });
}
