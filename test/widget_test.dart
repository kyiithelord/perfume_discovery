import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:perfume_discovery/main.dart';
import 'package:perfume_discovery/admin_page.dart';
import 'package:perfume_discovery/sample_requests.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> pumpAt(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const Scently());
  await tester.pumpAndSettle();
}

const mobile = Size(390, 844);
const desktop = Size(1440, 900);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('mobile discovery follows the Airbnb phone layout', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, mobile);
    // Sticky pill search at the top, no logo and no hero headline.
    expect(find.text('Start your search'), findsOneWidget);
    expect(find.text('Find your\nkind of scent.'), findsNothing);
    expect(find.text('Perfumes'), findsNothing);
    // "Destinations for you" style rail, then listing cards.
    expect(find.text('Scent families for you'), findsOneWidget);
    await tester.ensureVisible(find.text('English Pear & Freesia'));
    await tester.pumpAndSettle();
    expect(find.text('English Pear & Freesia'), findsWidgets);
  });

  testWidgets('desktop discovery has the Airbnb header, no bottom bar', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, desktop);
    expect(find.text('scently'), findsOneWidget);
    // Big three-part search pill (no tune button; the only sparkle icon
    // left on desktop is the Musk category icon, not a header button).
    expect(find.text('Search fragrances'), findsOneWidget);
    expect(find.byIcon(Icons.auto_awesome_outlined), findsOneWidget);
    expect(find.byIcon(Icons.tune_rounded), findsNothing);
    // Bottom navigation is phone-only.
    expect(find.text('Explore'), findsNothing);
    expect(find.text('English Pear & Freesia'), findsWidgets);

    // Scrolling morphs the header into Airbnb's compact pill...
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Any scent'), findsOneWidget);
    expect(find.text('Search fragrances'), findsNothing);

    // ...and scrolling back to the top morphs the big pill back in,
    // with no overflow errors at any intermediate frame.
    await tester.drag(find.byType(ListView).first, const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Search fragrances'), findsOneWidget);
    expect(find.text('Any scent'), findsNothing);
  });

  testWidgets('profile pill opens the user account menu', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, desktop);
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    expect(find.text('Guest user'), findsOneWidget);
    expect(find.text('Saved scents'), findsOneWidget);
    await tester.tap(find.text('Saved scents'));
    await tester.pumpAndSettle();
    expect(find.text('Saved scents'), findsWidgets);
  });

  testWidgets('demo perfume has a second swipeable photo', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, mobile);
    await tester.ensureVisible(find.text('English Pear & Freesia'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English Pear & Freesia').first);
    await tester.pumpAndSettle();
    expect(find.byType(PageView), findsOneWidget);
    final first = tester.widget<Image>(find.byType(Image).first);
    expect(
      (first.image as AssetImage).assetName,
      'assets/images/perfume-test-1.png',
    );
    await tester.drag(find.byType(PageView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is AssetImage &&
            (w.image as AssetImage).assetName ==
                'assets/images/perfume-test-2.png',
      ),
      findsOneWidget,
    );
  });

  testWidgets('occasion filter updates the catalog', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, mobile);
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Evening / event').last);
    await tester.pumpAndSettle();
    // Live preview count on the apply button.
    await tester.tap(find.text('Show 2 results'));
    await tester.pumpAndSettle();
    expect(find.text('Search results · 2'), findsOneWidget);
    expect(find.text('English Pear & Freesia'), findsNothing);
    expect(find.text('Santal 33'), findsOneWidget);
  });

  testWidgets('desktop detail opens in the split listing layout', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, desktop);
    await tester.tap(find.text('Philosykos').first);
    await tester.pumpAndSettle();
    // Airbnb web listing: header pill, photo grid (no carousel PageView
    // on desktop), reserve-style card, sections on the left.
    expect(find.byType(PageView), findsNothing);
    expect(find.text('About this scent'), findsOneWidget);
    expect(find.text('Show all photos'), findsOneWidget);
    // "More scents nearby" small cards sit at the bottom of the left
    // column; scroll there, then choosing one switches in place.
    await tester.drag(find.byType(ListView).first, const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('More scents nearby'), findsOneWidget);
    await tester.ensureVisible(find.text('Santal 33'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Santal 33').first);
    await tester.pumpAndSettle();
    expect(find.text('About this scent'), findsOneWidget);
    // Airbnb-style header on the detail page: compact search pill +
    // account pill, and the account menu navigates back to Saved.
    expect(find.byTooltip('Account'), findsOneWidget);
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    expect(find.text('Guest user'), findsOneWidget);
    await tester.tap(find.text('Saved scents'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing saved yet'), findsOneWidget);
  });

  testWidgets('desktop filtered results use the split layout', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, desktop);
    // Category icon for Floral in the desktop header.
    await tester.tap(find.byIcon(Icons.local_florist_outlined));
    await tester.pumpAndSettle();
    expect(find.text('2 scents in Floral'), findsOneWidget);
    // Filters pill is back in the results sub-header, Airbnb-style.
    expect(find.byIcon(Icons.tune_rounded), findsOneWidget);
  });

  testWidgets('quiz opens with editable first question', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, mobile);
    await tester.tap(find.text('Quiz'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Start the quiz'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start the quiz'));
    await tester.pumpAndSettle();
    expect(find.text(defaultQuestionsEn.first), findsOneWidget);
  });

  testWidgets('account rows are visible without API and explain setup', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, desktop);
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();
    // Rows are discoverable even before login / without a server.
    expect(find.text('My sample requests'), findsOneWidget);
    expect(find.text('Log in / Sign up'), findsOneWidget);
    expect(find.text('Shop dashboard'), findsOneWidget);
    await tester.tap(find.text('Shop dashboard'));
    await tester.pumpAndSettle();
    expect(find.text('Server not connected'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Shop dashboard'), findsOneWidget);
  });

  testWidgets('shop sign-in offers key and account registration modes', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: ShopDashboardPage()));
    await tester.pumpAndSettle();
    expect(find.text('Access key'), findsOneWidget);
    await tester.tap(find.text('Shop account'));
    await tester.pumpAndSettle();
    expect(find.text('New shop? Create a shop account'), findsOneWidget);
    await tester.tap(find.text('New shop? Create a shop account'));
    await tester.pumpAndSettle();
    expect(find.text('Shop name'), findsOneWidget);
    expect(find.text('Create shop account'), findsOneWidget);
  });

  testWidgets('shop product page has a photo upload field', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: ShopProductPage(sessionKey: 'a' * 64)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Photos'), findsOneWidget);
    expect(find.text('Upload photo'), findsOneWidget);
    expect(find.text('Create product'), findsOneWidget);
  });

  testWidgets('tablet detail uses the app layout without overflow', (
    WidgetTester tester,
  ) async {
    await pumpAt(tester, const Size(820, 1180));
    expect(find.text('Search fragrances'), findsOneWidget);
    await tester.tap(find.text('Philosykos').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(PageView), findsOneWidget);
    expect(find.text('Save scent'), findsOneWidget);
  });

  testWidgets('admin can add, edit and delete a category', (
    WidgetTester tester,
  ) async {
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
    await tester.pumpAndSettle();
    expect(find.byTooltip('Add'), findsOneWidget);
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
    expect(find.text('Green'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(changed, isNot(contains('Green')));
  });
}
