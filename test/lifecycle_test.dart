// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polytope/l10n/l10n_extension.dart';
import 'package:polytope/settings.dart';
import 'package:polytope/widget.dart';
import 'package:polytope/xr_support.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('AppLifecycleState.paused pauses animator and resumes safely',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    PolyAppWidgetState.initSettings(Settings.instance);

    final xr = getXRSupport();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PolyAppWidget(xr),
      ),
    );
    await tester.pump();

    final state = tester.state<PolyAppWidgetState>(find.byType(PolyAppWidget));
    state.animator.play();
    expect(state.animator.isAnimating, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(state.animator.isAnimating, isFalse);

    final ticksBeforeResume = state.animator.ticks;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 50));
    // Animator resumed and ticked (may auto-pause if scene velocity is zero).
    expect(state.animator.ticks, greaterThan(ticksBeforeResume));

    state.animator.pause();
    await tester.pump();
  });
}
