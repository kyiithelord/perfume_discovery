import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const apiBase = String.fromEnvironment('SCENTLY_API_URL');
final _random = Random.secure();

String _token(int bytes) => List.generate(
  bytes,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

Uri apiEndpoint(String path) =>
    Uri.parse('${apiBase.replaceFirst(RegExp(r'/+$'), '')}/$path');

Future<String>? _deviceKey;
Future<String> _loadKey() async {
  final prefs = await SharedPreferences.getInstance();
  const key = 'sample_request_device_key';
  final existing = prefs.getString(key);
  if (existing != null) return existing;
  final value = _token(32);
  if (!await prefs.setString(key, value)) {
    throw const RequestError(
      'Could not save your request access on this device.',
    );
  }
  return value;
}

class RequestError implements Exception {
  const RequestError(this.message);
  final String message;
}

Future<dynamic> _request([Map<String, Object>? data]) async {
  try {
    return await _requestJson(
      'requests',
      await (_deviceKey ??= _loadKey()),
      data,
    );
  } on RequestError {
    rethrow;
  } catch (_) {
    throw const RequestError(
      'Could not save your request access on this device.',
    );
  }
}

Future<dynamic> _requestJson(
  String path,
  String key, [
  Map<String, Object>? data,
]) async {
  try {
    final uri = apiEndpoint(path);
    final headers = {'Authorization': 'Bearer $key'};
    final response =
        await (data == null
                ? http.get(uri, headers: headers)
                : http.post(
                    uri,
                    headers: {...headers, 'Content-Type': 'application/json'},
                    body: jsonEncode(data),
                  ))
            .timeout(const Duration(seconds: 12));
    final result = jsonDecode(utf8.decode(response.bodyBytes));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw RequestError(result['error'] as String);
    }
    return result;
  } on RequestError {
    rethrow;
  } catch (_) {
    throw const RequestError('Could not connect. Please try again.');
  }
}

Future<bool?> requestSample(
  BuildContext context, {
  required String perfumeId,
  required String offerId,
  required String perfume,
  required String shop,
  required String size,
  required int price,
}) {
  final nonce = _token(16);
  var contact = '';
  var sending = false;
  String? error;
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => PopScope(
        canPop: !sending,
        child: AlertDialog(
          backgroundColor: Colors.white,
          title: const Text(
            'Request a sample',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _RequestSurface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        perfume,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$shop · $size',
                        style: const TextStyle(color: _quiet),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _price(price),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'The shop will use your contact details to follow up. No payment is taken here.',
                ),
                const SizedBox(height: 12),
                TextField(
                  enabled: !sending,
                  maxLength: 160,
                  decoration: InputDecoration(
                    labelText: 'Email or phone',
                    border: _fieldBorder,
                    errorText: error,
                  ),
                  onChanged: (value) => contact = value.trim(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: sending ? null : () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: _primaryButton,
              onPressed: sending
                  ? null
                  : () async {
                      if (contact.length < 3) {
                        update(() => error = 'Enter an email or phone number.');
                        return;
                      }
                      update(() {
                        sending = true;
                        error = null;
                      });
                      try {
                        await _request({
                          'perfume': perfumeId,
                          'offer': offerId,
                          'nonce': nonce,
                          'contact': contact,
                          'price': price,
                        });
                        if (context.mounted) Navigator.pop(context, true);
                      } on RequestError catch (problem) {
                        if (context.mounted) {
                          update(() {
                            error = problem.message;
                            sending = false;
                          });
                        }
                      }
                    },
              child: Text(sending ? 'Sending…' : 'Send request'),
            ),
          ],
        ),
      ),
    ),
  );
}

class SampleRequestsPage extends StatefulWidget {
  const SampleRequestsPage({super.key});

  @override
  State<SampleRequestsPage> createState() => _SampleRequestsPageState();
}

class _SampleRequestsPageState extends State<SampleRequestsPage> {
  late Future<dynamic> requests = _request();

  void reload() => setState(() => requests = _request());

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    appBar: _requestBar('My sample requests', refresh: reload),
    body: FutureBuilder(
      future: requests,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final error = snapshot.error;
        final items = snapshot.data as List? ?? [];
        return _RequestPageBody(
          children: [
            const _PageHeading(
              title: 'My sample requests',
              subtitle: 'Track the samples you’ve requested from shops.',
            ),
            if (error is RequestError)
              _RequestNotice(
                icon: Icons.cloud_off_outlined,
                text: error.message,
              )
            else if (items.isEmpty)
              const _RequestNotice(
                icon: Icons.receipt_long_outlined,
                text: 'Your sample requests will appear here.',
              )
            else
              _RequestGrid(
                children: [
                  for (final item in items)
                    _RequestCard(item: Map<String, dynamic>.from(item as Map)),
                ],
              ),
          ],
        );
      },
    ),
  );
}

