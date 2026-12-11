import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:perfume_discovery/main.dart';
import 'package:perfume_discovery/admin_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('discovery shows demo catalog', (WidgetTester tester) async {
    await tester.pumpWidget(const Scently());
    expect(find.text('Find your\nkind of scent.'), findsOneWidget);
    await tester.drag(find.byType(ListView).first, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('English Pear & Freesia'), findsOneWidget);
  });

  testWidgets('language switch updates navigation and discovery', (
    tester,
  ) async {
    await tester.pumpWidget(const Scently());
    await tester.pumpAndSettle();
    await tester.tap(find.text('EN'));
    await tester.pumpAndSettle();
    expect(find.text('Explore'), findsOneWidget);
    expect(find.text('Perfumes'), findsOneWidget);
  });

  testWidgets('demo perfume has a second swipeable photo', (tester) async {
    await tester.pumpWidget(const Scently());
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English Pear & Freesia'));
    await tester.pumpAndSettle();
    expect(find.byType(PageView), findsOneWidget);
    final first = tester.widget<Image>(find.byType(Image).first);
    expect(
      (first.image as AssetImage).assetName,
      'assets/images/perfume-test-1.png',
    );
    await tester.drag(find.byType(PageView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    final second = tester.widgetList<Image>(find.byType(Image)).last;
    expect(
      (second.image as AssetImage).assetName,
      'assets/images/perfume-test-2.png',
    );
  });

  testWidgets('occasion filter updates the catalog', (tester) async {
    await tester.pumpWidget(const Scently());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('စစ်ထုတ်မယ်'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ညနေ/ပွဲ').last);
    await tester.tap(find.text('ရလဒ် ကြည့်မယ်'));
    await tester.pumpAndSettle();
    expect(find.text('2 မျိုး'), findsOneWidget);
    expect(find.text('English Pear & Freesia'), findsNothing);
  });

  testWidgets('quiz opens with editable first question', (tester) async {
    await tester.pumpWidget(const Scently());
    await tester.pumpAndSettle();
    await tester.tap(find.text('အနံ့ရွေး'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('မေးခွန်း စဖြေမယ်'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('မေးခွန်း စဖြေမယ်'));
    await tester.pumpAndSettle();
    expect(find.text(defaultQuestionsMm.first), findsOneWidget);
  });

  testWidgets('admin can add, edit and delete a category', (tester) async {
    List<String>? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: AdminPage(
          english: true,
          categories: const ['Floral', 'Woody'],
          questionsMm: defaultQuestionsMm,
          questionsEn: defaultQuestionsEn,
          onCategories: (value) => changed = value,
          onQuestions: (_, _) {},
          onReassign: (_, _) {},
        ),
      ),
    );
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Citrus');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(changed, contains('Citrus'));
    expect(find.text('Citrus'), findsOneWidget);
    await tester.tap(find.byTooltip('Edit').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Green');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(changed, contains('Green'));
    await tester.tap(find.byTooltip('Delete').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(changed, isNot(contains('Green')));
  });
}
