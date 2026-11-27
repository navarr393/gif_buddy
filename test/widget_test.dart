import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:gif_buddy/main.dart';

void main() {
  testWidgets('home screen has GIF and sticker buttons and no text field', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.byTooltip('Search GIFs'), findsOneWidget);
    expect(find.byTooltip('Search stickers'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('without a Giphy key, picking explains how to add one', (
    tester,
  ) async {
    // Tests run without --dart-define-from-file, so the key is empty here.
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search GIFs'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No Giphy API key'), findsOneWidget);
  });
}
