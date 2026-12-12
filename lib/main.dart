import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'admin_page.dart';
import 'sample_requests.dart';
import 'release_pages.dart';
import 'crash_reports.dart';

// Airbnb design tokens: pure white surfaces, near-black primary text,
// grey secondary text, light dividers and the signature pink.
const forest = Color(0xff263b32),
    paper = Colors.white,
    sage = Color(0xfff7f7f7),
    coral = Color(0xffff385c),
    ink = Color(0xff222222),
    muted = Color(0xff717171),
    softBorder = Color(0xffebebeb),
    searchBorder = Color(0xffdddddd),
    hoverGrey = Color(0xfff7f7f7);
// English-only UI: occasion values are stored/displayed in English.
String occasionLabel(String value, bool english) => value;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  enableCrashReports();
  runApp(const Scently());
}

class Offer {
  final String id, shop, size, contact, channel, confirmed;
  final int price;
  final int? stock;
  final bool verified;
  final Map? shopStats;
  final bool available, published;
  Offer(Map j)
    : id = j['id'] ?? '',
      shop = j['shop'] ?? '',
      size = j['size'] ?? '',
      price = j['price'] ?? 0,
      contact = j['contact'] ?? '',
      channel = j['channel'] ?? '',
      confirmed = j['confirmed'] ?? '',
      stock = j['stock'] as int?,
      verified = j['verified'] == true,
      shopStats = j['shop_stats'] as Map?,
      available = j['available'] == true,
      published = j['published'] != false;
}

