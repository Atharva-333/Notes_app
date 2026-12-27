import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:notes_app/app/app.dart';
import 'package:notes_app/features/notes/data/realtime_service.dart';

void main() {
  testWidgets('App builds home screen', (WidgetTester tester) async {
    RealtimeService.instance.enabled = false;
    addTearDown(RealtimeService.instance.dispose);
    await tester.pumpWidget(
      const ProviderScope(
        child: App(),
      ),
    );
    await tester.pump();

    // Home screen scaffold with the Notes app bar renders regardless of
    // backend connectivity.
    expect(find.byType(Scaffold), findsWidgets);
    expect(find.text('Notes'), findsWidgets);
  });
}