class ShopDashboardPage extends StatefulWidget {
  const ShopDashboardPage({super.key});

  @override
  State<ShopDashboardPage> createState() => _ShopDashboardPageState();
}

class _ShopDashboardPageState extends State<ShopDashboardPage> {
  final accessKey = TextEditingController();
  String? sessionKey;
  String? shop;
  String? error;
  bool busy = false;
  String filter = 'all';
  List<Map<String, dynamic>> requests = [];

  @override
  void dispose() {
    accessKey.dispose();
    super.dispose();
  }

  Future<void> load({String? id, String? status}) async {
    if (busy) return;
    final key = sessionKey ?? accessKey.text.trim();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      setState(() => error = 'Enter the shop access key.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final decision = id != null && status != null
          ? {'id': id, 'status': status}
          : null;
      final result = await _requestJson('shop/requests', key, decision);
      if (!mounted) return;
      setState(() {
        sessionKey = key;
        shop = result['shop'] as String;
        requests = List<Map<String, dynamic>>.from(result['requests'] as List);
      });
      accessKey.clear();
    } on RequestError catch (problem) {
      if (mounted) setState(() => error = problem.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void signOut() => setState(() {
    sessionKey = null;
    shop = null;
    requests = [];
    filter = 'all';
    error = null;
  });

  Future<void> decide(Map<String, dynamic> item, String status) async {
    final action = status == 'confirmed' ? 'Confirm' : 'Decline';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('$action this request?'),
        content: Text("${item['perfume']} · ${item['size']}"),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Go back'),
          ),
          FilledButton(
            style: _primaryButton,
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (mounted && accepted == true) {
      await load(id: item['id'] as String, status: status);
    }
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = sessionKey != null;
    final pending = requests
        .where((item) => item['status'] == 'pending')
        .length;
    final visible = requests.where(
      (item) => filter == 'all' || item['status'] == filter,
    );
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: _requestBar(
        'Shop dashboard',
        refresh: signedIn && !busy ? () => load() : null,
        signOut: signedIn && !busy ? signOut : null,
      ),
      body: _RequestPageBody(
        children: [
          if (busy) const LinearProgressIndicator(),
          if (signedIn) ...[
            _PageHeading(
              title: shop!,
              subtitle: pending == 1
                  ? '1 request awaiting your response'
                  : '$pending requests awaiting your response',
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (value, label) in [
                  ('all', 'All requests'),
                  ('pending', 'Pending'),
                  ('confirmed', 'Confirmed'),
                  ('declined', 'Declined'),
                  ('cancelled', 'Cancelled'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    showCheckmark: false,
                    shape: const StadiumBorder(),
                    selectedColor: const Color(0xfffaecef),
                    side: BorderSide(color: filter == value ? _accent : _line),
                    selected: filter == value,
                    onSelected: (_) => setState(() => filter = value),
                  ),
              ],
            ),
            const SizedBox(height: 22),
            if (error != null) ...[
              _RequestNotice(icon: Icons.info_outline, text: error!),
              const SizedBox(height: 16),
            ],
            if (visible.isEmpty)
              const _RequestNotice(
                icon: Icons.inbox_outlined,
                text: 'No requests in this view.',
              )
            else
              _RequestGrid(
                children: [
                  for (final item in visible)
                    _RequestCard(
                      item: item,
                      showContact: true,
                      confirm: busy ? null : () => decide(item, 'confirmed'),
                      decline: busy ? null : () => decide(item, 'declined'),
                    ),
                ],
              ),
          ] else
            _signInCard(),
        ],
      ),
    );
  }

  Widget _signInCard() => LayoutBuilder(
    builder: (context, constraints) {
      final form = Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _PageHeading(
              title: 'Sign in to your shop',
              subtitle: 'Use your shop access key to manage sample requests.',
            ),
            TextField(
              controller: accessKey,
              enabled: !busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Shop access key',
                border: _fieldBorder,
                errorText: error,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => load(),
            ),
            const SizedBox(height: 16),
            FilledButton(
              style: _primaryButton,
              onPressed: busy ? null : () => load(),
              child: Text(busy ? 'Signing in…' : 'Sign in'),
            ),
          ],
        ),
      );
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: _line),
        ),
        clipBehavior: Clip.antiAlias,
        child: constraints.maxWidth < 700
            ? form
            : Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 350,
                      child: Image.asset(
                        'assets/images/fig-editorial.png',
                        fit: BoxFit.cover,
                        excludeFromSemantics: true,
                      ),
                    ),
                  ),
                  Expanded(child: form),
                ],
              ),
      );
    },
  );
}