String catalogThumbnail(String image) => image.replaceFirstMapped(
  RegExp(r'/uploads/([a-f0-9]{32})\.webp$'),
  (match) => '/uploads/${match[1]}-thumb.webp',
);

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
      images = [
        for (final img in List<String>.from(j['images'] ?? []))
          img.startsWith('/') && apiBase.isNotEmpty
              ? '${apiBase.replaceFirst(RegExp(r'/+$'), '')}$img'
              : img,
      ],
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
    'occasion': 'Everyday',
    'description':
        'Fresh pear and soft freesia make a gentle, clean everyday scent.',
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
    'occasion': 'Everyday',
    'description': 'Green fig leaves, warm wood and a smooth milky finish.',
    'descriptionEn': 'Green fig leaves, warm wood and a smooth milky finish.',
    'notes': ['Fig', 'Green leaves', 'Wood'],
    'color': 'ffd9e1d4',
    'images': ['assets/images/fig-editorial.png'],
  },
  {
    'id': 'morning',
    'brand': 'MAISON MARGIELA',
    'name': 'Lazy Sunday Morning',
    'family': 'Musk',
    'occasion': 'Work / school',
    'description':
        'Soft musk with the feeling of clean sheets and morning light.',
    'descriptionEn':
        'Soft musk with the feeling of clean sheets and morning light.',
    'notes': ['Lily', 'Iris', 'White musk'],
    'color': 'ffe9e4dd',
    'images': ['assets/images/morning-editorial.png'],
  },
  {
    'id': 'santal',
    'brand': 'LE LABO',
    'name': 'Santal 33',
    'family': 'Woody',
    'occasion': 'Evening / event',
    'description':
        'A distinctive, calm blend of sandalwood and a hint of leather.',
    'descriptionEn':
        'A distinctive, calm blend of sandalwood and a hint of leather.',
    'notes': ['Sandalwood', 'Cardamom', 'Leather'],
    'color': 'ffe2d9ca',
    'images': ['assets/images/santal-editorial.png'],
  },
  {
    'id': 'chance',
    'brand': 'CHANEL',
    'name': 'Chance Eau Tendre',
    'family': 'Floral',
    'occasion': 'Everyday',
    'description':
        'A light fruity floral scent that is easy to wear every day.',
    'descriptionEn':
        'A light fruity floral scent that is easy to wear every day.',
    'notes': ['Grapefruit', 'Jasmine', 'Musk'],
    'color': 'fff0dfdf',
    'images': ['assets/images/chance-editorial.png'],
  },
  {
    'id': 'afrique',
    'brand': 'BYREDO',
    'name': 'Bal d’Afrique',
    'family': 'Fresh',
    'occasion': 'Evening / event',
    'description': 'Fresh citrus balanced with warm woods.',
    'descriptionEn': 'Fresh citrus balanced with warm woods.',
    'notes': ['Bergamot', 'Violet', 'Vetiver'],
    'color': 'ffeae3c8',
    'images': ['assets/images/afrique-editorial.png'],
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
  final searchFocus = FocusNode();
  final discoverController = ScrollController();
  int tab = 0;
  // English-only UI (legacy stored preference is ignored).
  bool english = true;
  List<String> categories = [...defaultCategories];
  List<String> questionsMm = [...defaultQuestionsMm];
  List<String> questionsEn = [...defaultQuestionsEn];
  String query = '', family = 'All', occasion = 'All';
  int? budget;
  List<Perfume> items = productionBuild ? [] : [...demo];
  Map<String, String> familyOverrides = {};
  Set<String> saved = {};
  Map<String, dynamic>? accountUser;
  Map<String, String> notes = {};
  String? error;
  Timer? _searchTimer;
  String? _searchKey;
  List<Perfume>? _remoteResults;
  bool _searchLoading = false;
  int _searchTotal = 0;
  String? _searchError;

  void _scheduleSearch(bool active) {
    final key = active && apiBase.isNotEmpty
        ? jsonEncode([query, family, occasion, budget])
        : null;
    if (_searchKey == key) return;
    _searchKey = key;
    _remoteResults = null;
    _searchError = null;
    _searchLoading = key != null;
    _searchTimer?.cancel();
    if (key != null) {
      _searchTimer = Timer(
        const Duration(milliseconds: 240),
        () => _searchPage(key),
      );
    }
  }

  Future<void> _searchPage(String key, {int offset = 0}) async {
    if (!mounted || _searchKey != key) return;
    final values = jsonDecode(key) as List;
    setState(() {
      _searchLoading = true;
      _searchError = null;
    });
    try {
      final url = apiEndpoint('catalog').replace(
        queryParameters: {
          'q': (values[0] as String).trim(),
          'family': values[1] as String,
          'occasion': values[2] as String,
          if (values[3] != null) 'max_price': values[3].toString(),
          'limit': '24',
          'offset': '$offset',
        },
      );
      final response = await http.get(url).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) throw StateError('Search failed');
      final result = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
      final page = (result['items'] as List).map((row) => Perfume(row as Map));
      if (!mounted || _searchKey != key) return;
      setState(() {
        _remoteResults = [if (offset > 0) ...?_remoteResults, ...page];
        _searchTotal = result['total'] as int;
        _searchLoading = false;
      });
    } catch (_) {
      if (!mounted || _searchKey != key) return;
      setState(() {
        _searchError = 'Could not load search results. Try again.';
        _searchLoading = false;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  /// Collapsing the compact pill back to the full Airbnb search bar.
  void expandSearch({bool focus = false}) {
    if (discoverController.hasClients) {
      discoverController.animateTo(
        0,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOut,
      );
    }
    if (focus) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => searchFocus.requestFocus(),
      );
    }
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    discoverController.dispose();
    searchFocus.dispose();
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
        english = true;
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
    final user = await currentUser();
    if (mounted) setState(() => accountUser = user);
    if (user != null) await claimGuestData();
    await _syncWishlist();
  }

  /// Merge the server wishlist (device or account) with local saves.
  Future<void> _syncWishlist() async {
    if (apiBase.isEmpty) return;
    try {
      final serverIds = (await fetchWishlistIds()).toSet();
      for (final id in saved.difference(serverIds)) {
        try {
          await addToWishlist(id);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() => saved = {...saved, ...serverIds});
      (await SharedPreferences.getInstance()).setStringList(
        'saved',
        saved.toList(),
      );
    } catch (_) {
      // Offline: keep the local wishlist.
    }
  }

  Future<void> refresh() async {
    const url = String.fromEnvironment('CATALOG_URL');
    if (url.isEmpty && apiBase.isEmpty) return;
    try {
      final r = await http
          .get(apiBase.isEmpty ? Uri.parse(url) : apiEndpoint('catalog'))
          .timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) throw Exception();
      final list = jsonDecode(utf8.decode(r.bodyBytes)) as List;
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
        setState(
          () => error = 'Could not load the latest catalog. Please try again.',
        );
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
    if (apiBase.isNotEmpty) {
      try {
        if (saved.contains(id)) {
          await addToWishlist(id);
        } else {
          await removeFromWishlist(id);
        }
      } catch (_) {
        // Offline: local wishlist already updated.
      }
    }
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
            (family == 'All' || p.family == family) &&
            (occasion == 'All' || p.occasion == occasion) &&
            (budget == null || p.affordable(budget!)),
      )
      .toList();
  MaterialPageRoute _detailRoute(Perfume p) => MaterialPageRoute(
    builder: (_) => Detail(
      p: p,
      english: english,
      isSaved: saved.contains(p.id),
      initialNote: notes[p.id] ?? '',
      onSave: () => save(p.id),
      onNote: (v) => note(p.id, v),
      allPerfumes: items,
      onOpenPerfume: openReplacement,
      onLogin: openAuth,
      onGoTab: (i) {
        if (navKey.currentState!.canPop()) navKey.currentState!.pop();
        setState(() => tab = i);
      },
      onOpenFilters: () {
        if (navKey.currentState!.canPop()) navKey.currentState!.pop();
        setState(() => tab = 0);
        WidgetsBinding.instance.addPostFrameCallback((_) => showFilters());
      },
      onSearchFamily: (f) {
        if (navKey.currentState!.canPop()) navKey.currentState!.pop();
        setState(() {
          tab = 0;
          family = f;
        });
        expandSearch();
      },
    ),
  );
  void open(Perfume p) => navKey.currentState!.push(_detailRoute(p));

  /// Switch to another perfume at the current place (detail → detail).
  void openReplacement(Perfume p) =>
      navKey.currentState!.pushReplacement(_detailRoute(p));
  void _apiRequired() => showDialog<void>(
    context: navKey.currentContext!,
    builder: (ctx) => AlertDialog(
      backgroundColor: Colors.white,
      title: const Text('Server not connected'),
      content: const Text(
        'Start the backend, then restart the app with:\n\n'
        'flutter run -d chrome --web-port=8080 '
        '--dart-define=SCENTLY_API_URL=http://127.0.0.1:8787\n\n'
        'Backend: ./scripts/dev.sh',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('OK'),
        ),
      ],
    ),
  );

  void _openMyRequests() {
    if (apiBase.isEmpty) {
      _apiRequired();
      return;
    }
    navKey.currentState!.push(
      MaterialPageRoute(builder: (_) => const SampleRequestsPage()),
    );
  }

  void _openShopDashboard() {
    if (apiBase.isEmpty) {
      _apiRequired();
      return;
    }
    navKey.currentState!.push(
      MaterialPageRoute(builder: (_) => const ShopDashboardPage()),
    );
  }

  Future<void> openAuth() async {
    if (apiBase.isEmpty) {
      _apiRequired();
      return;
    }
    final ok = await navKey.currentState!.push<bool>(
      MaterialPageRoute(builder: (_) => const AuthPage()),
    );
    if (ok == true && mounted) {
      final user = await currentUser();
      if (mounted) setState(() => accountUser = user);
    }
  }

  void openQuiz() => navKey.currentState!.push(
    MaterialPageRoute(
      builder: (_) => Quiz(
        items: items,
        onOpen: open,
        english: english,
        categories: categories,
        questions: english ? questionsEn : questionsMm,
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
      scaffoldBackgroundColor: Colors.white,
      colorScheme: ColorScheme.fromSeed(
        seedColor: coral,
        primary: coral,
        onPrimary: Colors.white,
        surface: Colors.white,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        foregroundColor: ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: ink,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      dialogTheme: const DialogThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      textTheme: ThemeData.light().textTheme.apply(
        bodyColor: ink,
        displayColor: ink,
      ),
    ),
    home: Builder(
      builder: (appContext) {
        final width = MediaQuery.sizeOf(appContext).width;
        final desktop = width >= 700;
        return Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                if (desktop) desktopHeader(width),
                Expanded(
                  child: IndexedStack(
                    index: tab,
                    children: [
                      discover(desktop),
                      centeredPage(quizHome()),
                      centeredPage(wishlist()),
                      centeredPage(about()),
                    ],
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: desktop
              ? null
              : Container(
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    border: Border(top: BorderSide(color: softBorder)),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Row(
                      children: [
                        navItem(0, Icons.search_rounded, 'Explore'),
                        navItem(1, Icons.auto_awesome_outlined, 'Quiz'),
                        navItem(2, Icons.favorite_border_rounded, 'Saved'),
                        navItem(3, Icons.person_outline_rounded, 'About'),
                      ],
                    ),
                  ),
                ),
        );
      },
    ),
  );

  Widget centeredPage(Widget child) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 850),
      child: child,
    ),
  );

  /// Horizontal page inset: 40px on wide desktop, 24px on phone/tablet
  /// (same rhythm as Airbnb's layouts).
  double pagePad(double width) => width >= 1200 ? 40 : 24;

  /// How many square listing cards fit across a desktop rail. Airbnb shows
  /// roughly seven cards on a wide window, fewer as the window narrows.
  int railCols(double width) => switch (width) {
    >= 1680 => 7,
    >= 1180 => 6,
    >= 1024 => 5,
    >= 820 => 4,
    _ => 3,
  };

  Widget navItem(int index, IconData icon, String label) => Expanded(
    child: InkWell(
      onTap: () => setState(() => tab = index),
      child: SizedBox(
        height: 62,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 24, color: tab == index ? ink : muted),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: tab == index ? FontWeight.w600 : FontWeight.w500,
                color: tab == index ? ink : muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget brand() => InkWell(
    onTap: () {
      setState(() => tab = 0);
      expandSearch();
    },
    child: const Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.spa_rounded, color: coral, size: 32),
        SizedBox(width: 6),
        Text(
          'scently',
          style: TextStyle(
            color: coral,
            fontSize: 23,
            fontWeight: FontWeight.w800,
            letterSpacing: -1.2,
          ),
        ),
      ],
    ),
  );

  Widget header() => MediaQuery.sizeOf(context).width >= 700
      ? const SizedBox.shrink()
      : Row(children: [brand(), const Spacer()]);

  /// Right-hand desktop actions: only Airbnb's pill-shaped user-account
  /// menu (hamburger + avatar) lives at this place.
  Widget _headerActions(double width) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      PopupMenuButton<String>(
        tooltip: 'Account',
        color: Colors.white,
        offset: const Offset(0, 52),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: softBorder),
        ),
        onSelected: (v) async {
          if (v == 'saved') setState(() => tab = 2);
          if (v == 'about') setState(() => tab = 3);
          if (v == 'login') await openAuth();
          if (v == 'logout') {
            await clearAuth();
            if (mounted) setState(() => accountUser = null);
          }
        },
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 5, 6, 5),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: searchBorder),
            boxShadow: const [
              BoxShadow(
                color: Color(0x14000000),
                blurRadius: 6,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.menu_rounded, size: 16, color: ink),
              SizedBox(width: 8),
              CircleAvatar(
                radius: 15,
                backgroundColor: Color(0xff6a6a6a),
                child: Icon(
                  Icons.person_rounded,
                  size: 18,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
        itemBuilder: (_) {
          final userName = accountUser?['name'] as String? ?? 'Guest user';
          final userEmail = accountUser?['email'] as String? ?? '';
          return [
            PopupMenuItem(
              enabled: false,
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 20,
                    backgroundColor: const Color(0xff6a6a6a),
                    child: accountUser == null
                        ? const Icon(
                            Icons.person_rounded,
                            size: 24,
                            color: Colors.white,
                          )
                        : Text(
                            userName.isEmpty ? 'G' : userName[0].toUpperCase(),
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          userName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: ink,
                          ),
                        ),
                        Text(
                          accountUser == null
                              ? 'Local demo account'
                              : userEmail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, color: muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const PopupMenuDivider(),
            if (accountUser == null)
              const PopupMenuItem(
                value: 'login',
                child: Text(
                  'Log in / Sign up',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            if (accountUser != null)
              const PopupMenuItem(value: 'logout', child: Text('Log out')),
            const PopupMenuItem(value: 'saved', child: Text('Saved scents')),
            const PopupMenuItem(value: 'about', child: Text('About')),
          ];
        },
      ),
    ],
  );

  Widget _desktopCategory(String v, double width) {
    final selected = family == v && tab == 0;
    final color = selected ? ink : const Color(0xff6a6a6a);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => setState(() {
        family = v;
        tab = 0;
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(categoryIcon(v), size: 26, color: color),
            const SizedBox(height: 4),
            if (width >= 900)
              Text(
                v == 'All' ? 'All' : v,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: color,
                ),
              ),
            const SizedBox(height: 7),
            Container(
              width: 36,
              height: 2,
              color: selected ? ink : Colors.transparent,
            ),
          ],
        ),
      ),
    );
  }

  List<BoxShadow> get _pillShadow => const [
    BoxShadow(color: Color(0x14000000), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x0d000000), blurRadius: 12, offset: Offset(0, 4)),
  ];

  Widget _bigSearchSegment({
    required int flex,
    required String label,
    required Widget child,
    VoidCallback? onTap,
    bool selected = false,
  }) => Expanded(
    flex: flex,
    child: InkWell(
      onTap: onTap,
      hoverColor: hoverGrey,
      customBorder: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: selected ? hoverGrey : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                height: 1.25,
                color: ink,
              ),
            ),
            child,
          ],
        ),
      ),
    ),
  );

  Widget _segmentValue(String text, bool selected) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: 14,
      height: 1.25,
      color: selected ? ink : muted,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
    ),
  );

  Widget _compactSegment(
    String text,
    VoidCallback onTap, {
    bool selected = false,
  }) => Expanded(
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            color: ink,
          ),
        ),
      ),
    ),
  );

  Widget _bigSearchPill() => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 850),
    child: Container(
      height: 66,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: searchBorder),
        boxShadow: _pillShadow,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _bigSearchSegment(
              flex: 3,
              label: 'What',
              child: TextField(
                controller: searchController,
                focusNode: searchFocus,
                maxLines: 1,
                onChanged: (v) => setState(() => query = v),
                style: const TextStyle(fontSize: 14, height: 1.25, color: ink),
                decoration: const InputDecoration(
                  hintText: 'Search fragrances',
                  hintStyle: TextStyle(
                    fontSize: 14,
                    height: 1.25,
                    color: muted,
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ),
            Center(child: Container(width: 1, height: 32, color: softBorder)),
            _bigSearchSegment(
              flex: 2,
              label: 'When',
              selected: occasion != 'All',
              onTap: showFilters,
              child: _segmentValue(
                occasion == 'All'
                    ? 'Any occasion'
                    : occasionLabel(occasion, english),
                occasion != 'All',
              ),
            ),
            Center(child: Container(width: 1, height: 32, color: softBorder)),
            _bigSearchSegment(
              flex: 2,
              label: 'Budget',
              selected: budget != null,
              onTap: showFilters,
              child: _segmentValue(
                budget == null ? 'Any budget' : '≤${budget! ~/ 1000},000 MMK',
                budget != null,
              ),
            ),
            Center(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () {
                    searchFocus.unfocus();
                    expandSearch();
                  },
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: const BoxDecoration(
                      color: coral,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.search_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _compactPill() => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 560),
    child: Container(
      height: 48,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: searchBorder),
        boxShadow: _pillShadow,
      ),
      child: Row(
        children: [
          _compactSegment(
            family == 'All' ? 'Any scent' : family,
            () => expandSearch(focus: true),
            selected: family != 'All',
          ),
          Container(width: 1, height: 24, color: softBorder),
          _compactSegment(
            occasion == 'All'
                ? 'Any occasion'
                : occasionLabel(occasion, english),
            showFilters,
            selected: occasion != 'All',
          ),
          Container(width: 1, height: 24, color: softBorder),
          _compactSegment(
            budget == null ? 'Any budget' : '≤${budget! ~/ 1000},000 MMK',
            showFilters,
            selected: budget != null,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => expandSearch(focus: true),
              child: Container(
                width: 34,
                height: 34,
                decoration: const BoxDecoration(
                  color: coral,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.search_rounded,
                  color: Colors.white,
                  size: 17,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  /// Desktop header that morphs smoothly with scroll: between offset 0 and
  /// 240 the categories + big search pill shrink/crossfade into Airbnb's
  /// compact pill, and scrolling back up reverses the same transition.
  Widget desktopHeader(double width) => ListenableBuilder(
    listenable: discoverController,
    builder: (context, _) {
      final offset = discoverController.hasClients
          ? discoverController.offset
          : 0.0;
      final p = tab == 0 ? (offset / 240).clamp(0.0, 1.0) : 0.0;
      return _desktopHeaderContent(width, p);
    },
  );

  Widget _desktopHeaderContent(double width, double p) {
    final pad = pagePad(width);
    // Sequential Airbnb-style choreography (never overlap everything):
    // 1) categories fade/slide out and the big pill shrinks away,
    // 2) only then does the compact pill fade/scale in at the centre.
    // Scrolling back to the top plays the same stages in reverse.
    final catOut = (p / 0.35).clamp(0.0, 1.0);
    final bigOut = (p / 0.55).clamp(0.0, 1.0);
    final compactIn = ((p - 0.45) / 0.55).clamp(0.0, 1.0);
    return Container(
      padding: EdgeInsets.fromLTRB(pad, 14, pad, 20 - 8 * p),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: softBorder)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              brand(),
              Expanded(
                child: SizedBox(
                  height: 68,
                  child: Stack(
                    children: [
                      if (catOut < 1)
                        Center(
                          child: Opacity(
                            opacity: 1 - catOut,
                            child: IgnorePointer(
                              ignoring: catOut > 0.3,
                              child: Transform.translate(
                                offset: Offset(0, -10 * catOut),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  mainAxisSize: MainAxisSize.min,
                                  children: ['All', ...categories]
                                      .map((v) => _desktopCategory(v, width))
                                      .toList(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (compactIn > 0)
                        Center(
                          child: Opacity(
                            opacity: compactIn,
                            child: IgnorePointer(
                              ignoring: compactIn < 0.5,
                              child: Transform.scale(
                                scale: 0.94 + 0.06 * compactIn,
                                child: _compactPill(),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              _headerActions(width),
            ],
          ),
          if (tab == 0 && bigOut < 1)
            ClipRect(
              child: SizedBox(
                height: 84 * (1 - bigOut),
                // OverflowBox gives the pill column its natural height
                // inside the shrinking box, so layout never overflows;
                // the ClipRect above hides the cropped part.
                child: OverflowBox(
                  maxHeight: 84,
                  alignment: Alignment.topCenter,
                  child: Opacity(
                    opacity: 1 - bigOut,
                    child: IgnorePointer(
                      ignoring: bigOut > 0.1,
                      child: Column(
                        children: [
                          const SizedBox(height: 18),
                          Center(child: _bigSearchPill()),
                        ],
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

  IconData categoryIcon(String value) => switch (value) {
    'Floral' => Icons.local_florist_outlined,
    'Fresh' => Icons.air_rounded,
    'Woody' => Icons.park_outlined,
    'Musk' => Icons.auto_awesome_outlined,
    _ => Icons.public_rounded,
  };

  Widget _mobileChip(
    String label,
    IconData icon,
    bool selected,
    VoidCallback onTap,
  ) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? ink : searchBorder,
            width: selected ? 1.5 : 1,
          ),
          boxShadow: selected
              ? const [
                  BoxShadow(
                    color: Color(0x14000000),
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: ink),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: ink,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget mobileDiscoverHeader() => Container(
    decoration: const BoxDecoration(color: Colors.white),
    padding: const EdgeInsets.only(top: 10, bottom: 12),
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Container(
            height: 56,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: searchBorder),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 2,
                  offset: Offset(0, 1),
                ),
                BoxShadow(
                  color: Color(0x0d000000),
                  blurRadius: 12,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              children: [
                const Padding(
                  padding: EdgeInsets.only(left: 20, right: 11),
                  child: Icon(Icons.search_rounded, size: 20, color: ink),
                ),
                Expanded(
                  child: TextField(
                    controller: searchController,
                    focusNode: searchFocus,
                    onChanged: (v) => setState(() => query = v),
                    style: const TextStyle(fontSize: 15, color: ink),
                    decoration: InputDecoration(
                      hintText: 'Start your search',
                      hintStyle: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: ink,
                      ),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Filters',
                  onPressed: showFilters,
                  icon: const Icon(Icons.tune_rounded, size: 20, color: ink),
                ),
                const SizedBox(width: 6),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.only(left: 16),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: ['All', ...categories]
                        .map(
                          (v) => _mobileChip(
                            v,
                            categoryIcon(v),
                            family == v,
                            () => setState(() => family = v),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _familiesRail(double pad) {
    final families = categories;
    String subtitle(String v) => switch (v) {
      'Floral' => 'Soft floral scents',
      'Fresh' => 'Fresh & clean scents',
      'Woody' => 'Warm woody scents',
      'Musk' => 'Soft clean scents',
      _ => 'Explore scents',
    };
    return SizedBox(
      height: 202,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: pad),
        itemCount: families.length,
        separatorBuilder: (_, _) => const SizedBox(width: 12),
        itemBuilder: (_, i) {
          final v = families[i];
          Perfume? item;
          for (final p in items) {
            if (p.family == v) {
              item = p;
              break;
            }
          }
          item ??= items.isEmpty ? null : items.first;
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => family = v),
            child: SizedBox(
              width: 124,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 124,
                      height: 124,
                      child: item == null
                          ? Container(
                              color: sage,
                              child: Icon(
                                categoryIcon(v),
                                color: muted,
                                size: 32,
                              ),
                            )
                          : item.images.isEmpty
                          ? scentArtwork(item)
                          : item.images.first.startsWith('http')
                          ? Image.network(
                              catalogThumbnail(item.images.first),
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => scentArtwork(item!),
                            )
                          : Image.asset(
                              item.images.first,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => scentArtwork(item!),
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    v,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: ink,
                    ),
                  ),
                  Text(
                    subtitle(v),
                    maxLines: 2,
                    style: const TextStyle(fontSize: 14, color: muted),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget discover(bool desktop) {
    final filtered =
        query.isNotEmpty ||
        family != 'All' ||
        occasion != 'All' ||
        budget != null;
    _scheduleSearch(filtered);
    final all = _remoteResults ?? results;
    final found = _remoteResults == null ? all.length : _searchTotal;
    final preferredNotes = {
      for (final perfume in items.where((p) => saved.contains(p.id)))
        for (final note in perfume.notes) note.toLowerCase(),
    };
    final recommendations = preferredNotes.isEmpty
        ? <Perfume>[]
        : all
              .where(
                (p) =>
                    !saved.contains(p.id) &&
                    p.notes.any(
                      (note) => preferredNotes.contains(note.toLowerCase()),
                    ),
              )
              .toList();
    final everyday = all
        .where((p) => p.occasion == 'Everyday' || p.occasion == 'Work / school')
        .toList();
    final evening = all.where((p) => p.occasion == 'Evening / event').toList();
    final width = MediaQuery.sizeOf(context).width;
    final pad = pagePad(width);
    final gap = desktop ? 24.0 : 16.0;
    final cardWidth = desktop
        ? (width - pad * 2 - (railCols(width) - 1) * 24) / railCols(width)
        : (width * 0.76).clamp(250.0, 330.0);
    return Column(
      children: [
        if (!desktop) mobileDiscoverHeader(),
        Expanded(
          child: RefreshIndicator(
            color: coral,
            onRefresh: refresh,
            child: ListView(
              controller: discoverController,
              children: [
                if (desktop && !filtered) const SizedBox(height: 32),
                if (!desktop && !filtered) ...[
                  const SizedBox(height: 22),
                  sectionTitle('Scent families for you', false),
                  const SizedBox(height: 14),
                  _familiesRail(pad),
                  const SizedBox(height: 26),
                ],
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      error!,
                      style: const TextStyle(color: Colors.deepOrange),
                    ),
                  ),
                if (_searchLoading) const LinearProgressIndicator(minHeight: 2),
                if (_searchError != null && _searchKey != null)
                  TextButton(
                    onPressed: () => _searchPage(
                      _searchKey!,
                      offset: _remoteResults?.length ?? 0,
                    ),
                    child: Text(_searchError!),
                  ),
                if (all.isEmpty && !_searchLoading)
                  Padding(
                    padding: EdgeInsets.fromLTRB(pad, 30, pad, 30),
                    child: empty(
                      'No results',
                      'Try changing your search or filters.',
                      () => setState(() {
                        searchController.clear();
                        query = '';
                        family = 'All';
                        occasion = 'All';
                        budget = null;
                      }),
                    ),
                  )
                else if (filtered && all.isNotEmpty) ...[
                  SizedBox(height: desktop ? 24 : 18),
                  if (desktop) ...[
                    // Photo-2 style sub-header: Filters pill + category chips.
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: pad),
                      child: Row(
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: showFilters,
                            child: Container(
                              height: 38,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: searchBorder),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.tune_rounded,
                                    size: 18,
                                    color: ink,
                                  ),
                                  SizedBox(width: 6),
                                  Text(
                                    'Filters',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: ink,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Container(width: 1, height: 24, color: searchBorder),
                          const SizedBox(width: 12),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: ['All', ...categories]
                                    .map(
                                      (v) => _mobileChip(
                                        v,
                                        categoryIcon(v),
                                        family == v,
                                        () => setState(() => family = v),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  sectionTitle(
                    desktop
                        ? (family != 'All'
                              ? '$found scents in $family'
                              : '$found scents')
                        : 'Search results · $found',
                    desktop,
                  ),
                  const SizedBox(height: 18),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: pad),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final split = desktop && width >= 1100;
                        if (!split) {
                          final tileWidth = desktop
                              ? cardWidth
                              : (constraints.maxWidth - gap) / 2;
                          return Wrap(
                            spacing: gap,
                            runSpacing: 28,
                            children: all
                                .map(
                                  (p) => SizedBox(
                                    width: tileWidth,
                                    child: card(p),
                                  ),
                                )
                                .toList(),
                          );
                        }
                        // Wide desktop: 2-column listings on the left and
                        // the pin panel on the right, like Airbnb results.
                        final rightW = (constraints.maxWidth * 0.40).clamp(
                          320.0,
                          560.0,
                        );
                        final leftW = constraints.maxWidth - rightW - 24;
                        final tileW = (leftW - 24) / 2;
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 24,
                                runSpacing: 28,
                                children: all
                                    .map(
                                      (p) => SizedBox(
                                        width: tileW,
                                        child: card(p),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ),
                            const SizedBox(width: 24),
                            SizedBox(
                              width: rightW,
                              height: 620,
                              child: _resultsPanel(all),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  if (_remoteResults != null &&
                      all.length < found &&
                      _searchKey != null)
                    Center(
                      child: OutlinedButton(
                        onPressed: _searchLoading
                            ? null
                            : () =>
                                  _searchPage(_searchKey!, offset: all.length),
                        child: const Text('Load more scents'),
                      ),
                    ),
                ] else if (!filtered) ...[
                  if (recommendations.isNotEmpty)
                    scentRail(
                      'Based on your saved notes',
                      recommendations,
                      desktop,
                      cardWidth,
                      pad,
                      gap,
                    ),
                  scentRail(
                    'Scents picked for you',
                    all,
                    desktop,
                    cardWidth,
                    pad,
                    gap,
                  ),
                  if (everyday.isNotEmpty)
                    scentRail(
                      'Office and everyday scents',
                      everyday,
                      desktop,
                      cardWidth,
                      pad,
                      gap,
                    ),
                  if (evening.isNotEmpty)
                    scentRail(
                      'Date nights and evenings',
                      evening,
                      desktop,
                      cardWidth,
                      pad,
                      gap,
                    ),
                ],
                const SizedBox(height: 4),
                if (!filtered) _quizCta(pad),
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    apiBase.isEmpty &&
                            const String.fromEnvironment('CATALOG_URL').isEmpty
                        ? 'DEMO CATALOG · Images are illustrative, not product photos.'
                        : '',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: muted, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget scentRail(
    String title,
    List<Perfume> perfumes,
    bool desktop,
    double cardWidth,
    double pad,
    double gap,
  ) => _ScentRail(
    title: title,
    perfumes: perfumes,
    desktop: desktop,
    cardWidth: cardWidth,
    pad: pad,
    gap: gap,
    cardBuilder: card,
  );

  /// Quiz entry card on the discovery page (the header sparkle/text
  /// buttons were removed, so the quiz lives here instead).
  Widget _quizCta(double pad) => Padding(
    padding: EdgeInsets.fromLTRB(pad, 2, pad, 26),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: openQuiz,
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: softBorder),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Find my scent',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.4,
                      color: ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Answer 4 questions and we will pick scents for your occasion and budget.',
                    style: TextStyle(fontSize: 14, height: 1.4, color: muted),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: openQuiz,
                    style: FilledButton.styleFrom(
                      backgroundColor: coral,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    child: const Text('Start the quiz'),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 110,
                height: 110,
                child: productionBuild
                    ? const ColoredBox(
                        color: sage,
                        child: Icon(Icons.auto_awesome_rounded, color: coral),
                      )
                    : Image.asset(
                        'assets/images/perfume-test-2.png',
                        fit: BoxFit.cover,
                      ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// Right-hand panel on wide filtered results: the first perfume's photo
  /// with tappable price/family pins (the perfume equivalent of Airbnb's
  /// map pins). Tapping a pin opens that perfume.
  Widget _resultsPanel(List<Perfume> perfumes) {
    if (perfumes.isEmpty) return const SizedBox.shrink();
    final first = perfumes.first;
    const spots = [
      (0.16, 0.16),
      (0.60, 0.12),
      (0.30, 0.40),
      (0.68, 0.46),
      (0.18, 0.64),
      (0.54, 0.76),
    ];
    Widget pin(Perfume p) {
      final avail = p.visible.where((o) => o.available).toList()
        ..sort((a, b) => a.price.compareTo(b.price));
      final cheapest = avail.isEmpty ? null : avail.first;
      return InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => open(p),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(999),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33000000),
                blurRadius: 6,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.spa_rounded, size: 12, color: coral),
              const SizedBox(width: 4),
              Text(
                p.family,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: ink,
                ),
              ),
              Text(
                cheapest != null
                    ? ' · ${fmtPrice(cheapest.price)}'
                    : ' · No sample',
                style: const TextStyle(fontSize: 12, color: muted),
              ),
            ],
          ),
        ),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        color: sage,
        child: LayoutBuilder(
          builder: (context, c) {
            final w = c.maxWidth;
            final h = c.maxHeight;
            return Stack(
              fit: StackFit.expand,
              children: [
                if (first.images.isNotEmpty)
                  first.images.first.startsWith('http')
                      ? Image.network(
                          first.images.first,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => scentArtwork(first),
                        )
                      : Image.asset(
                          first.images.first,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => scentArtwork(first),
                        )
                else
                  scentArtwork(first),
                const Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 90,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0x40000000)],
                      ),
                    ),
                  ),
                ),
                for (var i = 0; i < perfumes.length; i++)
                  Positioned(
                    left: (spots[i % spots.length].$1 * w).clamp(
                      8.0,
                      (w - 150).clamp(8.0, double.infinity),
                    ),
                    top: spots[i % spots.length].$2 * h,
                    child: pin(perfumes[i]),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget sectionTitle(String title, bool desktop, {VoidCallback? next}) {
    final pad = pagePad(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: pad),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.4,
                color: ink,
              ),
            ),
          ),
          if (next != null) ...[
            const SizedBox(width: 8),
            circleNavButton(Icons.arrow_forward_rounded, next, true),
          ],
        ],
      ),
    );
  }

  void showFilters() {
    var nextOccasion = occasion;
    int? nextBudget = budget;
    showModalBottomSheet<void>(
      context: navKey.currentContext!,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, updateSheet) {
          // Live preview count so the user knows what the filters return.
          final previewCount = items
              .where(
                (p) =>
                    '${p.brand} ${p.name}'.toLowerCase().contains(
                      query.toLowerCase(),
                    ) &&
                    (family == 'All' || p.family == family) &&
                    (nextOccasion == 'All' || p.occasion == nextOccasion) &&
                    (nextBudget == null || p.affordable(nextBudget!)),
              )
              .length;
          Widget pill(String label, bool selected, VoidCallback onTap) =>
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: onTap,
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: selected ? ink : Colors.white,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: selected ? ink : searchBorder),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: selected ? Colors.white : ink,
                    ),
                  ),
                ),
              );
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 10, 24, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(sheetContext),
                        icon: const Icon(Icons.close_rounded, color: ink),
                      ),
                      Expanded(
                        child: Text(
                          'Filters',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                            color: ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 48),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Occasion',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                      color: ink,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children:
                        ['All', 'Everyday', 'Work / school', 'Evening / event']
                            .map(
                              (v) => pill(
                                v == 'All' ? 'All' : occasionLabel(v, english),
                                nextOccasion == v,
                                () => updateSheet(() => nextOccasion = v),
                              ),
                            )
                            .toList(),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Sample budget',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                      color: ink,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [null, 10000, 20000, 50000]
                        .map(
                          (v) => pill(
                            v == null ? 'All' : '≤${v ~/ 1000},000 MMK',
                            nextBudget == v,
                            () => updateSheet(() => nextBudget = v),
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: 28),
                  Row(
                    children: [
                      Flexible(
                        child: TextButton(
                          onPressed: () => updateSheet(() {
                            nextOccasion = 'All';
                            nextBudget = null;
                          }),
                          child: Text(
                            'Clear all',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: ink,
                              fontWeight: FontWeight.w600,
                              decoration: TextDecoration.underline,
                            ),
                          ),
                        ),
                      ),
                      const Spacer(),
                      Flexible(
                        child: FilledButton(
                          onPressed: () {
                            setState(() {
                              occasion = nextOccasion;
                              budget = nextBudget;
                            });
                            Navigator.pop(sheetContext);
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: ink,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            textStyle: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                          child: Text(
                            previewCount == 1
                                ? 'Show 1 result'
                                : 'Show $previewCount results',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget card(Perfume p) {
    final available = p.visible.where((o) => o.available).toList()
      ..sort((a, b) => a.price.compareTo(b.price));
    final cheapest = available.isEmpty ? null : available.first;
    return _PerfumeCard(
      p: p,
      saved: saved.contains(p.id),
      cheapestPrice: cheapest?.price,
      occasionText: occasionLabel(p.occasion, english),
      onTap: () => open(p),
      onSave: () => save(p.id),
      artwork: scentArtwork,
    );
  }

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
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          height: 240,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (productionBuild)
                const ColoredBox(
                  color: sage,
                  child: Icon(
                    Icons.auto_awesome_rounded,
                    size: 42,
                    color: coral,
                  ),
                )
              else
                Image.asset(
                  'assets/images/perfume-test-2.png',
                  fit: BoxFit.cover,
                ),
              const Align(
                alignment: Alignment.bottomRight,
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: CircleAvatar(
                    backgroundColor: Colors.white,
                    child: Icon(Icons.auto_awesome, color: ink),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 22),
      const Text(
        'Find my scent',
        style: TextStyle(
          fontSize: 26,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.5,
          color: ink,
        ),
      ),
      const SizedBox(height: 10),
      Text(
        'Tell us where you will wear it, what you like, what you avoid, and your budget.',
        style: const TextStyle(height: 1.5, fontSize: 16, color: muted),
      ),
      const SizedBox(height: 28),
      primary('Start the quiz', openQuiz),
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
          'Saved scents',
          style: const TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.5,
            color: ink,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Keep private notes after trying a scent.',
          style: const TextStyle(color: muted, fontSize: 16),
        ),
        const SizedBox(height: 22),
        if (list.isEmpty)
          empty(
            'Nothing saved yet',
            'Tap the heart on a perfume to save it.',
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
                                  'Note: ${notes[p.id]}',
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

  Widget _accountRow(
    IconData icon,
    String title,
    String sub,
    VoidCallback onTap,
  ) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
      child: Row(
        children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: sage,
            child: Icon(icon, size: 20, color: ink),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
                Text(sub, style: const TextStyle(fontSize: 13, color: muted)),
              ],
            ),
          ),
          const Icon(Icons.chevron_right_rounded, color: muted),
        ],
      ),
    ),
  );

  Widget _aboutText(String title, String body) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: ink,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          body,
          style: const TextStyle(height: 1.5, color: muted, fontSize: 15),
        ),
      ],
    ),
  );

  Widget about() {
    final displayName = accountUser?['name'] as String? ?? 'Guest user';
    final displayEmail = accountUser?['email'] as String? ?? '';
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        header(),
        const SizedBox(height: 32),
        const Text(
          'Account',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.5,
            color: ink,
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            CircleAvatar(
              radius: 28,
              backgroundColor: accountUser == null
                  ? const Color(0xff6a6a6a)
                  : sage,
              child: accountUser == null
                  ? const Icon(
                      Icons.person_rounded,
                      size: 28,
                      color: Colors.white,
                    )
                  : Text(
                      displayName.isEmpty ? 'G' : displayName[0].toUpperCase(),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: coral,
                      ),
                    ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayName,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      color: ink,
                    ),
                  ),
                  Text(
                    accountUser == null
                        ? 'Log in to sync requests and wishlist'
                        : displayEmail,
                    style: const TextStyle(fontSize: 14, color: muted),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Divider(height: 1, thickness: 1, color: softBorder),
        _accountRow(
          Icons.receipt_long_outlined,
          'My sample requests',
          'Track your sample requests',
          _openMyRequests,
        ),
        if (accountUser == null)
          _accountRow(
            Icons.person_outline_rounded,
            'Log in / Sign up',
            'Sync across devices',
            openAuth,
          ),
        if (accountUser != null && apiBase.isNotEmpty)
          _accountRow(Icons.stars_outlined, 'Loyalty', 'See your completed samples', () {
            final context = navKey.currentContext;
            if (context == null) return;
            showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Loyalty progress'),
                content: FutureBuilder(
                  future: loyaltyProgress(),
                  builder: (context, snapshot) => Text(
                    snapshot.hasError
                        ? 'Could not load your progress.'
                        : snapshot.hasData
                        ? [
                            "${snapshot.data!['completed_samples']} completed samples",
                            for (final shop
                                in snapshot.data!['balances'] as List)
                              "${shop['shop']} · ${shop['credits']} credits · ${shop['discount']} MMK each",
                          ].join('\n')
                        : 'Loading…',
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'),
                  ),
                ],
              ),
            );
          }),
        for (final privacy in [true, false])
          _accountRow(
            Icons.description_outlined,
            privacy ? 'Privacy Policy' : 'Terms of Service',
            '',
            () => navKey.currentState!.push(
              MaterialPageRoute(builder: (_) => LegalPage(privacy: privacy)),
            ),
          ),
        if (apiBase.isNotEmpty && accountUser != null)
          _accountRow(
            Icons.lock_outline,
            'Change password',
            'Update your account password',
            () async {
              final ctx = navKey.currentContext;
              if (ctx != null && await showChangePassword(ctx) && mounted) {
                setState(() => accountUser = null);
                openAuth();
              }
            },
          ),
        if (apiBase.isNotEmpty && accountUser != null)
          _accountRow(
            Icons.delete_outline,
            'Delete account',
            'Remove your account and data',
            () async {
              final ctx = navKey.currentContext;
              if (ctx != null && await confirmAccountDeletion(ctx) && mounted) {
                setState(() {
                  accountUser = null;
                  saved.clear();
                  notes.clear();
                });
              }
            },
          ),
        if (accountUser?['role'] == 'admin')
          _accountRow(
            Icons.admin_panel_settings_outlined,
            'Scently admin',
            'Shop approvals, catalog, requests and reviews',
            () => navKey.currentState!.push(
              MaterialPageRoute(builder: (_) => const ReleaseAdminPage()),
            ),
          ),
        if (accountUser != null)
          _accountRow(Icons.logout_rounded, 'Log out', displayEmail, () async {
            await clearAuth();
            if (mounted) setState(() => accountUser = null);
          }),
        _accountRow(
          Icons.storefront_outlined,
          'Shop dashboard',
          'Manage sample requests for your shop',
          _openShopDashboard,
        ),
        if (!productionBuild)
          _accountRow(
            Icons.settings_outlined,
            'Admin demo',
            'Categories and quiz wording (local demo)',
            () => navKey.currentState!.push(
              MaterialPageRoute(
                builder: (_) => AdminPage(
                  english: english,
                  categories: categories,
                  questionsMm: questionsMm,
                  questionsEn: questionsEn,
                  onCategories: (value) => setState(() {
                    categories = value;
                    if (!categories.contains(family)) family = 'All';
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
        const Divider(height: 1, thickness: 1, color: softBorder),
        _aboutText(
          'Scently',
          'Scently helps you discover perfumes and sample offers.',
        ),
        _aboutText(
          'Privacy',
          apiBase.isNotEmpty
              ? 'Requests, wishlist and reviews sync securely to your account (or this device as a guest). Private tasting notes stay on this device.'
              : 'Your wishlist and private tasting notes stay on this device.',
        ),
        _aboutText(
          'Purchases',
          'Partner shops handle inquiries, payment and delivery.',
        ),
        if (apiBase.isEmpty &&
            const String.fromEnvironment('CATALOG_URL').isEmpty)
          _aboutText(
            'Demo status',
            'The bundled catalog has no verified sample offers.',
          ),
      ],
    );
  }
}

/// Round ‹ › pager button used beside rail titles, as on Airbnb.
Widget circleNavButton(IconData icon, VoidCallback? onTap, bool enabled) =>
    Material(
      color: Colors.white,
      elevation: enabled ? 2 : 0,
      shadowColor: const Color(0x14000000),
      shape: const CircleBorder(side: BorderSide(color: searchBorder)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 32,
          height: 32,
          child: Icon(
            icon,
            size: 18,
            color: enabled ? ink : const Color(0xffb0b0b0),
          ),
        ),
      ),
    );

/// One horizontal Airbnb-style rail: "Title →" heading, ‹ › buttons on
/// desktop (a single → button on phone) and square listing cards.
class _ScentRail extends StatefulWidget {
  final String title;
  final List<Perfume> perfumes;
  final bool desktop;
  final double cardWidth, pad, gap;
  final Widget Function(Perfume) cardBuilder;
  const _ScentRail({
    required this.title,
    required this.perfumes,
    required this.desktop,
    required this.cardWidth,
    required this.pad,
    required this.gap,
    required this.cardBuilder,
  });
  @override
  State<_ScentRail> createState() => _ScentRailState();
}

class _ScentRailState extends State<_ScentRail> {
  final controller = ScrollController();
  bool _canBack = false, _canFwd = false;

  @override
  void initState() {
    super.initState();
    controller.addListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  void _update() {
    if (!mounted || !controller.hasClients) return;
    final pos = controller.position;
    final back = pos.pixels > 4;
    final fwd = pos.pixels < pos.maxScrollExtent - 4;
    if (back != _canBack || fwd != _canFwd) {
      setState(() {
        _canBack = back;
        _canFwd = fwd;
      });
    }
  }

  @override
  void dispose() {
    controller.removeListener(_update);
    controller.dispose();
    super.dispose();
  }

  void _scroll(double direction) {
    if (!controller.hasClients) return;
    final pos = controller.position;
    controller.animateTo(
      (pos.pixels + direction * pos.viewportDimension * 0.85).clamp(
        0.0,
        pos.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
    return Padding(
      padding: EdgeInsets.only(bottom: widget.desktop ? 34 : 28),
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: widget.pad),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: _canFwd ? () => _scroll(1) : null,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.4,
                              color: ink,
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        const Icon(
                          Icons.arrow_forward_rounded,
                          size: 20,
                          color: ink,
                        ),
                      ],
                    ),
                  ),
                ),
                if (widget.desktop) ...[
                  circleNavButton(
                    Icons.chevron_left_rounded,
                    _canBack ? () => _scroll(-1) : null,
                    _canBack,
                  ),
                  const SizedBox(width: 8),
                  circleNavButton(
                    Icons.chevron_right_rounded,
                    _canFwd ? () => _scroll(1) : null,
                    _canFwd,
                  ),
                ] else if (_canFwd)
                  circleNavButton(
                    Icons.arrow_forward_rounded,
                    () => _scroll(1),
                    true,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: widget.cardWidth + 96,
            child: ListView.separated(
              controller: controller,
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: widget.pad),
              itemCount: widget.perfumes.length,
              separatorBuilder: (_, _) => SizedBox(width: widget.gap),
              itemBuilder: (_, i) => SizedBox(
                width: widget.cardWidth,
                child: widget.cardBuilder(widget.perfumes[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String fmtPrice(int price) {
  final digits = '$price';
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return buffer.toString();
}

InputDecoration field(String hint, IconData? icon) => InputDecoration(
  hintText: hint,
  hintStyle: const TextStyle(color: muted),
  prefixIcon: icon == null ? null : Icon(icon),
  filled: true,
  fillColor: Colors.white,
  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
  border: OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: const BorderSide(color: searchBorder),
  ),
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: const BorderSide(color: searchBorder),
  ),
  focusedBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: const BorderSide(color: ink, width: 1.5),
  ),
);
Widget primary(String text, VoidCallback action) => SizedBox(
  width: double.infinity,
  height: 48,
  child: FilledButton(
    onPressed: action,
    style: FilledButton.styleFrom(
      backgroundColor: coral,
      foregroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
    ),
    child: Text(text),
  ),
);
Widget empty(String title, String body, VoidCallback action) => Container(
  padding: const EdgeInsets.all(28),
  decoration: BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: softBorder),
  ),
  child: Column(
    children: [
      const Icon(Icons.search_rounded, color: muted, size: 36),
      const SizedBox(height: 12),
      Text(
        title,
        style: const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 18,
          color: ink,
        ),
      ),
      const SizedBox(height: 6),
      Text(
        body,
        textAlign: TextAlign.center,
        style: const TextStyle(color: muted, height: 1.5),
      ),
      TextButton(
        onPressed: action,
        style: TextButton.styleFrom(
          foregroundColor: ink,
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            decoration: TextDecoration.underline,
          ),
        ),
        child: Text('Reset'),
      ),
    ],
  ),
);

/// Airbnb-style listing card: swipeable photo carousel with dots and
/// hover arrows on desktop, family pill, dark heart, 3-line text.
class _PerfumeCard extends StatefulWidget {
  final Perfume p;
  final bool saved;
  final int? cheapestPrice;
  final String occasionText;
  final VoidCallback onTap;
  final VoidCallback onSave;
  final Widget Function(Perfume) artwork;
  const _PerfumeCard({
    required this.p,
    required this.saved,
    required this.cheapestPrice,
    required this.occasionText,
    required this.onTap,
    required this.onSave,
    required this.artwork,
  });
  @override
  State<_PerfumeCard> createState() => _PerfumeCardState();
}

class _PerfumeCardState extends State<_PerfumeCard> {
  final _pc = PageController();
  int _idx = 0;
  bool _hover = false;
  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  void _go(int dir) {
    final next = (_idx + dir).clamp(0, widget.p.images.length - 1);
    _pc.animateToPage(
      next,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    return MouseRegion(
      onEnter: (_) {
        if (!_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (_hover) setState(() => _hover = false);
      },
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: widget.onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (p.images.isEmpty)
                      widget.artwork(p)
                    else
                      PageView.builder(
                        controller: _pc,
                        onPageChanged: (i) => setState(() => _idx = i),
                        itemCount: p.images.length,
                        itemBuilder: (_, i) => p.images[i].startsWith('http')
                            ? Image.network(
                                p.images[i],
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => widget.artwork(p),
                              )
                            : Image.asset(
                                p.images[i],
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => widget.artwork(p),
                              ),
                      ),
                    Positioned(
                      top: 12,
                      left: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x2e000000),
                              blurRadius: 4,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                        child: Text(
                          p.family,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: ink,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 10,
                      right: 10,
                      child: Tooltip(
                        message: widget.saved
                            ? 'Remove from saved'
                            : 'Save scent',
                        child: GestureDetector(
                          onTap: widget.onSave,
                          child: SizedBox(
                            width: 32,
                            height: 32,
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                const Icon(
                                  Icons.favorite_rounded,
                                  size: 28,
                                  color: Colors.white,
                                ),
                                Icon(
                                  Icons.favorite_rounded,
                                  size: 23,
                                  color: widget.saved ? coral : ink,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (p.images.length > 1)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 10,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: List.generate(
                            p.images.length,
                            (i) => Container(
                              margin: const EdgeInsets.symmetric(horizontal: 2),
                              width: i == _idx ? 14 : 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: i == _idx
                                    ? Colors.white
                                    : Colors.white.withValues(alpha: .65),
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x40000000),
                                    blurRadius: 3,
                                    offset: Offset(0, 1),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (_hover && p.images.length > 1) ...[
                      Positioned(
                        left: 8,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: circleNavButton(
                            Icons.chevron_left_rounded,
                            _idx > 0 ? () => _go(-1) : null,
                            _idx > 0,
                          ),
                        ),
                      ),
                      Positioned(
                        right: 8,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: circleNavButton(
                            Icons.chevron_right_rounded,
                            _idx < p.images.length - 1 ? () => _go(1) : null,
                            _idx < p.images.length - 1,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 78,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                      color: ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    p.brand,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.3,
                      color: muted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  RichText(
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    text: TextSpan(
                      children: [
                        TextSpan(
                          text: widget.cheapestPrice != null
                              ? 'From ${fmtPrice(widget.cheapestPrice!)} MMK'
                              : widget.occasionText,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            color: ink,
                          ),
                        ),
                        TextSpan(
                          text: widget.cheapestPrice != null
                              ? ' · sample'
                              : ' · No sample yet',
                          style: const TextStyle(
                            fontSize: 14,
                            height: 1.3,
                            color: muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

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
  final ValueChanged<int>? onGoTab;
  final VoidCallback? onOpenFilters;
  final List<Perfume> allPerfumes;
  final ValueChanged<Perfume>? onOpenPerfume;
  final ValueChanged<String>? onSearchFamily;
  final VoidCallback? onLogin;
  const Detail({
    super.key,
    required this.p,
    required this.english,
    required this.isSaved,
    required this.initialNote,
    required this.onSave,
    required this.onNote,
    required this.allPerfumes,
    this.onGoTab,
    this.onOpenFilters,
    this.onOpenPerfume,
    this.onSearchFamily,
    this.onLogin,
  });
  @override
  State<Detail> createState() => _DetailState();
}

class _DetailState extends State<Detail> {
  late bool saved = widget.isSaved;
  late final controller = TextEditingController(text: widget.initialNote);
  final _pageController = PageController();
  final _detailScroll = ScrollController();
  int _page = 0;
  @override
  void dispose() {
    _pageController.dispose();
    _detailScroll.dispose();
    controller.dispose();
    super.dispose();
  }

  void toggleSave() {
    widget.onSave();
    setState(() => saved = !saved);
  }

  bool canRequest(Offer offer) => apiBase.isNotEmpty && offer.id.isNotEmpty;

  Future<void> openOffer(Offer offer) async {
    if (!canRequest(offer)) {
      await contact(offer);
      return;
    }
    final perfume = widget.p;
    final sent = await requestSample(
      context,
      perfumeId: perfume.id,
      offerId: offer.id,
      perfume: perfume.name,
      shop: offer.shop,
      size: offer.size,
      price: offer.price,
    );
    if (sent == true && mounted) {
      Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const SampleRequestsPage()));
    }
  }

  Future<void> contact(Offer o) async {
    final uri = Uri.tryParse(o.contact);
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    await Clipboard.setData(ClipboardData(text: o.contact));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Shop contact copied.')));
    }
  }

  void shareScent() {
    final p = widget.p;
    Clipboard.setData(ClipboardData(text: '${p.brand} ${p.name} · Scently'));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Copied to clipboard')));
  }

  void openViewer(int index) {
    final p = widget.p;
    if (p.images.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _PhotoViewer(images: p.images, initialIndex: index),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    final desktop = MediaQuery.sizeOf(context).width >= 1100;
    final avail = p.visible.where((o) => o.available).toList()
      ..sort((a, b) => a.price.compareTo(b.price));
    final cheapestOffer = avail.isEmpty ? null : avail.first;

    Widget photoImage(String src, {Alignment alignment = Alignment.center}) =>
        src.startsWith('http')
        ? Image.network(
            src,
            fit: BoxFit.cover,
            alignment: alignment,
            errorBuilder: (_, _, _) => Container(
              color: sage,
              child: Center(child: Bottle(p.color, 200)),
            ),
          )
        : Image.asset(
            src,
            fit: BoxFit.cover,
            alignment: alignment,
            errorBuilder: (_, _, _) => Container(
              color: sage,
              child: Center(child: Bottle(p.color, 200)),
            ),
          );

    Widget heading(String s) => Text(
      s,
      style: const TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        color: ink,
      ),
    );
    Widget divider() => const Padding(
      padding: EdgeInsets.symmetric(vertical: 20),
      child: Divider(height: 1, thickness: 1, color: softBorder),
    );
    Widget summaryRow(IconData icon, String title, String sub) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Icon(icon, size: 26, color: ink),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                    color: ink,
                  ),
                ),
                Text(
                  sub,
                  style: const TextStyle(
                    fontSize: 14,
                    height: 1.3,
                    color: muted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    // ---- Airbnb mobile-app style photo carousel (full bleed) ----
    Widget overlayCircle(VoidCallback onTap, Widget child, String tip) =>
        Tooltip(
          message: tip,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .95),
                shape: BoxShape.circle,
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x33000000),
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: child,
            ),
          ),
        );
    // Cap the carousel height on tablets so the photo doesn't eat the
    // whole screen (width-based square would be ~1000px tall there).
    final carouselHeight = (MediaQuery.sizeOf(context).width * 0.92).clamp(
      280.0,
      560.0,
    );
    Widget mobileCarousel() => SizedBox(
      height: carouselHeight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (p.images.isEmpty)
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [p.color, Color.lerp(p.color, Colors.white, .62)!],
                ),
              ),
              child: Center(child: Bottle(p.color, 300)),
            )
          else
            GestureDetector(
              onTap: () => openViewer(_page),
              child: PageView.builder(
                controller: _pageController,
                onPageChanged: (i) => setState(() => _page = i),
                itemCount: p.images.length,
                itemBuilder: (_, index) => photoImage(p.images[index]),
              ),
            ),
          Positioned(
            top: 14,
            left: 14,
            child: overlayCircle(
              () => Navigator.pop(context),
              const Icon(Icons.arrow_back_rounded, size: 18, color: ink),
              'Back',
            ),
          ),
          Positioned(
            top: 14,
            right: 14,
            child: Row(
              children: [
                overlayCircle(
                  shareScent,
                  const Icon(Icons.share_outlined, size: 18, color: ink),
                  'Share',
                ),
                const SizedBox(width: 10),
                overlayCircle(
                  toggleSave,
                  Icon(
                    saved ? Icons.favorite : Icons.favorite_border,
                    size: 19,
                    color: saved ? coral : ink,
                  ),
                  saved ? 'Remove from saved' : 'Save scent',
                ),
              ],
            ),
          ),
          if (p.images.length > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 12,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(
                  p.images.length,
                  (i) => Container(
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    width: i == _page ? 18 : 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: i == _page
                          ? Colors.white
                          : Colors.white.withValues(alpha: .65),
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x40000000),
                          blurRadius: 3,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (p.images.length > 1)
            Positioned(
              right: 12,
              bottom: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .55),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${_page + 1} / ${p.images.length}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    // ---- Airbnb web style photo grid (desktop) ----
    Widget photoGrid() {
      if (p.images.isEmpty) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Container(
            height: 520,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [p.color, Color.lerp(p.color, Colors.white, .62)!],
              ),
            ),
            child: Center(child: Bottle(p.color, 320)),
          ),
        );
      }
      // Slight top bias so the bottle cap survives the wide crop.
      Widget tile(int i) => InkWell(
        onTap: () => openViewer(i),
        child: photoImage(p.images[i], alignment: const Alignment(0, -0.2)),
      );
      if (p.images.length == 1) {
        // Fill the full content width like Airbnb's grid (Expanded gives
        // the tile a tight width; a bare Image would shrink to a square).
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: 520,
            child: Row(children: [Expanded(child: tile(0))]),
          ),
        );
      }
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          height: 520,
          child: Row(
            children: [
              Expanded(flex: 2, child: tile(0)),
              const SizedBox(width: 8),
              Expanded(
                flex: 1,
                child: p.images.length == 2
                    ? tile(1)
                    : Column(
                        children: [
                          Expanded(child: tile(1)),
                          const SizedBox(height: 8),
                          Expanded(child: tile(2)),
                        ],
                      ),
              ),
            ],
          ),
        ),
      );
    }

    Widget subSeg(String text, VoidCallback? onTap) => InkWell(
      onTap: onTap,
      child: Text(
        text,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: ink,
          decoration: onTap != null ? TextDecoration.underline : null,
        ),
      ),
    );
    Widget subRow() => Wrap(
      spacing: 0,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Icon(Icons.spa_rounded, size: 14, color: coral),
        const SizedBox(width: 4),
        subSeg(p.family, () => widget.onSearchFamily?.call(p.family)),
        const Text(' · ', style: TextStyle(color: muted)),
        subSeg(
          occasionLabel(p.occasion, widget.english),
          () => widget.onOpenFilters?.call(),
        ),
        const Text(' · ', style: TextStyle(color: muted)),
        subSeg(
          cheapestOffer != null ? 'Sample available' : 'No sample yet',
          () => widget.onOpenFilters?.call(),
        ),
      ],
    );
    Widget hostRow() => Row(
      children: [
        CircleAvatar(
          radius: 26,
          backgroundColor: sage,
          child: Icon(Icons.spa_rounded, size: 26, color: coral),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${p.family} scent by ${p.brand}',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: ink,
                ),
              ),
              Text(
                '${occasionLabel(p.occasion, widget.english)} · ${p.notes.length} notes',
                style: const TextStyle(fontSize: 14, color: muted),
              ),
            ],
          ),
        ),
      ],
    );
    Widget highlights() => Column(
      children: [
        summaryRow(Icons.spa_outlined, p.family, 'Scent family'),
        summaryRow(
          Icons.schedule_rounded,
          occasionLabel(p.occasion, widget.english),
          'Best for',
        ),
        summaryRow(
          Icons.liquor_outlined,
          p.notes.isEmpty ? '—' : p.notes.join(' · '),
          'Scent notes',
        ),
        summaryRow(
          Icons.storefront_outlined,
          cheapestOffer != null ? 'Sample available' : 'No sample offer yet',
          cheapestOffer != null
              ? 'From ${fmtPrice(cheapestOffer.price)} MMK · ${cheapestOffer.shop}'
              : 'Verified shops will appear here',
        ),
      ],
    );
    Widget notesGrid() => LayoutBuilder(
      builder: (context, c) {
        final twoCol = c.maxWidth >= 520;
        final tileW = twoCol ? (c.maxWidth - 32) / 2 : c.maxWidth;
        return Wrap(
          spacing: 32,
          children: p.notes
              .map(
                (n) => SizedBox(
                  width: tileW,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.local_florist_outlined,
                          size: 22,
                          color: ink,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            n,
                            style: const TextStyle(fontSize: 16, color: ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
              .toList(),
        );
      },
    );

    // ---- Other perfumes (same family first), choose in place ----
    final others = [
      ...widget.allPerfumes.where((x) => x.id != p.id && x.family == p.family),
      ...widget.allPerfumes.where((x) => x.id != p.id && x.family != p.family),
    ];
    Widget otherCard(Perfume o) {
      final oAvail = o.visible.where((x) => x.available).toList();
      return InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => widget.onOpenPerfume?.call(o),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: softBorder),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 92,
                  height: 92,
                  child: o.images.isEmpty
                      ? Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                o.color,
                                Color.lerp(o.color, Colors.white, .62)!,
                              ],
                            ),
                          ),
                          child: Center(child: Bottle(o.color, 76)),
                        )
                      : o.images.first.startsWith('http')
                      ? Image.network(
                          o.images.first,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) =>
                              Center(child: Bottle(o.color, 76)),
                        )
                      : Image.asset(
                          o.images.first,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) =>
                              Center(child: Bottle(o.color, 76)),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      o.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                        color: ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      o.brand,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.15,
                        color: muted,
                      ),
                    ),
                    Text(
                      '${o.family} · ${occasionLabel(o.occasion, widget.english)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.15,
                        color: muted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      oAvail.isNotEmpty ? 'Sample available' : 'No sample yet',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                        color: ink,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: muted),
            ],
          ),
        ),
      );
    }

    Widget moreScentsSection() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        heading('More scents nearby'),
        const SizedBox(height: 6),
        const Text(
          'Choose another scent here — no need to go back.',
          style: TextStyle(fontSize: 14, color: muted),
        ),
        const SizedBox(height: 14),
        if (desktop)
          LayoutBuilder(
            builder: (context, c) {
              final tileW = (c.maxWidth - 12) / 2;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: others
                    .take(6)
                    .map((o) => SizedBox(width: tileW, child: otherCard(o)))
                    .toList(),
              );
            },
          )
        else
          SizedBox(
            height: 118,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: others.take(6).length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (_, i) =>
                  SizedBox(width: 300, child: otherCard(others[i])),
            ),
          ),
      ],
    );

    Widget sections() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        hostRow(),
        divider(),
        highlights(),
        divider(),
        heading('About this scent'),
        const SizedBox(height: 10),
        Text(
          p.descriptionEn,
          style: const TextStyle(height: 1.6, fontSize: 16, color: ink),
        ),
        divider(),
        heading('What this scent offers'),
        const SizedBox(height: 6),
        notesGrid(),
        divider(),
        heading('Shops with samples'),
        const SizedBox(height: 12),
        if (p.visible.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: softBorder),
            ),
            child: const Row(
              children: [
                Icon(Icons.storefront_outlined, size: 28, color: muted),
                SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'No verified sample offers yet',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: ink,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Verified shops will appear here soon.',
                        style: TextStyle(fontSize: 14, color: muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ...p.visible.map(
          (o) => Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: softBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  o.verified ? '${o.shop} · Verified shop' : o.shop,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${o.size} · ${o.price} MMK · ${o.available ? (o.stock == null ? 'Available' : '${o.stock} left') : 'Unavailable'}',
                  style: const TextStyle(color: muted, fontSize: 14),
                ),
                Text(
                  'Last confirmed: ${o.confirmed}',
                  style: const TextStyle(fontSize: 12, color: muted),
                ),
                if (o.shopStats case final stats?)
                  Text(
                    [
                      "${stats['completed']} completed",
                      if (stats['response_rate'] != null)
                        "${stats['response_rate']}% response rate",
                      if (stats['response_hours'] != null)
                        "${stats['response_hours']} h avg. response",
                    ].join(' · '),
                    style: const TextStyle(fontSize: 12, color: muted),
                  ),
                if (o.available && (canRequest(o) || o.contact.isNotEmpty))
                  TextButton.icon(
                    onPressed: () => openOffer(o),
                    style: TextButton.styleFrom(
                      foregroundColor: ink,
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.w600,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: Text(
                      canRequest(o)
                          ? 'Request sample'
                          : 'Contact via ${o.channel}',
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (apiBase.isNotEmpty) ...[
          divider(),
          heading('Reviews'),
          const SizedBox(height: 12),
          PerfumeReviewsSection(
            perfumeId: p.id,
            canRequestSample:
                cheapestOffer != null && canRequest(cheapestOffer),
            onRequestSample: cheapestOffer != null
                ? () => openOffer(cheapestOffer)
                : null,
          ),
        ],
        divider(),
        heading('Private tasting note'),
        const SizedBox(height: 10),
        TextField(
          controller: controller,
          maxLines: 4,
          decoration: field('Write how it smelled on you…', null),
        ),
        const SizedBox(height: 10),
        primary('Save note', () {
          widget.onNote(controller.text);
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Note saved.')));
        }),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              controller.clear();
              widget.onNote('');
            },
            style: TextButton.styleFrom(
              foregroundColor: ink,
              padding: EdgeInsets.zero,
              textStyle: const TextStyle(
                fontWeight: FontWeight.w600,
                decoration: TextDecoration.underline,
              ),
            ),
            child: const Text('Delete note'),
          ),
        ),
      ],
    );

    // ---- Desktop reserve-style card (sticky right column) ----
    Widget reserveField(String label, String value, VoidCallback onTap) =>
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                    letterSpacing: 0.5,
                    color: ink,
                  ),
                ),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    height: 1.15,
                    color: ink,
                  ),
                ),
              ],
            ),
          ),
        );
    Widget reserveCard() => Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: softBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  cheapestOffer != null
                      ? 'From ${fmtPrice(cheapestOffer.price)} MMK'
                      : 'No sample yet',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: ink,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  cheapestOffer != null ? 'sample' : 'verified soon',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, color: muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: searchBorder),
            ),
            child: Column(
              children: [
                reserveField(
                  'OCCASION',
                  occasionLabel(p.occasion, widget.english),
                  () => widget.onOpenFilters?.call(),
                ),
                const Divider(height: 1, thickness: 1, color: searchBorder),
                Row(
                  children: [
                    Expanded(
                      child: reserveField(
                        'FAMILY',
                        p.family,
                        () => widget.onSearchFamily?.call(p.family),
                      ),
                    ),
                    Container(width: 1, height: 56, color: searchBorder),
                    Expanded(
                      child: reserveField(
                        'NOTES',
                        p.notes.join(' · '),
                        () => widget.onOpenFilters?.call(),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton(
              onPressed: cheapestOffer != null
                  ? () => openOffer(cheapestOffer)
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: coral,
                foregroundColor: Colors.white,
                disabledBackgroundColor: hoverGrey,
                disabledForegroundColor: muted,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                textStyle: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: Text(
                cheapestOffer == null
                    ? 'No sample offers yet'
                    : canRequest(cheapestOffer)
                    ? 'Request sample'
                    : 'Contact shop',
              ),
            ),
          ),
          const SizedBox(height: 10),
          Center(
            child: Text(
              cheapestOffer != null
                  ? 'Offered by ${cheapestOffer.shop}'
                  : 'Verified shops will appear here',
              style: const TextStyle(fontSize: 13, height: 1.15, color: muted),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              const Text('Family', style: TextStyle(color: muted)),
              const Spacer(),
              Flexible(
                child: Text(
                  p.family,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Text('Best for', style: TextStyle(color: muted)),
              const Spacer(),
              Flexible(
                child: Text(
                  occasionLabel(p.occasion, widget.english),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Notes', style: TextStyle(color: muted)),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  p.notes.join(', '),
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    // ---- Desktop Airbnb header (logo | search/filter pill | account) ----
    Widget detailSegment(String text, VoidCallback onTap) => Expanded(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: ink,
            ),
          ),
        ),
      ),
    );
    Widget profileMenu() => PopupMenuButton<String>(
      tooltip: 'Account',
      color: Colors.white,
      offset: const Offset(0, 52),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: softBorder),
      ),
      onSelected: (v) {
        if (v == 'saved') widget.onGoTab?.call(2);
        if (v == 'about') widget.onGoTab?.call(3);
        if (v == 'login') widget.onLogin?.call();
      },
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 5, 6, 5),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: searchBorder),
          boxShadow: const [
            BoxShadow(
              color: Color(0x14000000),
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu_rounded, size: 16, color: ink),
            SizedBox(width: 8),
            CircleAvatar(
              radius: 15,
              backgroundColor: Color(0xff6a6a6a),
              child: Icon(Icons.person_rounded, size: 18, color: Colors.white),
            ),
          ],
        ),
      ),
      itemBuilder: (_) => [
        const PopupMenuItem(
          enabled: false,
          child: Row(
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: Color(0xff6a6a6a),
                child: Icon(
                  Icons.person_rounded,
                  size: 24,
                  color: Colors.white,
                ),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Guest user',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: ink,
                      ),
                    ),
                    Text(
                      'Local demo account',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const PopupMenuDivider(),
        if (widget.onLogin != null)
          const PopupMenuItem(
            value: 'login',
            child: Text(
              'Log in / Sign up',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        const PopupMenuItem(value: 'saved', child: Text('Saved scents')),
        const PopupMenuItem(value: 'about', child: Text('About')),
      ],
    );
    Widget detailHeader() => Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: softBorder)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.arrow_back_rounded, color: ink),
          ),
          InkWell(
            onTap: () => widget.onGoTab?.call(0),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.spa_rounded, color: coral, size: 32),
                SizedBox(width: 6),
                Text(
                  'scently',
                  style: TextStyle(
                    color: coral,
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -1.2,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Container(
                  height: 48,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: searchBorder),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x14000000),
                        blurRadius: 2,
                        offset: Offset(0, 1),
                      ),
                      BoxShadow(
                        color: Color(0x0d000000),
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      detailSegment(p.name, () => widget.onGoTab?.call(0)),
                      Container(width: 1, height: 24, color: softBorder),
                      detailSegment(
                        occasionLabel(p.occasion, widget.english),
                        () => widget.onOpenFilters?.call(),
                      ),
                      Container(width: 1, height: 24, color: softBorder),
                      detailSegment(
                        cheapestOffer != null
                            ? 'Sample available'
                            : 'No sample yet',
                        () => widget.onOpenFilters?.call(),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => widget.onGoTab?.call(0),
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: const BoxDecoration(
                              color: coral,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.search_rounded,
                              color: Colors.white,
                              size: 17,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            onPressed: toggleSave,
            icon: Icon(
              saved ? Icons.favorite : Icons.favorite_border,
              color: saved ? coral : ink,
            ),
          ),
          profileMenu(),
        ],
      ),
    );

    Widget shareSaveButtons() => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          onPressed: shareScent,
          style: TextButton.styleFrom(
            foregroundColor: ink,
            textStyle: const TextStyle(
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.underline,
            ),
          ),
          icon: const Icon(Icons.share_outlined, size: 18),
          label: const Text('Share'),
        ),
        TextButton.icon(
          onPressed: toggleSave,
          style: TextButton.styleFrom(
            foregroundColor: ink,
            textStyle: const TextStyle(
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.underline,
            ),
          ),
          icon: Icon(
            saved ? Icons.favorite : Icons.favorite_border,
            size: 18,
            color: saved ? coral : ink,
          ),
          label: Text(saved ? 'Saved' : 'Save'),
        ),
      ],
    );

    if (desktop) {
      return Scaffold(
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(76),
          child: detailHeader(),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.name,
                              style: const TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.5,
                                height: 1.2,
                                color: ink,
                              ),
                            ),
                            const SizedBox(height: 6),
                            subRow(),
                          ],
                        ),
                      ),
                      shareSaveButtons(),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Stack(
                    children: [
                      photoGrid(),
                      Positioned(
                        right: 16,
                        bottom: 16,
                        child: FilledButton.icon(
                          onPressed: () => openViewer(0),
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: ink,
                            elevation: 2,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            textStyle: const TextStyle(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          icon: const Icon(Icons.grid_view_rounded, size: 16),
                          label: const Text('Show all photos'),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 6,
                        child: ListView(
                          controller: _detailScroll,
                          padding: const EdgeInsets.fromLTRB(24, 0, 24, 36),
                          children: [
                            sections(),
                            divider(),
                            moreScentsSection(),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 372,
                        child: ListView(
                          padding: const EdgeInsets.only(right: 24),
                          children: [reserveCard()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Mobile: Airbnb app style — full-bleed carousel, sticky bottom bar.
    return Scaffold(
      body: Column(
        children: [
          Expanded(
            child: ListView(
              controller: _detailScroll,
              padding: EdgeInsets.zero,
              children: [
                mobileCarousel(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.name,
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.5,
                          height: 1.2,
                          color: ink,
                        ),
                      ),
                      const SizedBox(height: 6),
                      subRow(),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [sections(), divider(), moreScentsSection()],
                  ),
                ),
              ],
            ),
          ),
          Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: softBorder)),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            cheapestOffer != null
                                ? 'From ${fmtPrice(cheapestOffer.price)} MMK'
                                : 'No sample yet',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              decoration: TextDecoration.underline,
                              color: ink,
                            ),
                          ),
                          Text(
                            cheapestOffer != null
                                ? 'sample · ${cheapestOffer.shop}'
                                : 'verified shops soon',
                            style: const TextStyle(
                              fontSize: 13,
                              height: 1.15,
                              color: muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilledButton(
                      onPressed: toggleSave,
                      style: FilledButton.styleFrom(
                        backgroundColor: coral,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 28,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: Text(saved ? 'Saved' : 'Save scent'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Full-screen photo viewer (desktop "Show all photos" / mobile tap).
class _PhotoViewer extends StatefulWidget {
  final List<String> images;
  final int initialIndex;
  const _PhotoViewer({required this.images, required this.initialIndex});
  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  late final _pc = PageController(initialPage: widget.initialIndex);
  late int _idx = widget.initialIndex;
  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.transparent,
      foregroundColor: Colors.white,
      elevation: 0,
      title: Text(
        '${_idx + 1} / ${widget.images.length}',
        style: const TextStyle(fontSize: 15, color: Colors.white),
      ),
    ),
    body: PageView.builder(
      controller: _pc,
      onPageChanged: (i) => setState(() => _idx = i),
      itemCount: widget.images.length,
      itemBuilder: (_, index) {
        final src = widget.images[index];
        return src.startsWith('http')
            ? Image.network(
                src,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const Center(
                  child: Icon(
                    Icons.image_not_supported_outlined,
                    color: Colors.white54,
                    size: 48,
                  ),
                ),
              )
            : Image.asset(
                src,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const Center(
                  child: Icon(
                    Icons.image_not_supported_outlined,
                    color: Colors.white54,
                    size: 48,
                  ),
                ),
              );
      },
    ),
  );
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
      ['Everyday', 'Work / school', 'Evening / event'],
      widget.categories,
      ['None', ...widget.categories],
      ['10,000 MMK', '20,000 MMK', '50,000 MMK'],
    ];
    final selected = [
      occasion,
      liked,
      avoided,
      budget == null ? null : '${budget! ~/ 1000},000 MMK',
    ][step];
    return Scaffold(
      appBar: AppBar(title: const Text('Find my scent')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${step + 1} / 4',
              style: const TextStyle(color: muted, fontSize: 14),
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: (step + 1) / 4,
              color: ink,
              backgroundColor: softBorder,
              minHeight: 4,
              borderRadius: BorderRadius.circular(4),
            ),
            const SizedBox(height: 32),
            Text(
              titles[step],
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.4,
                color: ink,
              ),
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
                      color: Colors.white,
                      border: Border.all(
                        color: selected == v ? ink : searchBorder,
                        width: selected == v ? 2 : 1,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      displayOption(v),
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: selected == v
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: ink,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const Spacer(),
            primary(step == 3 ? 'See results' : 'Continue', () {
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
            }),
            if (step > 0)
              Center(
                child: TextButton(
                  onPressed: () => setState(() => step--),
                  style: TextButton.styleFrom(
                    foregroundColor: ink,
                    textStyle: const TextStyle(
                      fontWeight: FontWeight.w600,
                      decoration: TextDecoration.underline,
                    ),
                  ),
                  child: Text('Back'),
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
      appBar: AppBar(title: Text('Your matches')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Your scent edit',
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.5,
              color: ink,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Picked from your answers.',
            style: const TextStyle(color: muted, fontSize: 16),
          ),
          const SizedBox(height: 25),
          if (matches.isEmpty)
            Text(
              'No available sample matches your budget and avoided scent. Try editing your answers.',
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
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: softBorder),
                    ),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            width: 72,
                            height: 72,
                            child: p.images.isEmpty
                                ? Bottle(p.color, 72)
                                : p.images.first.startsWith('http')
                                ? Image.network(
                                    p.images.first,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) =>
                                        Bottle(p.color, 72),
                                  )
                                : Image.asset(
                                    p.images.first,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) =>
                                        Bottle(p.color, 72),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 13),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                p.brand,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.8,
                                  color: muted,
                                ),
                              ),
                              Text(
                                p.name,
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w600,
                                  color: ink,
                                ),
                              ),
                              Text(
                                '${p.family == liked ? 'Preferred family · ' : ''}${p.occasion == occasion ? 'Fits your occasion · ' : ''}Sample within budget',
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: muted,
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
            'Edit answers',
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
