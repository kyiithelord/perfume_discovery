import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'admin_page.dart';

const forest = Color(0xff263b32),
    paper = Color(0xfffffdfb),
    sage = Color(0xfff4eee9),
    coral = Color(0xffff385c),
    ink = Color(0xff252525),
    muted = Color(0xff717171);
bool englishMode = false;
String loc(String my, String en) => englishMode ? en : my;
String occasionLabel(String value, bool english) {
  if (!english) return value;
  return switch (value) {
    'နေ့စဉ်' => 'Everyday',
    'ရုံး/ကျောင်း' => 'Work / school',
    'ညနေ/ပွဲ' => 'Evening / event',
    _ => value,
  };
}

void main() => runApp(const Scently());

class Offer {
  final String shop, size, contact, channel, confirmed;
  final int price;
  final bool available, published;
  Offer(Map j)
    : shop = j['shop'] ?? '',
      size = j['size'] ?? '',
      price = j['price'] ?? 0,
      contact = j['contact'] ?? '',
      channel = j['channel'] ?? '',
      confirmed = j['confirmed'] ?? '',
      available = j['available'] == true,
      published = j['published'] != false;
}

class Perfume {
  final String id, brand, name, occasion, description;
  String family;
  final String descriptionEn;
  final List<String> notes;
  final List<Offer> offers;
  final List<String> images;
  final Color color;
  Perfume(Map j)
    : id = j['id'] ?? '',
      brand = j['brand'] ?? '',
      name = j['name'] ?? '',
      family = j['family'] ?? '',
      occasion = j['occasion'] ?? '',
      description = j['description'] ?? '',
      descriptionEn = j['descriptionEn'] ?? j['description'] ?? '',
      notes = List<String>.from(j['notes'] ?? []),
      offers = (j['offers'] as List? ?? []).map((x) => Offer(x)).toList(),
      images = List<String>.from(j['images'] ?? []),
      color = Color(int.parse(j['color'] ?? 'ffe9e4da', radix: 16));
  List<Offer> get visible => offers.where((o) => o.published).toList();
  bool affordable(int amount) =>
      visible.any((o) => o.available && o.price <= amount);
}

final demo = [
  {
    'id': 'pear',
    'brand': 'JO MALONE LONDON',
    'name': 'English Pear & Freesia',
    'family': 'Floral',
    'occasion': 'နေ့စဉ်',
    'description': 'သစ်တော်သီးရဲ့ လတ်ဆတ်ချိုမြိန်မှုနဲ့ freesia ပန်းရနံ့ ပေါင်းစပ်ထားတဲ့ နူးညံ့သောအနံ့။',
    'descriptionEn':
        'Fresh pear and soft freesia make a gentle, clean everyday scent.',
    'notes': ['Pear', 'Freesia', 'Patchouli'],
    'color': 'ffe3e6d9',
    'images': [
      'assets/images/perfume-test-1.png',
      'assets/images/perfume-test-2.png',
    ],
  },
  {
    'id': 'fig',
    'brand': 'DIPTYQUE',
    'name': 'Philosykos',
    'family': 'Woody',
    'occasion': 'နေ့စဉ်',
    'description': 'သဖန်းပင်အရွက်၊ သစ်သားနဲ့ နို့နှစ်လို ချောမွေ့မှုပါဝင်တဲ့ အေးငြိမ်သောအနံ့။',
    'descriptionEn': 'Green fig leaves, warm wood and a smooth milky finish.',
    'notes': ['Fig', 'Green leaves', 'Wood'],
    'color': 'ffd9e1d4',
  },
  {
    'id': 'morning',
    'brand': 'MAISON MARGIELA',
    'name': 'Lazy Sunday Morning',
    'family': 'Musk',
    'occasion': 'ရုံး/ကျောင်း',
    'description': 'အဝတ်သန့်သန့်နဲ့ နံနက်ခင်းအလင်းရောင်ကို သတိရစေတဲ့ ပျော့ပျောင်းသော musk အနံ့။',
    'descriptionEn':
        'Soft musk with the feeling of clean sheets and morning light.',
    'notes': ['Lily', 'Iris', 'White musk'],
    'color': 'ffe9e4dd',
  },
  {
    'id': 'santal',
    'brand': 'LE LABO',
    'name': 'Santal 33',
    'family': 'Woody',
    'occasion': 'ညနေ/ပွဲ',
    'description': 'Sandalwood နဲ့ leather အရိပ်အမြွက်ပါဝင်တဲ့ ထင်ရှားပြီး တည်ငြိမ်သောအနံ့။',
    'descriptionEn':
        'A distinctive, calm blend of sandalwood and a hint of leather.',
    'notes': ['Sandalwood', 'Cardamom', 'Leather'],
    'color': 'ffe2d9ca',
  },
  {
    'id': 'chance',
    'brand': 'CHANEL',
    'name': 'Chance Eau Tendre',
    'family': 'Floral',
    'occasion': 'နေ့စဉ်',
    'description':
        'အသီးနဲ့ ပန်းရနံ့ကို ပေါ့ပါးစွာ ခံစားရပြီး နေ့စဉ်သုံးရလွယ်တဲ့အနံ့။',
    'descriptionEn':
        'A light fruity floral scent that is easy to wear every day.',
    'notes': ['Grapefruit', 'Jasmine', 'Musk'],
    'color': 'fff0dfdf',
  },
  {
    'id': 'afrique',
    'brand': 'BYREDO',
    'name': 'Bal d’Afrique',
    'family': 'Fresh',
    'occasion': 'ညနေ/ပွဲ',
    'description':
        'Citrus လတ်ဆတ်မှုနဲ့ ပူနွေးတဲ့ wood ရနံ့တို့ ချိန်ညှိထားသောအနံ့။',
    'descriptionEn': 'Fresh citrus balanced with warm woods.',
    'notes': ['Bergamot', 'Violet', 'Vetiver'],
    'color': 'ffeae3c8',
  },
].map((x) => Perfume(x)).toList();