const _accent = Color(0xffc92552),
    _ink = Color(0xff242123),
    _quiet = Color(0xff635d60),
    _line = Color(0xffebe5e7),
    _fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(14)),
    );

final _primaryButton = FilledButton.styleFrom(
  backgroundColor: _accent,
  foregroundColor: Colors.white,
  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
);

String _price(Object? amount) {
  final grouped = amount.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  return '$grouped MMK';
}

AppBar _requestBar(
  String title, {
  VoidCallback? refresh,
  VoidCallback? signOut,
}) => AppBar(
  title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
  backgroundColor: Colors.white,
  surfaceTintColor: Colors.white,
  bottom: const PreferredSize(
    preferredSize: Size.fromHeight(1),
    child: Divider(height: 1, color: _line),
  ),
  actions: [
    if (refresh != null)
      IconButton(
        tooltip: 'Refresh',
        onPressed: refresh,
        icon: const Icon(Icons.refresh_rounded),
      ),
    if (signOut != null)
      TextButton(onPressed: signOut, child: const Text('Sign out')),
    const SizedBox(width: 8),
  ],
);

class _RequestPageBody extends StatelessWidget {
  const _RequestPageBody({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 36),
          children: children,
        ),
      ),
    ),
  );
}

class _PageHeading extends StatelessWidget {
  const _PageHeading({required this.title, required this.subtitle});

  final String title, subtitle;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w800,
            color: _ink,
            letterSpacing: -.6,
          ),
        ),
        const SizedBox(height: 6),
        Text(subtitle, style: const TextStyle(color: _quiet)),
      ],
    ),
  );
}

class _RequestGrid extends StatelessWidget {
  const _RequestGrid({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth >= 720
          ? (constraints.maxWidth - 16) / 2
          : constraints.maxWidth;
      return Wrap(
        spacing: 16,
        runSpacing: 16,
        children: [
          for (final child in children) SizedBox(width: width, child: child),
        ],
      );
    },
  );
}

class _RequestSurface extends StatelessWidget {
  const _RequestSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: _line),
    ),
    child: child,
  );
}

class _RequestNotice extends StatelessWidget {
  const _RequestNotice({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => _RequestSurface(
    child: Row(
      children: [
        Icon(icon, color: _quiet),
        const SizedBox(width: 12),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({
    required this.item,
    this.showContact = false,
    this.confirm,
    this.decline,
  });

  final Map<String, dynamic> item;
  final bool showContact;
  final VoidCallback? confirm, decline;

  @override
  Widget build(BuildContext context) {
    final status = item['status'] as String;
    final (background, foreground, icon) = switch (status) {
      'pending' => (
        const Color(0xfffff2df),
        const Color(0xff775016),
        Icons.schedule_rounded,
      ),
      'confirmed' => (
        const Color(0xffe6f3eb),
        const Color(0xff266045),
        Icons.check_rounded,
      ),
      'declined' => (
        const Color(0xfffaecef),
        const Color(0xff8e2845),
        Icons.close_rounded,
      ),
      _ => (const Color(0xfff2eff0), _quiet, Icons.remove_rounded),
    };
    final label = status[0].toUpperCase() + status.substring(1);
    return _RequestSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: background,
                  shape: const StadiumBorder(),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 16, color: foreground),
                      const SizedBox(width: 5),
                      Text(
                        label,
                        style: TextStyle(
                          color: foreground,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            item['perfume'] as String,
            style: const TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: _ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            "${item['shop']} · ${item['size']}",
            style: const TextStyle(color: _quiet),
          ),
          const SizedBox(height: 8),
          Text(
            _price(item['price']),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          if (showContact) ...[
            const Divider(height: 24, color: _line),
            const Text('Customer contact', style: TextStyle(color: _quiet)),
            SelectableText(item['contact'] as String),
          ],
          const SizedBox(height: 8),
          Text(
            "Request #${item['id']}",
            style: const TextStyle(fontSize: 12, color: _quiet),
          ),
          if (showContact && status == 'pending') ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  style: _primaryButton,
                  onPressed: confirm,
                  child: const Text('Confirm'),
                ),
                OutlinedButton(
                  onPressed: decline,
                  child: const Text('Decline'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
