import 'package:flutter_test/flutter_test.dart';
import 'package:sounds_mobile/main.dart';

void main() {
  testWidgets('Sounds app hiển thị thương hiệu và kênh', (tester) async {
    await tester.pumpWidget(const SoundsApp());
    expect(find.text('Sounds'), findsOneWidget);
    expect(find.text('Bắt đầu'), findsOneWidget);
    expect(find.text('Loa ngoài'), findsOneWidget);
    expect(find.text('Mic'), findsOneWidget);
    expect(find.text('Camera'), findsOneWidget);
  });
}
