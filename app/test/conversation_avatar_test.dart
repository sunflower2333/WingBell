import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wingbell/conversation_avatar.dart';

void main() {
  testWidgets('Avatar widget switches between a thumbnail and safe fallbacks', (
    tester,
  ) async {
    Future<void> show(String avatar) => tester.pumpWidget(
      MaterialApp(
        home: Center(child: ConversationAvatar('Build', avatar: avatar)),
      ),
    );
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    await show('png:$png');
    expect(tester.widget<Image>(find.byType(Image)).image, isA<MemoryImage>());
    await show('owl');
    expect(find.text('🦉'), findsOneWidget);
    final oversized = base64Decode(png)..[18] = 1;
    for (final invalid in [
      'png:${base64Encode(oversized)}',
      'png:?',
      'https://invalid.example',
      'initial',
    ]) {
      await show(invalid);
      expect(find.byType(Image), findsNothing);
      expect(find.text('B'), findsOneWidget);
    }
  });
}
