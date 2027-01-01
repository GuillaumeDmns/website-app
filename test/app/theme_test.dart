import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/app/theme.dart';
import 'package:website_app/features/bikes/bike_widgets.dart';

void main() {
  List<TextStyle?> styles(TextTheme theme) => [
        theme.displayLarge,
        theme.displayMedium,
        theme.displaySmall,
        theme.headlineLarge,
        theme.headlineMedium,
        theme.headlineSmall,
        theme.titleLarge,
        theme.titleMedium,
        theme.titleSmall,
        theme.bodyLarge,
        theme.bodyMedium,
        theme.bodySmall,
        theme.labelLarge,
        theme.labelMedium,
        theme.labelSmall,
      ];

  test('every text style of both themes is in Inter', () {
    for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
      for (final style in [...styles(theme.textTheme), ...styles(theme.primaryTextTheme)]) {
        expect(style?.fontFamily, 'Inter');
      }
    }
  });

  testWidgets("no text on screen is spaced wider than Inter is drawn: Material's own spacing is Roboto's", (tester) async {
    for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
      late TextTheme shown;
      // The styles as a page gets them: Material completes there what the theme leaves out
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Builder(builder: (context) {
          shown = Theme.of(context).textTheme;
          return const SizedBox();
        }),
      ));
      for (final style in [
        shown.headlineSmall,
        shown.titleLarge,
        shown.titleMedium,
        shown.titleSmall,
        shown.bodyLarge,
        shown.bodyMedium,
        shown.bodySmall,
        shown.labelLarge,
        shown.labelMedium,
        shown.labelSmall,
      ]) {
        expect(style?.letterSpacing, lessThanOrEqualTo(0), reason: style?.debugLabel);
      }
    }
  });

  test("a style given another weight is drawn with that weight's own file", () {
    double width(TextStyle style) {
      final painter = TextPainter(text: TextSpan(text: 'Marne-la-Vallée Chessy', style: style), textDirection: TextDirection.ltr)..layout();
      addTearDown(painter.dispose);
      return painter.width;
    }

    final theme = AppTheme.lightTheme.textTheme;
    double body(FontWeight weight) => width(theme.bodyMedium!.copyWith(fontWeight: weight));
    // Each file has its own widths: a bold made from the regular one, or a medium not seen, would have the regular's
    expect(body(FontWeight.w500), greaterThan(body(FontWeight.w400)));
    expect(body(FontWeight.w600), greaterThan(body(FontWeight.w500)));
    // Lighter within a title: the town beside an address (PlaceName)
    expect(width(theme.titleSmall!.copyWith(fontWeight: FontWeight.w400)), body(FontWeight.w400));
  });

  test('the green reads as small text on the page and on a card, and under white text, in both themes', () {
    double contrast(Color a, Color b) {
      final (light, dark) = a.computeLuminance() > b.computeLuminance() ? (a, b) : (b, a);
      return (light.computeLuminance() + 0.05) / (dark.computeLuminance() + 0.05);
    }

    for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
      final colors = theme.extension<AppColors>()!;
      for (final green in [theme.colorScheme.primary, colors.live]) {
        expect(contrast(green, theme.scaffoldBackgroundColor), greaterThanOrEqualTo(4.5), reason: '${theme.brightness} page');
        expect(contrast(green, colors.card), greaterThanOrEqualTo(4.5), reason: '${theme.brightness} card');
      }
    }
    // A filled green button (the light theme's white text on it)
    expect(contrast(Colors.white, AppTheme.lightTheme.colorScheme.primary), greaterThanOrEqualTo(4.5));
  });

  test("a control drawn by its outline alone shows its edge (3:1) on the page and on a card, in both themes", () {
    double contrast(Color a, Color b) {
      final (light, dark) = a.computeLuminance() > b.computeLuminance() ? (a, b) : (b, a);
      return (light.computeLuminance() + 0.05) / (dark.computeLuminance() + 0.05);
    }

    for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
      final colors = theme.extension<AppColors>()!;
      expect(contrast(colors.controlOutline, theme.scaffoldBackgroundColor), greaterThanOrEqualTo(3), reason: '${theme.brightness} page');
      expect(contrast(colors.controlOutline, colors.card), greaterThanOrEqualTo(3), reason: '${theme.brightness} card');
    }
  });

  test("a Vélib station's colors read on the page and on a card, in both themes, and under white text on the map", () {
    double contrast(Color a, Color b) {
      final (light, dark) = a.computeLuminance() > b.computeLuminance() ? (a, b) : (b, a);
      return (light.computeLuminance() + 0.05) / (dark.computeLuminance() + 0.05);
    }

    expect(contrast(Colors.white, velibColor), greaterThanOrEqualTo(4.5));
    for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
      final colors = theme.extension<AppColors>()!;
      for (final color in [colors.bike, colors.electricBike, colors.docks]) {
        expect(contrast(color, theme.scaffoldBackgroundColor), greaterThanOrEqualTo(4.5), reason: '$color ${theme.brightness} page');
        expect(contrast(color, colors.subtle), greaterThanOrEqualTo(4.5), reason: '$color ${theme.brightness} figure');
      }
    }
  });

  test('the sizes Material gives the styles the theme does not set are kept', () {
    final material = ThemeData(useMaterial3: true).textTheme;
    final theme = AppTheme.lightTheme.textTheme;
    expect(theme.displayLarge?.fontSize, material.displayLarge?.fontSize);
    expect(theme.labelSmall?.fontSize, material.labelSmall?.fontSize);
    expect(theme.titleLarge?.fontSize, 21);
  });

  test('chips, outlined buttons and segments are edged with the control outline, not the hairline', () {
    for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
      final edge = theme.extension<AppColors>()!.controlOutline;
      expect(theme.chipTheme.side?.color, edge);
      expect(theme.outlinedButtonTheme.style?.side?.resolve({})?.color, edge);
      expect(theme.segmentedButtonTheme.style?.side?.resolve({})?.color, edge);
    }
  });
}