class Scently extends StatefulWidget {
  const Scently({super.key});
  @override
  State<Scently> createState() => _ScentlyState();
}

class _ScentlyState extends State<Scently> {
  final navKey = GlobalKey<NavigatorState>();
  final searchController = TextEditingController();
  int tab = 0;
  bool english = false;
  List<String> categories = [...defaultCategories];
  List<String> questionsMm = [...defaultQuestionsMm];
  List<String> questionsEn = [...defaultQuestionsEn];
  String t(String my, String en) => english ? en : my;
  String query = '', family = 'အားလုံး', occasion = 'အားလုံး';
  int? budget;
  List<Perfume> items = demo;
  Map<String, String> familyOverrides = {};
  Set<String> saved = {};
  Map<String, String> notes = {};
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        saved = (p.getStringList('saved') ?? []).toSet();
        notes = Map<String, String>.from(
          jsonDecode(p.getString('notes') ?? '{}'),
        );
        familyOverrides = Map<String, String>.from(
          jsonDecode(p.getString('family_overrides') ?? '{}'),
        );
        for (final item in items) {
          if (familyOverrides.containsKey(item.id)) {
            item.family = familyOverrides[item.id]!;
          }
        }
        english = p.getBool('english') ?? false;
        englishMode = english;
        categories =
            p.getStringList('admin_categories') ?? [...defaultCategories];
        final customQuestions = p.getString('admin_questions');
        if (customQuestions != null) {
          final data = jsonDecode(customQuestions) as Map;
          final mm = List<String>.from(data['mm'] ?? []);
          final en = List<String>.from(data['en'] ?? []);
          if (mm.length == 4 && en.length == 4) {
            questionsMm = mm;
            questionsEn = en;
          }
        }
      });
    }
    await refresh();
  }

  Future<void> refresh() async {
    const url = String.fromEnvironment('CATALOG_URL');
    if (url.isEmpty) return;
    try {
      final r = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) throw Exception();
      final list = jsonDecode(r.body) as List;
      if (mounted) {
        setState(() {
          items = list
              .where((x) => x['published'] != false)
              .map((x) => Perfume(x))
              .toList();
          for (final item in items) {
            if (familyOverrides.containsKey(item.id)) {
              item.family = familyOverrides[item.id]!;
            }
          }
          error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Catalog အသစ် မဖွင့်နိုင်ပါ။ ပြန်စမ်းကြည့်ပါ။');
      }
    }
  }

  Future<void> save(String id) async {
    setState(() {
      if (!saved.add(id)) saved.remove(id);
    });
    (await SharedPreferences.getInstance()).setStringList(
      'saved',
      saved.toList(),
    );
  }

  Future<void> note(String id, String value) async {
    setState(() {
      if (value.trim().isEmpty) {
        notes.remove(id);
      } else {
        notes[id] = value.trim();
      }
    });
    (await SharedPreferences.getInstance()).setString(
      'notes',
      jsonEncode(notes),
    );
  }

  Future<void> reassignCategory(String oldName, String newName) async {
    setState(() {
      for (final item in items.where((p) => p.family == oldName)) {
        item.family = newName;
        familyOverrides[item.id] = newName;
      }
      if (family == oldName) family = newName;
    });
    (await SharedPreferences.getInstance()).setString(
      'family_overrides',
      jsonEncode(familyOverrides),
    );
  }

  List<Perfume> get results => items
      .where(
        (p) =>
            '${p.brand} ${p.name}'.toLowerCase().contains(
              query.toLowerCase(),
            ) &&
            (family == 'အားလုံး' || p.family == family) &&
            (occasion == 'အားလုံး' || p.occasion == occasion) &&
            (budget == null || p.affordable(budget!)),
      )
      .toList();
  void open(Perfume p) => navKey.currentState!.push(
    MaterialPageRoute(
      builder: (_) => Detail(
        p: p,
        english: english,
        isSaved: saved.contains(p.id),
        initialNote: notes[p.id] ?? '',
        onSave: () => save(p.id),
        onNote: (v) => note(p.id, v),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: navKey,
    debugShowCheckedModeBanner: false,
    title: 'Scently',
    theme: ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: paper,
      colorScheme: ColorScheme.fromSeed(seedColor: coral, surface: paper),
      textTheme: ThemeData.light().textTheme.apply(
        bodyColor: ink,
        displayColor: ink,
      ),
    ),
    home: Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1180),
            child: IndexedStack(
              index: tab,
              children: [discover(), quizHome(), wishlist(), about()],
            ),
          ),
        ),
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: Color(0xffeeeeee))),
        ),
        child: SafeArea(
          top: false,
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Row(
                children: [
                  navItem(0, Icons.search_rounded, t('ရှာဖွေ', 'Explore')),
                  navItem(
                    1,
                    Icons.auto_awesome_outlined,
                    t('အနံ့ရွေး', 'Quiz'),
                  ),
                  navItem(
                    2,
                    Icons.favorite_border_rounded,
                    t('သိမ်းထား', 'Saved'),
                  ),
                  navItem(
                    3,
                    Icons.person_outline_rounded,
                    t('အကြောင်း', 'About'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget navItem(int index, IconData icon, String label) => Expanded(
    child: InkWell(
      onTap: () => setState(() => tab = index),
      child: SizedBox(
        height: 68,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 24, color: tab == index ? coral : muted),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: tab == index ? FontWeight.w700 : FontWeight.w500,
                color: tab == index ? coral : muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget header() => Row(
    children: [
      const Icon(Icons.spa_rounded, color: coral, size: 29),
      const SizedBox(width: 7),
      const Text(
        'scently',
        style: TextStyle(
          fontSize: 25,
          fontWeight: FontWeight.w800,
          letterSpacing: -1.2,
        ),
      ),
      const Spacer(),
      if (MediaQuery.sizeOf(context).width > 500) ...[
        const Icon(Icons.location_on_outlined, color: muted, size: 16),
        const SizedBox(width: 3),
        const Text('Yangon, MM', style: TextStyle(fontSize: 12, color: muted)),
        const SizedBox(width: 14),
      ],
      TextButton(
        onPressed: () async {
          setState(() {
            english = !english;
            englishMode = english;
          });
          (await SharedPreferences.getInstance()).setBool('english', english);
        },
        style: TextButton.styleFrom(foregroundColor: ink),
        child: Text(
          english ? 'မြန်မာ' : 'EN',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );

  Widget discover() => RefreshIndicator(
    color: coral,
    onRefresh: refresh,
    child: ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      children: [
        header(),
        const SizedBox(height: 30),
        Text(
          'Find your\nkind of scent.',
          style: TextStyle(
            fontSize: MediaQuery.sizeOf(context).width < 600 ? 36 : 48,
            height: 1.06,
            fontWeight: FontWeight.w700,
            letterSpacing: -1.8,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          t(
            'ကိုယ်နဲ့လိုက်ဖက်တဲ့ ရေမွှေးကို ရှာဖွေပါ။',
            'Discover a fragrance that feels like you.',
          ),
          style: const TextStyle(color: muted, fontSize: 15),
        ),
        const SizedBox(height: 23),
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(32),
            border: Border.all(color: const Color(0xffe8e8e8)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x12000000),
                blurRadius: 16,
                offset: Offset(0, 5),
              ),
            ],
          ),
          child: Row(
            children: [
              const Padding(
                padding: EdgeInsets.only(left: 18, right: 8),
                child: Icon(Icons.search_rounded, color: ink, size: 24),
              ),
              Expanded(
                child: TextField(
                  controller: searchController,
                  onChanged: (v) => setState(() => query = v),
                  decoration: InputDecoration(
                    hintText: t(
                      'Brand သို့မဟုတ် ရေမွှေးအမည်',
                      'Search brands or perfumes',
                    ),
                    hintStyle: const TextStyle(color: muted, fontSize: 14),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 17),
                  ),
                ),
              ),
              if (query.isNotEmpty)
                IconButton(
                  tooltip: t('ရှင်းမယ်', 'Clear search'),
                  onPressed: () => setState(() {
                    searchController.clear();
                    query = '';
                  }),
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: IconButton.filled(
                  tooltip: t('စစ်ထုတ်မယ်', 'Filters'),
                  onPressed: showFilters,
                  style: IconButton.styleFrom(
                    backgroundColor: coral,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.tune_rounded, size: 20),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 25),
        Row(
          children: [
            Text(
              t('ရေမွှေးများ', 'Perfumes'),
              style: const TextStyle(
                fontSize: 23,
                fontWeight: FontWeight.w700,
                letterSpacing: -.5,
              ),
            ),
            const Spacer(),
            Text(
              english ? '${results.length} scents' : '${results.length} မျိုး',
              style: const TextStyle(color: muted, fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 14),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: ['အားလုံး', ...categories]
                .map(
                  (v) => Padding(
                    padding: const EdgeInsets.only(right: 9),
                    child: ChoiceChip(
                      label: Text(v == 'အားလုံး' ? t('အားလုံး', 'All') : v),
                      selected: family == v,
                      onSelected: (_) => setState(() => family = v),
                      showCheckmark: false,
                      backgroundColor: Colors.white,
                      selectedColor: ink,
                      side: BorderSide(
                        color: family == v ? ink : const Color(0xffdedede),
                      ),
                      labelStyle: TextStyle(
                        color: family == v ? Colors.white : ink,
                        fontWeight: FontWeight.w600,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
        ),
        if (occasion != 'အားလုံး' || budget != null) ...[
          const SizedBox(height: 11),
          Wrap(
            spacing: 8,
            children: [
              if (occasion != 'အားလုံး')
                Chip(
                  label: Text(occasionLabel(occasion, english)),
                  onDeleted: () => setState(() => occasion = 'အားလုံး'),
                ),
              if (budget != null)
                Chip(
                  label: Text('≤${budget! ~/ 1000},000 MMK'),
                  onDeleted: () => setState(() => budget = null),
                ),
            ],
          ),
        ],
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              error!,
              style: const TextStyle(color: Colors.deepOrange),
            ),
          ),
        const SizedBox(height: 18),
        if (results.isEmpty)
          empty(
            t('ရလဒ် မတွေ့ပါ', 'No results'),
            t(
              'Search သို့မဟုတ် filter ကို ပြန်ပြင်ကြည့်ပါ။',
              'Try changing your search or filters.',
            ),
            () => setState(() {
              searchController.clear();
              query = '';
              family = 'အားလုံး';
              occasion = 'အားလုံး';
              budget = null;
            }),
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final columns = width >= 900
                  ? 3
                  : width >= 580
                  ? 2
                  : 1;
              const gap = 18.0;
              final tileWidth = (width - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: 26,
                children: results
                    .map((p) => SizedBox(width: tileWidth, child: card(p)))
                    .toList(),
              );
            },
          ),
        const SizedBox(height: 30),
        InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => setState(() => tab = 1),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
            decoration: BoxDecoration(
              color: sage,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Icon(
                    Icons.auto_awesome_rounded,
                    color: coral,
                    size: 27,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t(
                          'ဘာအနံ့ကြိုက်လဲ မသေချာဘူးလား?',
                          'Not sure where to start?',
                        ),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 17,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        t(
                          'မေးခွန်း ၄ ခုဖြေပြီး ရှာဖွေပါ',
                          'Take the 4 question scent quiz',
                        ),
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.arrow_forward_rounded, color: ink),
              ],
            ),
          ),
        ),
        const SizedBox(height: 27),
        const SizedBox(height: 30),
        Text(
          t(
            'DEMO CATALOG · ဆိုင်နှင့် sample အချက်အလက် မအတည်ပြုရသေးပါ။',
            'DEMO CATALOG · Shop and sample details are not verified.',
          ),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 10, color: muted),
        ),
      ],
    ),
  );

  void showFilters() {
    var nextOccasion = occasion;
    int? nextBudget = budget;
    showModalBottomSheet<void>(
      context: navKey.currentContext!,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, updateSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xffd5d5d5),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(height: 23),
                Text(
                  t('စစ်ထုတ်ရန်', 'Filters'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 24,
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  t('သုံးမယ့်နေရာ', 'Occasion'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 9),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: ['အားလုံး', 'နေ့စဉ်', 'ရုံး/ကျောင်း', 'ညနေ/ပွဲ']
                      .map(
                        (v) => ChoiceChip(
                          label: Text(
                            v == 'အားလုံး'
                                ? t('အားလုံး', 'All')
                                : occasionLabel(v, english),
                          ),
                          selected: nextOccasion == v,
                          onSelected: (_) =>
                              updateSheet(() => nextOccasion = v),
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 22),
                Text(
                  t('Sample budget', 'Sample budget'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 9),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [null, 10000, 20000, 50000]
                      .map(
                        (v) => ChoiceChip(
                          label: Text(
                            v == null
                                ? t('အားလုံး', 'All')
                                : '≤${v ~/ 1000},000 MMK',
                          ),
                          selected: nextBudget == v,
                          onSelected: (_) => updateSheet(() => nextBudget = v),
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 26),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => updateSheet(() {
                        nextOccasion = 'အားလုံး';
                        nextBudget = null;
                      }),
                      child: Text(
                        t('ရှင်းမယ်', 'Clear all'),
                        style: const TextStyle(
                          color: ink,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () {
                        setState(() {
                          occasion = nextOccasion;
                          budget = nextBudget;
                        });
                        Navigator.pop(sheetContext);
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: ink,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 25,
                          vertical: 15,
                        ),
                      ),
                      child: Text(t('ရလဒ် ကြည့်မယ်', 'Show results')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget card(Perfume p) => InkWell(
    borderRadius: BorderRadius.circular(18),
    onTap: () => open(p),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 1.12,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(17),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (p.images.isNotEmpty)
                  p.images.first.startsWith('http')
                      ? Image.network(
                          p.images.first,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => scentArtwork(p),
                        )
                      : Image.asset(
                          p.images.first,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => scentArtwork(p),
                        )
                else
                  scentArtwork(p),
                Positioned(
                  top: 12,
                  left: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Text(
                      p.family,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: IconButton.filledTonal(
                    tooltip: saved.contains(p.id)
                        ? t('သိမ်းထားမှုဖယ်မယ်', 'Remove from saved')
                        : t('သိမ်းမယ်', 'Save scent'),
                    onPressed: () => save(p.id),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.white.withValues(alpha: .95),
                      foregroundColor: coral,
                    ),
                    icon: Icon(
                      saved.contains(p.id)
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      size: 21,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 11),
        Text(
          p.brand,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 11,
            color: muted,
            fontWeight: FontWeight.w700,
            letterSpacing: .7,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          p.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            letterSpacing: -.3,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          '${p.family} · ${occasionLabel(p.occasion, english)}',
          style: const TextStyle(fontSize: 13, color: muted),
        ),
        const SizedBox(height: 4),
        Text(
          p.visible.any((o) => o.available)
              ? t('Sample ရနိုင်သည်', 'Sample available')
              : t('Sample offer မရှိသေးပါ', 'No sample offer yet'),
          style: const TextStyle(
            fontSize: 12,
            color: ink,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );

  Widget scentArtwork(Perfume p) => Container(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [p.color, Color.lerp(p.color, Colors.white, .62)!],
      ),
    ),
    child: Stack(
      children: [
        Positioned(
          top: -40,
          right: -35,
          child: Container(
            width: 180,
            height: 180,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white.withValues(alpha: .25),
            ),
          ),
        ),
        Positioned(
          bottom: -60,
          left: -30,
          child: Container(
            width: 200,
            height: 200,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: forest.withValues(alpha: .05),
            ),
          ),
        ),
        Center(
          child: Transform.scale(scale: 1.65, child: Bottle(p.color, 110)),
        ),
      ],
    ),
  );
  Widget quizHome() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      header(),
      const SizedBox(height: 26),
      ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: SizedBox(
          height: 240,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.asset(
                'assets/images/perfume-test-2.png',
                fit: BoxFit.cover,
              ),
              const Align(
                alignment: Alignment.bottomRight,
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: CircleAvatar(
                    backgroundColor: paper,
                    child: Icon(Icons.auto_awesome, color: forest),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 22),
      Text(
        'Find my scent',
        textAlign: TextAlign.center,
        style: TextStyle(fontFamily: 'serif', fontSize: 38),
      ),
      const SizedBox(height: 14),
      Text(
        t(
          'ကိုယ်သုံးမယ့်နေရာ၊ ကြိုက်တဲ့အနံ့၊ ရှောင်ချင်တဲ့အနံ့နဲ့ budget ကို ပြောပြပါ။',
          'Tell us where you will wear it, what you like, what you avoid, and your budget.',
        ),
        textAlign: TextAlign.center,
        style: TextStyle(height: 1.7, color: forest),
      ),
      const SizedBox(height: 28),
      primary(
        t('မေးခွန်း စဖြေမယ်', 'Start the quiz'),
        () => navKey.currentState!.push(
          MaterialPageRoute(
            builder: (_) => Quiz(
              items: items,
              onOpen: open,
              english: english,
              categories: categories,
              questions: english ? questionsEn : questionsMm,
            ),
          ),
        ),
      ),
    ],
  );
  Widget wishlist() {
    final list = items.where((p) => saved.contains(p.id));
    return ListView(
      padding: const EdgeInsets.all(22),
      children: [
        header(),
        const SizedBox(height: 32),
        Text(
          t('သိမ်းထားသော အနံ့များ', 'Saved scents'),
          style: TextStyle(fontFamily: 'serif', fontSize: 29),
        ),
        const SizedBox(height: 8),
        Text(
          t(
            'စမ်းကြည့်ပြီး ကိုယ်ပိုင်မှတ်စု ရေးထားနိုင်ပါတယ်။',
            'Keep private notes after trying a scent.',
          ),
          style: TextStyle(color: forest),
        ),
        const SizedBox(height: 22),
        if (list.isEmpty)
          empty(
            t('မသိမ်းရသေးပါ', 'Nothing saved yet'),
            t(
              'ကြိုက်တဲ့ ရေမွှေးကို နှလုံးသားပုံနှိပ်ပြီး သိမ်းပါ။',
              'Tap the heart on a perfume to save it.',
            ),
            () => setState(() => tab = 0),
          ),
        if (list.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final columns = width >= 900
                  ? 3
                  : width >= 580
                  ? 2
                  : 1;
              const gap = 18.0;
              final tileWidth = (width - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: 24,
                children: list
                    .map(
                      (p) => SizedBox(
                        width: tileWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            card(p),
                            if (notes[p.id] != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  english
                                      ? 'Note: ${notes[p.id]}'
                                      : 'မှတ်စု: ${notes[p.id]}',
                                  style: const TextStyle(color: muted),
                                ),
                              ),
                          ],
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
      ],
    );
  }

  Widget about() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      header(),
      const SizedBox(height: 35),
      Text(
        t('အနံ့ကို ရှာဖွေပါ။', 'Explore scent.'),
        style: TextStyle(fontFamily: 'serif', fontSize: 32),
      ),
      const SizedBox(height: 20),
      info(
        'Scently',
        t(
          'ရေမွှေးအသစ် စမ်းချင်သူတွေအတွက် မြန်မာလို လမ်းညွှန်ပေးတဲ့ app ဖြစ်ပါတယ်။',
          'Scently helps you discover perfumes and sample offers.',
        ),
      ),
      info(
        'Privacy',
        t(
          'Wishlist နဲ့ private tasting notes ကို ဒီဖုန်းထဲမှာပဲ သိမ်းထားပါတယ်။',
          'Your wishlist and private tasting notes stay on this device.',
        ),
      ),
      info(
        t('ဝယ်ယူမှု', 'Purchases'),
        t(
          'ဆိုင်ဆက်သွယ်မှု၊ ငွေပေးချေမှုနဲ့ ပို့ဆောင်မှုကို partner shop က စီမံပါတယ်။',
          'Partner shops handle inquiries, payment and delivery.',
        ),
      ),
      info(
        'Demo status',
        t(
          'လက်ရှိ catalog မှာ အတည်ပြုထားတဲ့ sample offer မရှိသေးပါ။',
          'The current catalog has no verified sample offers.',
        ),
      ),
      const SizedBox(height: 12),
      primary(
        t('Admin demo ဖွင့်မယ်', 'Open admin demo'),
        () => navKey.currentState!.push(
          MaterialPageRoute(
            builder: (_) => AdminPage(
              english: english,
              categories: categories,
              questionsMm: questionsMm,
              questionsEn: questionsEn,
              onCategories: (value) => setState(() {
                categories = value;
                if (!categories.contains(family)) family = 'အားလုံး';
              }),
              onQuestions: (mm, en) => setState(() {
                questionsMm = mm;
                questionsEn = en;
              }),
              onReassign: reassignCategory,
            ),
          ),
        ),
      ),
    ],
  );
  Widget info(String title, String body) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(15),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.bold, color: forest),
        ),
        const SizedBox(height: 7),
        Text(body, style: const TextStyle(height: 1.6)),
      ],
    ),
  );
}

InputDecoration field(String hint, IconData? icon) => InputDecoration(
  hintText: hint,
  prefixIcon: icon == null ? null : Icon(icon),
  filled: true,
  fillColor: Colors.white,
  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
  border: OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: BorderSide.none,
  ),
);
Widget primary(String text, VoidCallback action) => SizedBox(
  width: double.infinity,
  height: 54,
  child: FilledButton(
    onPressed: action,
    style: FilledButton.styleFrom(
      backgroundColor: forest,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    child: Text(text),
  ),
);
Widget empty(String title, String body, VoidCallback action) => Container(
  padding: const EdgeInsets.all(25),
  decoration: BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(17),
  ),
  child: Column(
    children: [
      const Icon(Icons.spa_outlined, color: forest, size: 40),
      const SizedBox(height: 10),
      Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      Text(body, textAlign: TextAlign.center),
      TextButton(onPressed: action, child: Text(loc('ပြန်စတင်မယ်', 'Reset'))),
    ],
  ),
);

class Bottle extends StatelessWidget {
  final Color color;
  final double size;
  const Bottle(this.color, this.size, {super.key});
  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: Stack(
      children: [
        Positioned(
          left: size * .36,
          top: size * .07,
          child: Container(
            width: size * .28,
            height: size * .18,
            decoration: BoxDecoration(
              color: forest,
              borderRadius: BorderRadius.circular(size * .025),
              boxShadow: const [
                BoxShadow(color: Color(0x33000000), blurRadius: 5),
              ],
            ),
          ),
        ),
        Positioned(
          left: size * .29,
          top: size * .23,
          child: Container(
            width: size * .42,
            height: size * .09,
            color: const Color(0xffc5ae84),
          ),
        ),
        Positioned(
          left: size * .14,
          top: size * .30,
          child: Container(
            width: size * .72,
            height: size * .60,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: .84),
                  color.withValues(alpha: .78),
                ],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: .9),
                width: 2,
              ),
              borderRadius: BorderRadius.circular(size * .065),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 14,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: Center(
              child: Container(
                width: size * .51,
                height: size * .25,
                color: Colors.white.withValues(alpha: .82),
                alignment: Alignment.center,
                child: Text(
                  'scently',
                  style: TextStyle(
                    fontSize: size * .105,
                    color: forest,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class Detail extends StatefulWidget {
  final Perfume p;
  final bool english;
  final bool isSaved;
  final String initialNote;
  final VoidCallback onSave;
  final ValueChanged<String> onNote;
  const Detail({
    super.key,
    required this.p,
    required this.english,
    required this.isSaved,
    required this.initialNote,
    required this.onSave,
    required this.onNote,
  });
  @override
  State<Detail> createState() => _DetailState();
}

class _DetailState extends State<Detail> {
  late bool saved = widget.isSaved;
  late final controller = TextEditingController(text: widget.initialNote);
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> contact(Offer o) async {
    final uri = Uri.tryParse(o.contact);
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    await Clipboard.setData(ClipboardData(text: o.contact));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            loc(
              'ဆိုင်ဆက်သွယ်ရန် အချက်အလက်ကို copy လုပ်ပြီးပါပြီ။',
              'Shop contact copied.',
            ),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: paper,
        title: Text(loc('ရေမွှေးအကြောင်း', 'Perfume details')),
        actions: [
          IconButton(
            onPressed: () {
              widget.onSave();
              setState(() => saved = !saved);
            },
            icon: Icon(
              saved ? Icons.favorite : Icons.favorite_border,
              color: forest,
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(22),
        children: [
          if (p.images.isEmpty)
            Center(child: Bottle(p.color, 230))
          else
            Column(
              children: [
                SizedBox(
                  height: 300,
                  child: PageView.builder(
                    itemCount: p.images.length,
                    itemBuilder: (context, index) => ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: p.images[index].startsWith('http')
                          ? Image.network(
                              p.images[index],
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stack) =>
                                  Bottle(p.color, 230),
                            )
                          : Image.asset(
                              p.images[index],
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stack) =>
                                  Bottle(p.color, 230),
                            ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  loc(
                    'ဓာတ်ပုံ ${p.images.length} ပုံ · ဘယ်/ညာ ပွတ်ကြည့်ပါ · Demo ပုံများ',
                    '${p.images.length} photos · Swipe left or right · Demo imagery',
                  ),
                  style: const TextStyle(fontSize: 11, color: forest),
                ),
              ],
            ),
          const SizedBox(height: 24),
          Text(
            p.brand,
            style: const TextStyle(
              fontSize: 11,
              letterSpacing: 2,
              color: forest,
            ),
          ),
          Text(
            p.name,
            style: const TextStyle(fontFamily: 'serif', fontSize: 32),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              Chip(label: Text(p.family)),
              Chip(label: Text(occasionLabel(p.occasion, widget.english))),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            widget.english ? p.descriptionEn : p.description,
            style: const TextStyle(height: 1.8),
          ),
          const SizedBox(height: 23),
          const Text(
            'SCENT NOTES',
            style: TextStyle(fontSize: 11, color: forest, letterSpacing: 2),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: p.notes
                .map((n) => Chip(label: Text(n), backgroundColor: Colors.white))
                .toList(),
          ),
          const SizedBox(height: 24),
          Text(
            loc('Sample ရနိုင်သောဆိုင်များ', 'Shops with samples'),
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 19),
          ),
          const SizedBox(height: 10),
          if (p.visible.isEmpty)
            Text(
              loc(
                'အတည်ပြုထားသော sample offer မရှိသေးပါ။',
                'No verified sample offers yet.',
              ),
              style: TextStyle(color: forest),
            ),
          ...p.visible.map(
            (o) => Container(
              margin: const EdgeInsets.only(bottom: 9),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(15),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    o.shop,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    '${o.size} · ${o.price} MMK · ${o.available ? loc('ရနိုင်သည်', 'Available') : loc('မရနိုင်ပါ', 'Unavailable')}',
                  ),
                  Text(
                    widget.english
                        ? 'Last confirmed: ${o.confirmed}'
                        : 'နောက်ဆုံးအတည်ပြု: ${o.confirmed}',
                    style: const TextStyle(fontSize: 11, color: forest),
                  ),
                  if (o.available)
                    TextButton.icon(
                      onPressed: () => contact(o),
                      icon: const Icon(Icons.open_in_new),
                      label: Text(
                        widget.english
                            ? 'Contact via ${o.channel}'
                            : '${o.channel} ဖြင့် ဆက်သွယ်',
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 26),
          Text(
            loc('ကိုယ်ပိုင် tasting note', 'Private tasting note'),
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
          ),
          const SizedBox(height: 9),
          TextField(
            controller: controller,
            maxLines: 4,
            decoration: field(
              loc(
                'စမ်းကြည့်ပြီး ခံစားချက် ရေးထားပါ…',
                'Write how it smelled on you…',
              ),
              null,
            ),
          ),
          const SizedBox(height: 10),
          primary(loc('မှတ်စု သိမ်းမယ်', 'Save note'), () {
            widget.onNote(controller.text);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(loc('မှတ်စု သိမ်းပြီးပါပြီ။', 'Note saved.')),
              ),
            );
          }),
          TextButton(
            onPressed: () {
              controller.clear();
              widget.onNote('');
            },
            child: Text(loc('မှတ်စု ဖျက်မယ်', 'Delete note')),
          ),
        ],
      ),
    );
  }
}

class Quiz extends StatefulWidget {
  final List<Perfume> items;
  final ValueChanged<Perfume> onOpen;
  final bool english;
  final List<String> categories, questions;
  const Quiz({
    super.key,
    required this.items,
    required this.onOpen,
    required this.english,
    required this.categories,
    required this.questions,
  });
  @override
  State<Quiz> createState() => _QuizState();
}

class _QuizState extends State<Quiz> {
  int step = 0;
  String? occasion, liked, avoided;
  int? budget;
  String displayOption(String v) => widget.english ? occasionLabel(v, true) : v;
  @override
  Widget build(BuildContext context) {
    final titles = widget.questions;
    final options = [
      ['နေ့စဉ်', 'ရုံး/ကျောင်း', 'ညနေ/ပွဲ'],
      widget.categories,
      [widget.english ? 'None' : 'မရှိပါ', ...widget.categories],
      ['10,000 MMK', '20,000 MMK', '50,000 MMK'],
    ];
    final selected = [
      occasion,
      liked,
      avoided,
      budget == null ? null : '${budget! ~/ 1000},000 MMK',
    ][step];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Find my scent'),
        backgroundColor: paper,
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${step + 1} / 4', style: const TextStyle(color: forest)),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: (step + 1) / 4, color: forest),
            const SizedBox(height: 35),
            Text(
              titles[step],
              style: const TextStyle(fontFamily: 'serif', fontSize: 29),
            ),
            const SizedBox(height: 22),
            ...options[step].map(
              (v) => Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: InkWell(
                  onTap: () => setState(() {
                    if (step == 0) occasion = v;
                    if (step == 1) liked = v;
                    if (step == 2) avoided = v;
                    if (step == 3) {
                      budget = int.parse(
                        v.split(' ').first.replaceAll(',', ''),
                      );
                    }
                  }),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(17),
                    decoration: BoxDecoration(
                      color: selected == v ? sage : Colors.white,
                      border: Border.all(
                        color: selected == v ? forest : Colors.white,
                      ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(displayOption(v)),
                  ),
                ),
              ),
            ),
            const Spacer(),
            primary(
              step == 3
                  ? loc('ရလဒ် ကြည့်မယ်', 'See results')
                  : loc('ဆက်မယ်', 'Continue'),
              () {
                if ([occasion, liked, avoided, budget][step] == null) return;
                if (step < 3) {
                  setState(() => step++);
                } else {
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder: (_) => QuizResults(
                        items: widget.items,
                        occasion: occasion!,
                        liked: liked!,
                        avoided: avoided!,
                        budget: budget!,
                        onOpen: widget.onOpen,
                        english: widget.english,
                        categories: widget.categories,
                        questions: widget.questions,
                      ),
                    ),
                  );
                }
              },
            ),
            if (step > 0)
              Center(
                child: TextButton(
                  onPressed: () => setState(() => step--),
                  child: Text(loc('နောက်ပြန်', 'Back')),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class QuizResults extends StatelessWidget {
  final List<Perfume> items;
  final String occasion, liked, avoided;
  final int budget;
  final ValueChanged<Perfume> onOpen;
  final bool english;
  final List<String> categories, questions;
  const QuizResults({
    super.key,
    required this.items,
    required this.occasion,
    required this.liked,
    required this.avoided,
    required this.budget,
    required this.onOpen,
    required this.english,
    required this.categories,
    required this.questions,
  });
  @override
  Widget build(BuildContext context) {
    final matches =
        items
            .where(
              (p) =>
                  p.family != avoided &&
                  !p.notes.any(
                    (n) => n.toLowerCase() == avoided.toLowerCase(),
                  ) &&
                  p.affordable(budget),
            )
            .toList()
          ..sort(
            (a, b) =>
                ((b.family == liked ? 2 : 0) + (b.occasion == occasion ? 1 : 0))
                    .compareTo(
                      (a.family == liked ? 2 : 0) +
                          (a.occasion == occasion ? 1 : 0),
                    ),
          );
    return Scaffold(
      appBar: AppBar(
        title: Text(loc('သင့်အတွက် ရွေးချယ်မှု', 'Your matches')),
        backgroundColor: paper,
      ),
      body: ListView(
        padding: const EdgeInsets.all(22),
        children: [
          const Text(
            'Your scent edit',
            style: TextStyle(fontFamily: 'serif', fontSize: 32),
          ),
          const SizedBox(height: 8),
          Text(
            loc(
              'သင့်အဖြေတွေအပေါ် မူတည်ပြီး ရွေးထားပါတယ်။',
              'Picked from your answers.',
            ),
            style: TextStyle(color: forest),
          ),
          const SizedBox(height: 25),
          if (matches.isEmpty)
            Text(
              loc(
                'Budget နဲ့ ရှောင်ချင်တဲ့အနံ့အတိုင်း ကိုက်ညီသော sample မရှိသေးပါ။ အဖြေပြန်ပြင်ကြည့်ပါ။',
                'No available sample matches your budget and avoided scent. Try editing your answers.',
              ),
              style: TextStyle(height: 1.7),
            ),
          ...matches
              .take(3)
              .map(
                (p) => InkWell(
                  onTap: () => onOpen(p),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: [
                        Bottle(p.color, 80),
                        const SizedBox(width: 13),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                p.brand,
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: forest,
                                ),
                              ),
                              Text(
                                p.name,
                                style: const TextStyle(
                                  fontFamily: 'serif',
                                  fontSize: 18,
                                ),
                              ),
                              Text(
                                english
                                    ? '${p.family == liked ? 'Preferred family · ' : ''}${p.occasion == occasion ? 'Fits your occasion · ' : ''}Sample within budget'
                                    : '${p.family == liked ? 'ကြိုက်တဲ့အနံ့ · ' : ''}${p.occasion == occasion ? 'သုံးမယ့်နေရာနှင့်ကိုက်ညီ · ' : ''}budget အတွင်း sample ရနိုင်သည်',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: forest,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          const SizedBox(height: 18),
          primary(
            loc('အဖြေပြန်ပြင်မယ်', 'Edit answers'),
            () => Navigator.pushReplacement(
              context,
              MaterialPageRoute(
                builder: (_) => Quiz(
                  items: items,
                  onOpen: onOpen,
                  english: english,
                  categories: categories,
                  questions: questions,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
