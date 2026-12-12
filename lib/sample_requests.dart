import 'dart:convert';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const productionBuild = bool.fromEnvironment('SCENTLY_PRODUCTION');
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
  const RequestError(this.message, [this.status]);
  final String message;
  final int? status;
}

/// Headers identifying the current owner: a signed-in user's token when
/// available, otherwise the stable per-device key (original guest flow).
Future<Map<String, String>> _ownerHeaders() async {
  final prefs = await SharedPreferences.getInstance();
  final token = prefs.getString('auth_token');
  if (token != null && token.isNotEmpty) {
    return {'Authorization': 'Bearer $token'};
  }
  final key = await (_deviceKey ??= _loadKey());
  return {'Authorization': 'Bearer $key'};
}

Future<dynamic> _request([Map<String, Object>? data]) async {
  try {
    return await _requestJson('requests', await _ownerHeaders(), data);
  } on RequestError {
    rethrow;
  } catch (_) {
    throw const RequestError(
      'Could not save your request access on this device.',
    );
  }
}

final _shopSessions = <String, ({String token, String refresh})>{};
final _refreshing = <String, Future<String>>{};

Future<String> _refreshAccess(String oldToken) async {
  final prefs = await SharedPreferences.getInstance();
  final shop = _shopSessions[oldToken];
  final stored = prefs.getString('auth_token');
  final refresh =
      shop?.refresh ??
      (stored == oldToken ? prefs.getString('auth_refresh') : null);
  if (refresh == null) throw const RequestError('Please sign in again.', 401);
  final result = await _sendJson('auth/refresh', const {}, {
    'refresh_token': refresh,
  }, 'POST');
  final token = result['token'] as String;
  final nextRefresh = result['refresh_token'] as String;
  if (shop != null && _shopSessions.containsKey(oldToken)) {
    _shopSessions[oldToken] = (token: token, refresh: nextRefresh);
  } else if (prefs.getString('auth_token') == oldToken) {
    await prefs.setString('auth_refresh', nextRefresh);
    await prefs.setString('auth_token', token);
  }
  return token;
}

Future<dynamic> _requestJson(
  String path,
  Map<String, String> headers, [
  Map<String, Object>? data,
  String method = 'GET',
]) async {
  final key = headers['Authorization']?.replaceFirst('Bearer ', '');
  final session = _shopSessions[key];
  final effective = session == null
      ? headers
      : {'Authorization': 'Bearer ${session.token}'};
  try {
    return await _sendJson(path, effective, data, method);
  } on RequestError catch (problem) {
    if (problem.status != 401 || key == null || !key.contains('.')) rethrow;
    final refresh = _refreshing.putIfAbsent(key, () => _refreshAccess(key));
    late String token;
    try {
      token = await refresh;
    } finally {
      if (identical(_refreshing[key], refresh)) _refreshing.remove(key);
    }
    return _sendJson(path, {'Authorization': 'Bearer $token'}, data, method);
  }
}

Future<dynamic> _sendJson(
  String path,
  Map<String, String> headers, [
  Map<String, Object>? data,
  String method = 'GET',
]) async {
  try {
    final uri = apiEndpoint(path);
    final response = await (switch (method) {
      'DELETE' => http.delete(
        uri,
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode(data ?? const <String, Object>{}),
      ),
      'PATCH' => http.patch(
        uri,
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode(data ?? const <String, Object>{}),
      ),
      'POST' => http.post(
        uri,
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode(data ?? const <String, Object>{}),
      ),
      _ =>
        data == null
            ? http.get(uri, headers: headers)
            : http.post(
                uri,
                headers: {...headers, 'Content-Type': 'application/json'},
                body: jsonEncode(data),
              ),
    }).timeout(const Duration(seconds: 12));
    final result = jsonDecode(utf8.decode(response.bodyBytes));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw RequestError(result['error'] as String, response.statusCode);
    }
    return result;
  } on RequestError {
    rethrow;
  } catch (_) {
    throw const RequestError('Could not connect. Please try again.');
  }
}

// ---- Accounts (Airbnb-style sign-in; stored session on this device) ----

Future<Map<String, dynamic>> _authCall(
  String path,
  Map<String, Object> body,
) async {
  final result = await _requestJson(path, const {}, body, 'POST');
  return Map<String, dynamic>.from(result as Map);
}

Future<void> saveAuthSession(
  String token,
  Map<String, dynamic> user,
  String refresh,
) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('auth_token', token);
  await prefs.setString('auth_refresh', refresh);
  await prefs.setString('auth_user', jsonEncode(user));
}

Future<Map<String, dynamic>?> currentUser() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString('auth_user');
  if (raw == null) return null;
  try {
    return Map<String, dynamic>.from(jsonDecode(raw) as Map);
  } catch (_) {
    return null;
  }
}

Future<void> clearAuth() async {
  final prefs = await SharedPreferences.getInstance();
  final token = prefs.getString('auth_token');
  try {
    if (token != null) {
      await _requestJson(
        'auth/logout',
        {'Authorization': 'Bearer $token'},
        {},
        'POST',
      );
    }
  } on RequestError {
    // Local sign-out remains available offline.
  }
  await prefs.remove('auth_refresh');
  await prefs.remove('auth_token');
  await prefs.remove('auth_user');
}

Future<void> cancelRequest(String id) async {
  await _requestJson('requests/$id/cancel', await _ownerHeaders(), {}, 'POST');
}

// ---- Wishlist sync ----

Future<List<String>> fetchWishlistIds() async {
  final result = await _requestJson('wishlist', await _ownerHeaders());
  return [for (final e in result as List) (e as Map)['perfume_id'] as String];
}

Future<void> addToWishlist(String perfumeId) async {
  await _requestJson('wishlist', await _ownerHeaders(), {
    'perfume_id': perfumeId,
  }, 'POST');
}

Future<void> removeFromWishlist(String perfumeId) async {
  await _requestJson('wishlist', await _ownerHeaders(), {
    'perfume_id': perfumeId,
  }, 'DELETE');
}

// ---- Reviews (only after a completed sample request) ----

Future<Map<String, dynamic>> fetchReviews(String perfumeId) async {
  final result = await _requestJson('perfumes/$perfumeId/reviews', const {});
  return Map<String, dynamic>.from(result as Map);
}

Future<void> submitReview(String perfumeId, int rating, String body) async {
  await _requestJson('reviews', await _ownerHeaders(), {
    'perfume_id': perfumeId,
    'rating': rating,
    'title': '',
    'body': body,
  }, 'POST');
}

/// After login, move this device's guest requests/wishlist/reviews into
/// the account so nothing disappears (best-effort, idempotent).
Future<void> claimGuestData() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('auth_token');
    if (token == null || token.isEmpty) return;
    final key = await (_deviceKey ??= _loadKey());
    await _requestJson(
      'auth/claim',
      {'Authorization': 'Bearer $token'},
      {'device_key': key},
      'POST',
    );
  } catch (_) {}
}

/// Map of perfume id -> first image (asset path or URL) from the catalog,
/// used for request-card thumbnails.
Future<Map<String, String>> fetchCatalogImages() async {
  try {
    final r = await http
        .get(apiEndpoint('catalog'))
        .timeout(const Duration(seconds: 12));
    if (r.statusCode != 200) return {};
    final list = jsonDecode(utf8.decode(r.bodyBytes)) as List;
    final out = <String, String>{};
    for (final e in list) {
      final m = e as Map;
      final images = m['images'] as List?;
      if (images != null && images.isNotEmpty) {
        out[m['id'] as String] = images.first as String;
      }
    }
    return out;
  } catch (_) {
    return {};
  }
}

/// Upload one picked photo for a shop; returns its server URL
/// (e.g. "/uploads/ab12....png").
Future<String> uploadShopPhoto(
  String sessionKey,
  List<int> bytes, {
  String filename = 'photo.jpg',
}) async {
  try {
    final ext = filename.contains('.')
        ? filename.split('.').last.toLowerCase()
        : 'jpg';
    final mime = switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      _ => 'image/jpeg',
    };
    if (_shopSessions.containsKey(sessionKey)) {
      await _requestJson('shop/products', {
        'Authorization': 'Bearer $sessionKey',
      });
    }
    final currentToken = _shopSessions[sessionKey]?.token ?? sessionKey;
    final request = http.MultipartRequest('POST', apiEndpoint('shop/photos'))
      ..headers['Authorization'] = 'Bearer $currentToken'
      ..files.add(
        http.MultipartFile.fromBytes(
          'photo',
          bytes,
          filename: filename,
          contentType: http.MediaType.parse(mime),
        ),
      );
    final streamed = await request.send().timeout(const Duration(seconds: 30));
    final response = await http.Response.fromStream(streamed);
    final result = jsonDecode(utf8.decode(response.bodyBytes));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw RequestError(result['error'] as String, response.statusCode);
    }
    return result['url'] as String;
  } on RequestError {
    rethrow;
  } catch (_) {
    throw const RequestError('Could not upload the photo. Please try again.');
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
}) async {
  final accountUser = await currentUser();
  if (!context.mounted) return null;
  final nonce = _token(16);
  var contact = '';
  var promotion = '';
  var useCredit = false;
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
                const SizedBox(height: 6),
                Text(
                  accountUser == null
                      ? 'Requesting as a guest on this device.'
                      : 'Signed in as ${accountUser['name']} (${accountUser['email']}).',
                  style: const TextStyle(fontSize: 13, color: _quiet),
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
                TextField(
                  enabled: !sending,
                  maxLength: 32,
                  onChanged: (value) => promotion = value.trim(),
                  decoration: const InputDecoration(
                    labelText: 'Shop promotion code (optional)',
                    border: _fieldBorder,
                  ),
                ),
                if (accountUser != null)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: useCredit,
                    onChanged: sending
                        ? null
                        : (value) => update(() => useCredit = value == true),
                    title: const Text('Use one shop loyalty credit'),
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
                          if (promotion.isNotEmpty) 'promo_code': promotion,
                          if (useCredit) 'use_credit': true,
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
  String _tab = 'all';
  Map<String, String> _images = {};

  @override
  void initState() {
    super.initState();
    _loadImages();
  }

  Future<void> _loadImages() async {
    final images = await fetchCatalogImages();
    if (mounted && images.isNotEmpty) setState(() => _images = images);
  }

  void reload() => setState(() => requests = _request());

  Future<void> _cancel(Map<String, dynamic> item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.white,
        title: const Text('Cancel this request?'),
        content: Text("${item['perfume']} · ${item['size']}"),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Go back'),
          ),
          FilledButton(
            style: _primaryButton,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Cancel request'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    try {
      await cancelRequest(item['id'] as String);
      reload();
    } on RequestError catch (problem) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(problem.message)));
      }
    }
  }

  void _showDetail(Map<String, dynamic> item) {
    final status = item['status'] as String;
    showDialog<void>(
      context: context,
      builder: (_) => _RequestDetailDialog(
        item: item,
        imageUrl: _images[item['perfume_id'] as String?],
        onCancel: (status == 'pending' || status == 'confirmed')
            ? () => _cancel(item)
            : null,
      ),
    );
  }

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
        bool inTab(Map<dynamic, dynamic> e) => switch (_tab) {
          'upcoming' => e['status'] == 'pending' || e['status'] == 'confirmed',
          'past' =>
            e['status'] == 'completed' ||
                e['status'] == 'declined' ||
                e['status'] == 'cancelled',
          _ => true,
        };
        final visible = items.where((e) => inTab(e as Map)).toList();
        int countFor(String tab) => items.where((e) {
          final st = (e as Map)['status'];
          return switch (tab) {
            'upcoming' => st == 'pending' || st == 'confirmed',
            'past' =>
              st == 'completed' || st == 'declined' || st == 'cancelled',
            _ => true,
          };
        }).length;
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
            else ...[
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'all',
                    label: Text('All (${items.length})'),
                  ),
                  ButtonSegment(
                    value: 'upcoming',
                    label: Text('Upcoming (${countFor('upcoming')})'),
                  ),
                  ButtonSegment(
                    value: 'past',
                    label: Text('Past (${countFor('past')})'),
                  ),
                ],
                selected: {_tab},
                onSelectionChanged: (s) => setState(() => _tab = s.first),
              ),
              const SizedBox(height: 22),
              if (visible.isEmpty)
                const _RequestNotice(
                  icon: Icons.inbox_outlined,
                  text: 'No requests in this view.',
                )
              else
                Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 880),
                    child: Column(
                      children: [
                        for (final raw in visible)
                          _TripRow(
                            item: Map<String, dynamic>.from(raw as Map),
                            imageUrl: _images[raw['perfume_id'] as String?],
                            onTap: () =>
                                _showDetail(Map<String, dynamic>.from(raw)),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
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
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _shopName = TextEditingController();
  final _ownerName = TextEditingController();
  bool _useAccount = false;
  bool _registerShop = false;
  String? sessionKey;
  String? shop;
  String? error;
  bool busy = false;
  String filter = 'all';
  List<Map<String, dynamic>> requests = [];
  Map<String, String> _images = {};
  bool _productsTab = false;
  List<Map<String, dynamic>> _products = [];
  bool _productsBusy = false;
  String? _productsError;

  @override
  void initState() {
    super.initState();
    _loadImages();
  }

  Future<void> _loadImages() async {
    final images = await fetchCatalogImages();
    if (mounted && images.isNotEmpty) setState(() => _images = images);
  }

  @override
  void dispose() {
    accessKey.dispose();
    _email.dispose();
    _password.dispose();
    _shopName.dispose();
    _ownerName.dispose();
    super.dispose();
  }

  /// Shop-account sign-in / registration. Registration returns the shop
  /// access key once — shown here with a Copy button — and signs the
  /// shop straight into the dashboard with its account token.
  Future<void> _shopAuth() async {
    final email = _email.text.trim();
    final password = _password.text;
    if (!email.contains('@')) {
      setState(() => error = 'Enter a valid email address.');
      return;
    }
    if (_registerShop) {
      if (_shopName.text.trim().length < 2) {
        setState(() => error = 'Enter a shop name.');
        return;
      }
      if (_ownerName.text.trim().isEmpty) {
        setState(() => error = 'Enter your name.');
        return;
      }
      if (password.length < 8) {
        setState(() => error = 'Password must be at least 8 characters.');
        return;
      }
    } else if (password.isEmpty) {
      setState(() => error = 'Enter your password.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await _authCall(
        _registerShop ? 'shop/register' : 'shop/login',
        {
          'email': email,
          'password': password,
          if (_registerShop) ...{
            'shop_name': _shopName.text.trim(),
            'name': _ownerName.text.trim(),
          },
        },
      );
      final token = result['token'] as String;
      if (!mounted) return;
      _shopSessions[token] = (
        token: token,
        refresh: result['refresh_token'] as String,
      );
      if (_registerShop) {
        final key = result['access_key'] as String;
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            backgroundColor: Colors.white,
            title: const Text('Your shop access key'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Copy and keep it safe — it is shown only once. You can '
                  'also sign in with your email and password.',
                ),
                const SizedBox(height: 12),
                SelectableText(
                  key,
                  style: const TextStyle(fontSize: 13, fontFamily: 'monospace'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: key));
                  if (dialogContext.mounted) {
                    ScaffoldMessenger.of(dialogContext).showSnackBar(
                      const SnackBar(content: Text('Access key copied')),
                    );
                  }
                },
                child: const Text('Copy'),
              ),
              FilledButton(
                style: _primaryButton,
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Done'),
              ),
            ],
          ),
        );
        if (!mounted) return;
      }
      setState(() {
        sessionKey = token;
        busy = false;
      });
      await load();
    } on RequestError catch (problem) {
      if (mounted) {
        setState(() {
          error = problem.message;
          busy = false;
        });
      }
    }
  }

  Future<void> load({String? id, String? status}) async {
    if (busy) return;
    final key = sessionKey ?? accessKey.text.trim();
    final validKey =
        RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        (key.contains('.') && key.length > 20);
    if (!validKey) {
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
      final result = await _requestJson(
        'shop/requests',
        {'Authorization': 'Bearer $key'},
        decision,
        decision == null ? 'GET' : 'POST',
      );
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

  Future<void> signOut() async {
    final token = sessionKey;
    if (token != null && _shopSessions.containsKey(token)) {
      try {
        await _requestJson(
          'auth/logout',
          {'Authorization': 'Bearer $token'},
          {},
          'POST',
        );
      } on RequestError {
        // Local sign-out remains available offline.
      }
      _shopSessions.remove(token);
    }
    if (!mounted) return;
    setState(() {
      sessionKey = null;
      shop = null;
      requests = [];
      filter = 'all';
      error = null;
    });
  }

  Map<String, String> get _shopHeaders => {
    'Authorization': 'Bearer $sessionKey',
  };

  Future<void> _loadProducts() async {
    if (sessionKey == null) return;
    setState(() {
      _productsBusy = true;
      _productsError = null;
    });
    try {
      final result = await _requestJson('shop/products', _shopHeaders);
      if (!mounted) return;
      setState(
        () => _products = [
          for (final e in result as List) Map<String, dynamic>.from(e as Map),
        ],
      );
    } on RequestError catch (problem) {
      if (mounted) setState(() => _productsError = problem.message);
    } finally {
      if (mounted) setState(() => _productsBusy = false);
    }
  }

  Future<void> _openProduct(Map<String, dynamic>? product) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            ShopProductPage(sessionKey: sessionKey!, product: product),
      ),
    );
    if (changed == true) await _loadProducts();
  }

  Future<void> _reviewRequester(Map<String, dynamic> item) async {
    var rating = 5;
    final body = TextEditingController();
    String? dialogError;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          backgroundColor: Colors.white,
          title: const Text('Review requester'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "${item['perfume']} · ${item['size']}",
                  style: const TextStyle(color: _quiet),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    for (var i = 1; i <= 5; i++)
                      IconButton(
                        tooltip: '$i stars',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        iconSize: 28,
                        onPressed: () => update(() => rating = i),
                        icon: Icon(
                          i <= rating
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          color: i <= rating ? _accent : _quiet,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: body,
                  maxLength: 500,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: 'Your review',
                    border: _fieldBorder,
                    errorText: dialogError,
                    errorMaxLines: 3,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Go back'),
            ),
            FilledButton(
              style: _primaryButton,
              onPressed: () async {
                try {
                  await _requestJson(
                    'shop/requests/${item['id']}/review',
                    _shopHeaders,
                    {'rating': rating, 'body': body.text.trim()},
                    'POST',
                  );
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } on RequestError catch (problem) {
                  update(() => dialogError = problem.message);
                }
              },
              child: const Text('Submit review'),
            ),
          ],
        ),
      ),
    );
    body.dispose();
    if (mounted && ok == true) await load();
  }

  Future<void> decide(Map<String, dynamic> item, String status) async {
    final action = switch (status) {
      'confirmed' => 'Confirm',
      'completed' => 'Mark completed',
      _ => 'Decline',
    };
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.white,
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
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => _ShopReviewPage(headers: _shopHeaders),
                  ),
                ),
                icon: const Icon(Icons.rate_review_outlined),
                label: const Text('Customer reviews'),
              ),
            ),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'requests', label: Text('Requests')),
                ButtonSegment(value: 'products', label: Text('My products')),
              ],
              selected: {_productsTab ? 'products' : 'requests'},
              onSelectionChanged: (s) {
                setState(() => _productsTab = s.first == 'products');
                if (_productsTab) _loadProducts();
              },
            ),
            const SizedBox(height: 18),
            if (!_productsTab) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (value, label) in [
                    ('all', 'All requests'),
                    ('pending', 'Pending'),
                    ('confirmed', 'Confirmed'),
                    ('completed', 'Completed'),
                    ('declined', 'Declined'),
                    ('cancelled', 'Cancelled'),
                  ])
                    ChoiceChip(
                      label: Text(
                        label,
                        style: TextStyle(
                          color: filter == value ? Colors.white : _ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      showCheckmark: false,
                      shape: const StadiumBorder(),
                      selectedColor: _ink,
                      side: BorderSide(color: filter == value ? _ink : _line),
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
                Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 880),
                    child: Column(
                      children: [
                        for (final item in visible)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: _RequestCard(
                              item: item,
                              showContact: true,
                              onMessage: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => _ChatPage(
                                    requestId: item['id'] as String,
                                    shopHeaders: _shopHeaders,
                                  ),
                                ),
                              ),
                              imageUrl: _images[item['perfume_id'] as String?],
                              confirm: busy
                                  ? null
                                  : () => decide(item, 'confirmed'),
                              decline: busy
                                  ? null
                                  : () => decide(item, 'declined'),
                              complete: busy
                                  ? null
                                  : () => decide(item, 'completed'),
                              onReviewRequester: item['status'] == 'completed'
                                  ? () => _reviewRequester(item)
                                  : null,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
            if (_productsTab) ...[
              Row(
                children: [
                  const Spacer(),
                  FilledButton.icon(
                    style: _primaryButton,
                    onPressed: _productsBusy ? null : () => _openProduct(null),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('New product'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (_productsError != null)
                _RequestNotice(icon: Icons.info_outline, text: _productsError!)
              else if (_productsBusy)
                const SizedBox(
                  height: 160,
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_products.isEmpty)
                const _RequestNotice(
                  icon: Icons.inbox_outlined,
                  text: 'No products yet. Add your first product.',
                )
              else
                Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 880),
                    child: Column(
                      children: [
                        for (final prod in _products)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: _ProductRow(
                              product: prod,
                              imageUrl: _images[prod['id'] as String?],
                              onTap: () => _openProduct(prod),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ] else
            _signInCard(),
        ],
      ),
    );
  }

  Widget _signInCard() => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: _RequestSurface(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: const BoxDecoration(
                  color: Color(0xfff7f7f7),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.storefront_outlined,
                  size: 26,
                  color: _ink,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                _registerShop
                    ? 'Create your shop account'
                    : 'Sign in to your shop',
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: _ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _registerShop
                    ? 'Your access key is shown once after registration.'
                    : _useAccount
                    ? 'Use your shop account email and password.'
                    : 'Use your shop access key to manage sample requests.',
                style: const TextStyle(color: _quiet),
              ),
              const SizedBox(height: 18),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'key', label: Text('Access key')),
                  ButtonSegment(value: 'account', label: Text('Shop account')),
                ],
                selected: {_useAccount ? 'account' : 'key'},
                onSelectionChanged: busy
                    ? null
                    : (s) => setState(() {
                        _useAccount = s.first == 'account';
                        error = null;
                      }),
              ),
              const SizedBox(height: 18),
              if (!_useAccount)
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
                )
              else ...[
                if (_registerShop) ...[
                  TextField(
                    controller: _shopName,
                    enabled: !busy,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Shop name',
                      border: _fieldBorder,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _ownerName,
                    enabled: !busy,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Your name',
                      border: _fieldBorder,
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                TextField(
                  controller: _email,
                  enabled: !busy,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: 'Email',
                    border: _fieldBorder,
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _password,
                  enabled: !busy,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: 'Password',
                    border: _fieldBorder,
                  ),
                  onSubmitted: (_) => _shopAuth(),
                ),
                if (error != null) ...[
                  const SizedBox(height: 12),
                  _RequestNotice(icon: Icons.info_outline, text: error!),
                ],
              ],
              const SizedBox(height: 16),
              FilledButton(
                style: _primaryButton,
                onPressed: busy
                    ? null
                    : () => _useAccount ? _shopAuth() : load(),
                child: Text(
                  busy
                      ? 'Please wait…'
                      : _registerShop
                      ? 'Create shop account'
                      : 'Sign in',
                ),
              ),
              if (_useAccount)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            _registerShop = !_registerShop;
                            error = null;
                          }),
                    style: TextButton.styleFrom(
                      foregroundColor: _ink,
                      padding: EdgeInsets.zero,
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.w600,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                    child: Text(
                      _registerShop
                          ? 'Already have a shop account? Sign in'
                          : 'New shop? Create a shop account',
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

const _accent = Color(0xffff385c),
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
  const _RequestPageBody({required this.children, this.maxWidth = 920});

  final List<Widget> children;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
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

class _RequestSurface extends StatelessWidget {
  const _RequestSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    clipBehavior: Clip.antiAlias,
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

/// Airbnb Trips-style row for the customer's request list: photo left,
/// status + title + shop/price in the middle, chevron right, divider
/// below. Tapping opens the timeline detail (with Cancel inside).
class _TripRow extends StatelessWidget {
  const _TripRow({required this.item, this.imageUrl, this.onTap});
  final Map<String, dynamic> item;
  final String? imageUrl;
  final VoidCallback? onTap;

  static String _fmtDate(Object? v) {
    final s = '$v';
    return s.length >= 10 ? s.substring(0, 10) : s;
  }

  @override
  Widget build(BuildContext context) {
    final status = item['status'] as String;
    final (dotColor, statusText) = switch (status) {
      'pending' => (const Color(0xffb7791f), 'Pending'),
      'confirmed' => (const Color(0xff266045), 'Confirmed'),
      'completed' => (const Color(0xff266045), 'Completed'),
      'declined' => (const Color(0xff8e2845), 'Declined'),
      _ => (_quiet, 'Cancelled'),
    };
    final url = imageUrl;
    final fallback = Container(
      width: 118,
      height: 92,
      color: const Color(0xfff7f7f7),
      child: const Icon(Icons.spa_rounded, size: 28, color: _accent),
    );
    return Column(
      children: [
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: url == null || url.isEmpty
                      ? fallback
                      : url.startsWith('http')
                      ? Image.network(
                          url,
                          width: 118,
                          height: 92,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => fallback,
                        )
                      : Image.asset(
                          url,
                          width: 118,
                          height: 92,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => fallback,
                        ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: dotColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            statusText,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: dotColor,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            _fmtDate(item['created_at']),
                            style: const TextStyle(fontSize: 12, color: _quiet),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        item['perfume'] as String,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: _ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        "${item['shop']} · ${item['size']}",
                        style: const TextStyle(color: _quiet),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _price(item['price']),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: _ink,
                        ),
                      ),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 34),
                  child: Icon(Icons.chevron_right_rounded, color: _quiet),
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 1, thickness: 1, color: _line),
      ],
    );
  }
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({
    required this.item,
    this.showContact = false,
    this.confirm,
    this.decline,
    this.complete,
    this.onReviewRequester,
    this.onMessage,
    this.imageUrl,
  });

  final Map<String, dynamic> item;
  final bool showContact;
  final VoidCallback? confirm, decline, complete, onReviewRequester, onMessage;
  final String? imageUrl;

  static String _fmtDate(Object? v) {
    final s = '$v';
    return s.length >= 10 ? s.substring(0, 10) : s;
  }

  Widget _thumb() {
    final url = imageUrl;
    final fallback = Container(
      width: 72,
      height: 72,
      color: const Color(0xfff7f7f7),
      child: const Icon(Icons.spa_rounded, size: 26, color: _accent),
    );
    if (url == null || url.isEmpty) return fallback;
    final img = url.startsWith('http')
        ? Image.network(
            url,
            width: 72,
            height: 72,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback,
          )
        : Image.asset(
            url,
            width: 72,
            height: 72,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback,
          );
    return ClipRRect(borderRadius: BorderRadius.circular(12), child: img);
  }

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
      'completed' => (
        const Color(0xffe6f3eb),
        const Color(0xff266045),
        Icons.check_circle_rounded,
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
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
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
                const Spacer(),
                Text(
                  _fmtDate(item['created_at']),
                  style: const TextStyle(fontSize: 12, color: _quiet),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _thumb(),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item['perfume'] as String,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: _ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        "${item['shop']} · ${item['size']}",
                        style: const TextStyle(color: _quiet),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _price(item['price']),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (showContact) ...[
              const Divider(height: 24, color: _line),
              const Text('Customer contact', style: TextStyle(color: _quiet)),
              SelectableText(item['contact'] as String),
            ],
            const SizedBox(height: 8),
            SelectableText(
              "Request #${item['id']}",
              style: const TextStyle(fontSize: 12, color: _quiet),
            ),
            if ((item['discount'] as int? ?? 0) > 0)
              Text(
                "${item['loyalty_used'] == 1 ? 'Loyalty credit' : 'Promotion'} · −${_price(item['discount'])}",
              ),
            if (onMessage != null)
              TextButton.icon(
                onPressed: onMessage,
                icon: const Icon(Icons.chat_bubble_outline),
                label: const Text('Messages'),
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
            if (showContact && status == 'confirmed' && complete != null) ...[
              const SizedBox(height: 16),
              FilledButton(
                style: _primaryButton,
                onPressed: complete,
                child: const Text('Mark completed'),
              ),
            ],
            if (showContact &&
                status == 'completed' &&
                onReviewRequester != null) ...[
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: onReviewRequester,
                child: const Text('Review requester'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Tap-a-card detail dialog: request summary + status timeline. The
/// timeline comes from GET /requests/{id} (history recorded server-side).
class _RequestDetailDialog extends StatefulWidget {
  const _RequestDetailDialog({
    required this.item,
    this.imageUrl,
    this.onCancel,
  });
  final Map<String, dynamic> item;
  final String? imageUrl;
  final VoidCallback? onCancel;
  @override
  State<_RequestDetailDialog> createState() => _RequestDetailDialogState();
}

class _RequestDetailDialogState extends State<_RequestDetailDialog> {
  late final Future<dynamic> _future = _load();

  Future<dynamic> _load() async {
    try {
      return await _requestJson(
        'requests/${widget.item['id']}',
        await _ownerHeaders(),
      );
    } catch (_) {
      return null;
    }
  }

  Color _dotColor(String status) => switch (status) {
    'pending' => const Color(0xffb7791f),
    'confirmed' || 'completed' => const Color(0xff266045),
    'declined' || 'cancelled' => const Color(0xff8e2845),
    _ => _quiet,
  };

  String _actorLabel(String actor) => switch (actor) {
    'customer' => 'You',
    'shop' => widget.item['shop'] as String? ?? 'Shop',
    'admin' => 'Scently',
    'expired' => 'Expired after 48 hours',
    _ => actor,
  };

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final status = item['status'] as String;
    return AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text(
        'Request details',
        style: TextStyle(fontWeight: FontWeight.w700, color: _ink),
      ),
      content: SizedBox(
        width: 460,
        child: FutureBuilder<dynamic>(
          future: _future,
          builder: (context, snapshot) {
            final detail = snapshot.data as Map?;
            final history = detail == null
                ? const []
                : List<Map<String, dynamic>>.from(
                    (detail['history'] as List?) ?? [],
                  );
            final requesterReview = detail?['requester_review'] as Map?;
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item['perfume'] as String,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    "${item['shop']} · ${item['size']} · ${_price(item['price'])}",
                    style: const TextStyle(color: _quiet),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Status history',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (snapshot.connectionState != ConnectionState.done)
                    const Center(child: CircularProgressIndicator())
                  else if (history.isEmpty)
                    Text(
                      'Status: ${status[0].toUpperCase()}${status.substring(1)}',
                      style: const TextStyle(color: _quiet),
                    )
                  else
                    for (final h in history)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 14,
                              height: 14,
                              margin: const EdgeInsets.only(top: 3),
                              decoration: BoxDecoration(
                                color: _dotColor(h['to_status'] as String),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    (h['to_status'] as String)[0]
                                            .toUpperCase() +
                                        (h['to_status'] as String).substring(1),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: _ink,
                                    ),
                                  ),
                                  Text(
                                    '${_actorLabel(h['actor'] as String)} · ${h['created_at']}',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: _quiet,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                  if (requesterReview != null) ...[
                    const SizedBox(height: 16),
                    _RequestSurface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Shop’s review of you',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: _ink,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              for (var i = 1; i <= 5; i++)
                                Icon(
                                  i <=
                                          ((requesterReview['rating'] as num?)
                                                  ?.toInt() ??
                                              0)
                                      ? Icons.star_rounded
                                      : Icons.star_border_rounded,
                                  size: 14,
                                  color:
                                      i <=
                                          ((requesterReview['rating'] as num?)
                                                  ?.toInt() ??
                                              0)
                                      ? _accent
                                      : _quiet,
                                ),
                            ],
                          ),
                          if (((requesterReview['body'] as String?) ?? '')
                              .isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(requesterReview['body'] as String),
                          ],
                          const SizedBox(height: 6),
                          Text(
                            '${requesterReview['author_name']} · ${requesterReview['created_at']}',
                            style: const TextStyle(fontSize: 12, color: _quiet),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => _ChatPage(requestId: item['id'] as String),
            ),
          ),
          child: const Text('Messages'),
        ),
        if (widget.onCancel != null &&
            (status == 'pending' || status == 'confirmed'))
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              widget.onCancel?.call();
            },
            style: TextButton.styleFrom(foregroundColor: _accent),
            child: const Text('Cancel request'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

/// Airbnb-style account page: log in or create an account so sample
/// requests, wishlist and reviews follow the user across devices.
class AuthPage extends StatefulWidget {
  const AuthPage({super.key});
  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _register = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    final password = _password.text;
    if (!email.contains('@')) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    if (password.length < 8) {
      setState(() => _error = 'Password must be at least 8 characters.');
      return;
    }
    if (_register && _name.text.trim().isEmpty) {
      setState(() => _error = 'Enter your name.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await _authCall(
        _register ? 'auth/register' : 'auth/login',
        {
          'email': email,
          'password': password,
          if (_register) 'name': _name.text.trim(),
        },
      );
      await saveAuthSession(
        result['token'] as String,
        Map<String, dynamic>.from(result['user'] as Map),
        result['refresh_token'] as String,
      );
      await claimGuestData();
      if (mounted) Navigator.pop(context, true);
    } on RequestError catch (problem) {
      if (mounted) {
        setState(() {
          _error = problem.message;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    appBar: _requestBar(_register ? 'Create your account' : 'Log in'),
    body: _RequestPageBody(
      maxWidth: 560,
      children: [
        _PageHeading(
          title: _register ? 'Create your account' : 'Log in to Scently',
          subtitle:
              'Your sample requests, wishlist and reviews follow your account.',
        ),
        if (_register) ...[
          TextField(
            controller: _name,
            enabled: !_busy,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Name',
              border: _fieldBorder,
            ),
          ),
          const SizedBox(height: 16),
        ],
        TextField(
          controller: _email,
          enabled: !_busy,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          decoration: InputDecoration(labelText: 'Email', border: _fieldBorder),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _password,
          enabled: !_busy,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'Password',
            border: _fieldBorder,
            errorText: _error,
            errorMaxLines: 3,
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 20),
        FilledButton(
          style: _primaryButton,
          onPressed: _busy ? null : _submit,
          child: Text(
            _busy
                ? 'Please wait…'
                : _register
                ? 'Create account'
                : 'Log in',
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                    _register = !_register;
                    _error = null;
                  }),
            style: TextButton.styleFrom(
              foregroundColor: _ink,
              padding: EdgeInsets.zero,
              textStyle: const TextStyle(
                fontWeight: FontWeight.w600,
                decoration: TextDecoration.underline,
              ),
            ),
            child: Text(
              _register
                  ? 'Already have an account? Log in'
                  : 'New to Scently? Create an account',
            ),
          ),
        ),
      ],
    ),
  );
}

/// Reviews for one perfume + write-a-review form. The form only appears
/// when the current device/account has a *completed* sample request for
/// this perfume (the server enforces the same rule); otherwise a helpful
/// notice (and a Request sample button when possible) is shown instead
/// of a form that would just fail.
class PerfumeReviewsSection extends StatefulWidget {
  final String perfumeId;
  final VoidCallback? onRequestSample;
  final bool canRequestSample;
  const PerfumeReviewsSection({
    super.key,
    required this.perfumeId,
    this.onRequestSample,
    this.canRequestSample = false,
  });
  @override
  State<PerfumeReviewsSection> createState() => _PerfumeReviewsSectionState();
}

class _PerfumeReviewsSectionState extends State<PerfumeReviewsSection> {
  late Future<({Map<String, dynamic> reviews, List<dynamic> requests})>
  _future = _loadAll();
  final _body = TextEditingController();
  int _rating = 5;
  bool _sending = false;
  String? _error;

  Future<({Map<String, dynamic> reviews, List<dynamic> requests})>
  _loadAll() async {
    final reviews = await fetchReviews(widget.perfumeId);
    List<dynamic> requests = const [];
    try {
      requests = await _request() as List;
    } catch (_) {
      requests = const [];
    }
    return (reviews: reviews, requests: requests);
  }

  @override
  void dispose() {
    _body.dispose();
    super.dispose();
  }

  void _reload() => setState(() => _future = _loadAll());

  Future<void> _submit() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await submitReview(widget.perfumeId, _rating, _body.text.trim());
      _body.clear();
      setState(() => _rating = 5);
      _reload();
    } on RequestError catch (problem) {
      setState(() => _error = problem.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _starsRow(double? rating, {bool selectable = false}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 1; i <= 5; i++)
        if (selectable)
          IconButton(
            tooltip: '$i stars',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            iconSize: 28,
            onPressed: _sending ? null : () => setState(() => _rating = i),
            icon: Icon(
              i <= _rating ? Icons.star_rounded : Icons.star_border_rounded,
              color: i <= _rating ? _accent : _quiet,
            ),
          )
        else
          Icon(
            rating != null && i <= rating.round()
                ? Icons.star_rounded
                : Icons.star_border_rounded,
            size: 14,
            color: rating != null && i <= rating.round() ? _accent : _quiet,
          ),
    ],
  );

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _future,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox(
          height: 120,
          child: Center(child: CircularProgressIndicator()),
        );
      }
      final loaded = snapshot.data;
      final data = loaded?.reviews;
      final myRequests = loaded?.requests ?? const [];
      final reviews = data == null
          ? const <Map<String, dynamic>>[]
          : List<Map<String, dynamic>>.from(data['reviews'] as List);
      final count = data?['count'] as int? ?? reviews.length;
      final average = (data?['average'] as num?)?.toDouble();
      final completed = myRequests.any(
        (r) =>
            r is Map &&
            r['perfume_id'] == widget.perfumeId &&
            r['status'] == 'completed',
      );
      String? activeStatus;
      for (final r in myRequests) {
        if (r is Map && r['perfume_id'] == widget.perfumeId) {
          final st = r['status'] as String;
          if (st == 'pending' || st == 'confirmed') activeStatus = st;
        }
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (snapshot.hasError)
            _RequestNotice(
              icon: Icons.cloud_off_outlined,
              text: 'Could not load reviews. Pull down on the page to retry.',
            )
          else if (count == 0)
            const Text('No reviews yet.', style: TextStyle(color: _quiet))
          else ...[
            Row(
              children: [
                _starsRow(average),
                const SizedBox(width: 8),
                Text(
                  average?.toStringAsFixed(2) ?? '—',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                ),
                Text(
                  ' · $count reviews',
                  style: const TextStyle(color: _quiet),
                ),
              ],
            ),
            const SizedBox(height: 14),
            for (final r in reviews.take(10)) ...[
              _RequestSurface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          r['author_name'] as String? ?? 'Guest',
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            color: _ink,
                          ),
                        ),
                        const SizedBox(width: 10),
                        _starsRow((r['rating'] as num).toDouble()),
                      ],
                    ),
                    if (((r['body'] as String?) ?? '').isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(r['body'] as String),
                    ],
                    const SizedBox(height: 6),
                    if ((r['shop_reply'] as String? ?? '').isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text("Shop response: ${r['shop_reply']}"),
                      ),
                    if (r['id'] != null)
                      TextButton(
                        onPressed: () async {
                          var message = 'Review reported.';
                          try {
                            await _requestJson(
                              'reviews/${r['id']}/report',
                              await _ownerHeaders(),
                              {},
                              'POST',
                            );
                          } on RequestError catch (error) {
                            message = error.message;
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context)
                                .showSnackBar(SnackBar(content: Text(message)));
                          }
                        },
                        child: const Text('Report review'),
                      ),
                    Text(
                      r['created_at'] as String? ?? '',
                      style: const TextStyle(fontSize: 12, color: _quiet),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
          const SizedBox(height: 18),
          if (completed) ...[
            const Text(
              'Write a review',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: _ink,
              ),
            ),
            const SizedBox(height: 8),
            _starsRow(null, selectable: true),
            const SizedBox(height: 8),
            TextField(
              controller: _body,
              enabled: !_sending,
              maxLength: 500,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: 'Your review',
                border: _fieldBorder,
                errorText: _error,
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              style: _primaryButton,
              onPressed: _sending ? null : _submit,
              child: Text(_sending ? 'Sending…' : 'Submit review'),
            ),
          ] else
            _RequestSurface(
              child: Row(
                children: [
                  const Icon(Icons.star_border_rounded, color: _quiet),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          activeStatus != null
                              ? 'Your sample is $activeStatus — you can write a review after it is completed.'
                              : 'Complete a sample request to write a review.',
                          style: const TextStyle(color: _quiet),
                        ),
                        if (widget.canRequestSample &&
                            widget.onRequestSample != null) ...[
                          const SizedBox(height: 10),
                          FilledButton(
                            style: _primaryButton,
                            onPressed: widget.onRequestSample,
                            child: const Text('Request a sample'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

/// One row in the shop's "My products" list.
class _ProductRow extends StatelessWidget {
  const _ProductRow({required this.product, this.imageUrl, this.onTap});
  final Map<String, dynamic> product;
  final String? imageUrl;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final published = product['published'] == true;
    final offers = (product['offers'] as List?) ?? const [];
    int? cheapest;
    for (final o in offers) {
      final price = (o as Map)['price'] as int?;
      if (price != null && (cheapest == null || price < cheapest)) {
        cheapest = price;
      }
    }
    final fallback = Container(
      width: 72,
      height: 72,
      color: const Color(0xfff7f7f7),
      child: const Icon(Icons.spa_rounded, size: 26, color: _accent),
    );
    final url = imageUrl;
    return _RequestSurface(
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: url == null || url.isEmpty
                  ? fallback
                  : url.startsWith('http')
                  ? Image.network(
                      url,
                      width: 72,
                      height: 72,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => fallback,
                    )
                  : Image.asset(
                      url,
                      width: 72,
                      height: 72,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => fallback,
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    product['name'] as String? ?? '',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    "${product['brand']} · ${product['family']}",
                    style: const TextStyle(color: _quiet),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      DecoratedBox(
                        decoration: ShapeDecoration(
                          color: published
                              ? const Color(0xffe6f3eb)
                              : const Color(0xfffff2df),
                          shape: const StadiumBorder(),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          child: Text(
                            published ? 'Published' : 'Draft',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: published
                                  ? const Color(0xff266045)
                                  : const Color(0xff775016),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          offers.isEmpty
                              ? 'No offers yet'
                              : cheapest != null
                              ? '${offers.length} offers · from ${_price(cheapest)}'
                              : '${offers.length} offers',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: _quiet),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: _quiet),
          ],
        ),
      ),
    );
  }
}

/// Create/edit a shop product and manage its sample offers — the
/// host-listing flow (draft → add offer → publish).
class ShopProductPage extends StatefulWidget {
  const ShopProductPage({super.key, required this.sessionKey, this.product});
  final String sessionKey;
  final Map<String, dynamic>? product;
  @override
  State<ShopProductPage> createState() => _ShopProductPageState();
}

class _ShopProductPageState extends State<ShopProductPage> {
  final _brand = TextEditingController();
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _notes = TextEditingController();
  final _urlText = TextEditingController();
  List<String> _imageUrls = [];
  bool _uploading = false;
  final _offerSize = TextEditingController();
  final _offerPrice = TextEditingController();
  final _offerStock = TextEditingController();
  final _offerChannel = TextEditingController();
  final _offerContact = TextEditingController();
  String _family = 'Floral';
  String _occasion = 'Everyday';
  bool _offerAvailable = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _product;

  Map<String, String> get _headers => {
    'Authorization': 'Bearer ${widget.sessionKey}',
  };
  bool get _isNew => _product == null;
  bool get _published => _product?['published'] == true;
  List<Map<String, dynamic>> get _offers => _product == null
      ? const []
      : [
          for (final o in (_product!['offers'] as List?) ?? const [])
            Map<String, dynamic>.from(o as Map),
        ];

  @override
  void initState() {
    super.initState();
    _product = widget.product;
    final p = widget.product;
    if (p != null) {
      _brand.text = p['brand'] as String? ?? '';
      _name.text = p['name'] as String? ?? '';
      _description.text =
          (p['descriptionEn'] ?? p['description'] ?? '') as String;
      _notes.text = ((p['notes'] as List?) ?? const []).join(', ');
      _imageUrls = [
        for (final x in (p['images'] as List?) ?? const []) x as String,
      ];
      _family = p['family'] as String? ?? 'Floral';
      _occasion = p['occasion'] as String? ?? 'Everyday';
    }
  }

  @override
  void dispose() {
    for (final c in [
      _brand,
      _name,
      _description,
      _notes,
      _urlText,
      _offerSize,
      _offerPrice,
      _offerStock,
      _offerChannel,
      _offerContact,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _refresh() async {
    final result = await _requestJson('shop/products', _headers);
    for (final e in result as List) {
      final m = Map<String, dynamic>.from(e as Map);
      if (m['id'] == _product?['id']) {
        if (mounted) setState(() => _product = m);
        return;
      }
    }
  }

  Future<bool> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      return true;
    } on RequestError catch (problem) {
      if (mounted) setState(() => _error = problem.message);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _absUrl(String url) => url.startsWith('/')
      ? '${apiBase.replaceFirst(RegExp(r'/+$'), '')}$url'
      : url;

  Widget _photoThumb(String url) {
    final src = _absUrl(url);
    final fallback = Container(
      width: 92,
      height: 92,
      color: const Color(0xfff7f7f7),
      child: const Icon(Icons.image_outlined, size: 26, color: _quiet),
    );
    final img = src.startsWith('http')
        ? Image.network(
            src,
            width: 92,
            height: 92,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback,
          )
        : Image.asset(
            src,
            width: 92,
            height: 92,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback,
          );
    return Stack(
      children: [
        ClipRRect(borderRadius: BorderRadius.circular(12), child: img),
        Positioned(
          top: 4,
          right: 4,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _busy ? null : () => setState(() => _imageUrls.remove(url)),
            child: Container(
              width: 26,
              height: 26,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Color(0x33000000),
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: const Icon(Icons.close_rounded, size: 16, color: _accent),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _pickAndUploadPhotos() async {
    List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: FileType.image,
        compressionQuality: 80,
      );
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open the file picker.');
      return;
    }
    if (files.isEmpty || !mounted) return;
    setState(() {
      _uploading = true;
      _busy = true;
      _error = null;
    });
    for (final file in files) {
      try {
        final bytes = await file.readAsBytes();
        if (bytes.length > 10 * 1024 * 1024) {
          if (mounted) {
            final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(1);
            setState(() => _error = '${file.name} is $mb MB (max 10 MB).');
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('${file.name} is too large (max 10 MB).')),
            );
          }
          continue;
        }
        final url = await uploadShopPhoto(
          widget.sessionKey,
          bytes,
          filename: file.name,
        );
        if (mounted) setState(() => _imageUrls = [..._imageUrls, url]);
      } on RequestError catch (problem) {
        if (mounted) {
          setState(() => _error = problem.message);
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(problem.message)));
        }
      } catch (_) {
        if (mounted) {
          setState(() => _error = 'Could not upload the photo.');
        }
      }
    }
    if (mounted) {
      setState(() {
        _uploading = false;
        _busy = false;
      });
    }
  }

  Widget _photosSection() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text(
        'Photos',
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: _ink,
        ),
      ),
      const SizedBox(height: 10),
      if (_imageUrls.isEmpty)
        const Text('No photos yet.', style: TextStyle(color: _quiet))
      else
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [for (final url in _imageUrls) _photoThumb(url)],
        ),
      const SizedBox(height: 12),
      Row(
        children: [
          FilledButton.icon(
            style: _primaryButton,
            onPressed: _busy ? null : _pickAndUploadPhotos,
            icon: _uploading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.cloud_upload_outlined, size: 18),
            label: Text(_uploading ? 'Uploading…' : 'Upload photo'),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: _urlText,
              enabled: !_busy,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Photo URL or asset path',
                border: _fieldBorder,
              ),
              onSubmitted: (_) {
                final value = _urlText.text.trim();
                if (value.isNotEmpty) {
                  setState(() {
                    _imageUrls = [..._imageUrls, value];
                    _urlText.clear();
                  });
                }
              },
            ),
          ),
        ],
      ),
    ],
  );

  Future<void> _save() async {
    if (_brand.text.trim().isEmpty || _name.text.trim().isEmpty) {
      setState(() => _error = 'Enter the brand and name.');
      return;
    }
    final body = <String, Object>{
      'brand': _brand.text.trim(),
      'name': _name.text.trim(),
      'family': _family,
      'occasion': _occasion,
      'description': _description.text.trim(),
      'description_en': _description.text.trim(),
      'notes': [
        for (final n in _notes.text.split(','))
          if (n.trim().isNotEmpty) n.trim(),
      ],
      'images': _imageUrls,
    };
    final ok = await _run(() async {
      final result = await _requestJson(
        _isNew ? 'shop/products' : 'shop/products/${_product!['id']}',
        _headers,
        body,
        _isNew ? 'POST' : 'PATCH',
      );
      if (mounted) {
        setState(() => _product = Map<String, dynamic>.from(result as Map));
      }
    });
    if (ok && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Product saved')));
    }
  }

  Future<void> _addOffer() async {
    final price = int.tryParse(_offerPrice.text.trim());
    if (_offerSize.text.trim().isEmpty || price == null || price <= 0) {
      setState(() => _error = 'Enter an offer size and a valid price.');
      return;
    }
    final stock = int.tryParse(_offerStock.text.trim());
    if ((productionBuild || _offerStock.text.trim().isNotEmpty) &&
        (stock == null || stock < 0)) {
      setState(() => _error = 'Enter a non-negative stock count.');
      return;
    }
    final ok = await _run(() async {
      await _requestJson('shop/products/${_product!['id']}/offers', _headers, {
        'size': _offerSize.text.trim(),
        'price': price,
        'stock': ?stock,
        'channel': _offerChannel.text.trim(),
        'contact': _offerContact.text.trim(),
        'available': _offerAvailable,
      }, 'POST');
      await _refresh();
    });
    if (ok && mounted) {
      _offerSize.clear();
      _offerPrice.clear();
      _offerStock.clear();
      _offerChannel.clear();
      _offerContact.clear();
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Offer added')));
    }
  }

  Future<void> _editOffer(Map<String, dynamic> offer) async {
    final size = TextEditingController(text: offer['size'] as String? ?? '');
    final price = TextEditingController(text: '${offer['price'] ?? ''}');
    final stock = TextEditingController(text: '${offer['stock'] ?? ''}');
    final channel = TextEditingController(
      text: offer['channel'] as String? ?? '',
    );
    final contact = TextEditingController(
      text: offer['contact'] as String? ?? '',
    );
    var available = offer['available'] == true;
    String? dialogError;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          backgroundColor: Colors.white,
          title: const Text('Edit offer'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: size,
                  decoration: InputDecoration(
                    labelText: 'Size',
                    border: _fieldBorder,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: price,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Price (MMK)',
                    border: _fieldBorder,
                    errorText: dialogError,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: stock,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Stock available',
                    border: _fieldBorder,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: channel,
                  decoration: InputDecoration(
                    labelText: 'Channel',
                    border: _fieldBorder,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: contact,
                  decoration: InputDecoration(
                    labelText: 'Contact',
                    border: _fieldBorder,
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Available'),
                  value: available,
                  onChanged: (v) => update(() => available = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Go back'),
            ),
            FilledButton(
              style: _primaryButton,
              onPressed: () async {
                final parsed = int.tryParse(price.text.trim());
                if (size.text.trim().isEmpty || parsed == null || parsed <= 0) {
                  update(() => dialogError = 'Enter a size and valid price.');
                  return;
                }
                final count = int.tryParse(stock.text.trim());
                if ((productionBuild || stock.text.trim().isNotEmpty) &&
                    (count == null || count < 0)) {
                  update(
                    () => dialogError = 'Enter a non-negative stock count.',
                  );
                  return;
                }
                try {
                  await _requestJson('shop/offers/${offer['id']}', _headers, {
                    'size': size.text.trim(),
                    'price': parsed,
                    'stock': ?count,
                    'channel': channel.text.trim(),
                    'contact': contact.text.trim(),
                    'available': available,
                  }, 'PATCH');
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } on RequestError catch (problem) {
                  update(() => dialogError = problem.message);
                }
              },
              child: const Text('Save offer'),
            ),
          ],
        ),
      ),
    );
    size.dispose();
    price.dispose();
    stock.dispose();
    channel.dispose();
    contact.dispose();
    if (ok == true) await _refresh();
  }

  Future<void> _deleteOffer(Map<String, dynamic> offer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        title: const Text('Delete this offer?'),
        content: Text("${offer['size']} · ${_price(offer['price'])}"),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Go back'),
          ),
          FilledButton(
            style: _primaryButton,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      await _requestJson(
        'shop/offers/${offer['id']}',
        _headers,
        const {},
        'DELETE',
      );
      await _refresh();
    });
  }

  Future<void> _togglePublish() async {
    final action = _published ? 'unpublish' : 'publish';
    await _run(() async {
      await _requestJson(
        'shop/products/${_product!['id']}/$action',
        _headers,
        const {},
        'POST',
      );
      await _refresh();
    });
  }

  Future<void> _deleteProduct() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        title: const Text('Delete this product?'),
        content: const Text(
          'It will be removed from the catalog. Past requests keep their history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Go back'),
          ),
          FilledButton(
            style: _primaryButton,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await _run(() async {
      await _requestJson(
        'shop/products/${_product!['id']}',
        _headers,
        const {},
        'DELETE',
      );
    });
    if (ok && mounted) Navigator.pop(context, true);
  }

  Widget _chips(
    List<String> options,
    String selected,
    ValueChanged<String> onSelect,
  ) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final value in options)
        ChoiceChip(
          label: Text(
            value,
            style: TextStyle(
              color: selected == value ? Colors.white : _ink,
              fontWeight: FontWeight.w600,
            ),
          ),
          showCheckmark: false,
          shape: const StadiumBorder(),
          selectedColor: _ink,
          side: BorderSide(color: selected == value ? _ink : _line),
          selected: selected == value,
          onSelected: (_) => onSelect(value),
        ),
    ],
  );

  Widget _field(
    TextEditingController controller,
    String label, {
    int maxLines = 1,
    String? helper,
    TextInputType? keyboard,
  }) => TextField(
    controller: controller,
    enabled: !_busy,
    maxLines: maxLines,
    keyboardType: keyboard,
    autocorrect: false,
    decoration: InputDecoration(
      labelText: label,
      helperText: helper,
      border: _fieldBorder,
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    appBar: _requestBar(_isNew ? 'New product' : 'Edit product'),
    body: _RequestPageBody(
      maxWidth: 760,
      children: [
        _PageHeading(
          title: _isNew ? 'Add a product' : 'Edit product',
          subtitle: _isNew
              ? 'Create the listing, add a sample offer, then publish it.'
              : 'Update the listing and its sample offers.',
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) ...[
          _RequestNotice(icon: Icons.info_outline, text: _error!),
          const SizedBox(height: 16),
        ],
        _field(_brand, 'Brand'),
        const SizedBox(height: 16),
        _field(_name, 'Name'),
        const SizedBox(height: 20),
        const Text(
          'Scent family',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: _ink,
          ),
        ),
        const SizedBox(height: 8),
        _chips(
          ['Floral', 'Fresh', 'Woody', 'Musk'],
          _family,
          (v) => setState(() => _family = v),
        ),
        const SizedBox(height: 20),
        const Text(
          'Occasion',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: _ink,
          ),
        ),
        const SizedBox(height: 8),
        _chips(
          ['Everyday', 'Work / school', 'Evening / event'],
          _occasion,
          (v) => setState(() => _occasion = v),
        ),
        const SizedBox(height: 20),
        _field(_description, 'Description', maxLines: 4),
        const SizedBox(height: 16),
        _field(_notes, 'Notes (comma separated)'),
        const SizedBox(height: 16),
        _photosSection(),
        const SizedBox(height: 20),
        FilledButton(
          style: _primaryButton,
          onPressed: _busy ? null : _save,
          child: Text(
            _busy
                ? 'Saving…'
                : _isNew
                ? 'Create product'
                : 'Save changes',
          ),
        ),
        if (!_isNew) ...[
          const SizedBox(height: 28),
          const Text(
            'Sample offers',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: _ink,
            ),
          ),
          const SizedBox(height: 12),
          if (_offers.isEmpty)
            const _RequestNotice(
              icon: Icons.inbox_outlined,
              text: 'No offers yet. Add one below.',
            )
          else
            for (final o in _offers)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _RequestSurface(
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              "${o['size']} · ${_price(o['price'])}",
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                color: _ink,
                              ),
                            ),
                            Text(
                              '${o['available'] == true ? 'Available' : 'Unavailable'} · ${o['channel'] ?? ''}',
                              style: const TextStyle(color: _quiet),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Edit offer',
                        onPressed: _busy ? null : () => _editOffer(o),
                        icon: const Icon(Icons.edit_outlined, color: _quiet),
                      ),
                      IconButton(
                        tooltip: 'Delete offer',
                        onPressed: _busy ? null : () => _deleteOffer(o),
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          color: _accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          const SizedBox(height: 16),
          _field(_offerSize, 'Offer size (e.g. 2 ml)'),
          const SizedBox(height: 16),
          _field(_offerPrice, 'Price (MMK)', keyboard: TextInputType.number),
          const SizedBox(height: 12),
          _field(
            _offerStock,
            'Stock available',
            keyboard: TextInputType.number,
          ),
          const SizedBox(height: 16),
          _field(_offerChannel, 'Channel (e.g. Messenger)'),
          const SizedBox(height: 16),
          _field(_offerContact, 'Contact link or number'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Available'),
            value: _offerAvailable,
            onChanged: _busy
                ? null
                : (v) => setState(() => _offerAvailable = v),
          ),
          FilledButton(
            style: _primaryButton,
            onPressed: _busy ? null : _addOffer,
            child: const Text('Add offer'),
          ),
          const SizedBox(height: 24),
          if (_published)
            OutlinedButton(
              onPressed: _busy ? null : _togglePublish,
              child: const Text('Unpublish product'),
            )
          else
            FilledButton(
              style: _primaryButton,
              onPressed: _busy ? null : _togglePublish,
              child: const Text('Publish product'),
            ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _busy ? null : _deleteProduct,
              style: TextButton.styleFrom(
                foregroundColor: _accent,
                padding: EdgeInsets.zero,
              ),
              child: const Text('Delete product'),
            ),
          ),
        ],
      ],
    ),
  );
}

Future<void> changeScentlyPassword(String current, String next) async {
  await _requestJson('auth/password', await _ownerHeaders(), {
    'current_password': current,
    'new_password': next,
  }, 'POST');
  final prefs = await SharedPreferences.getInstance();
  for (final key in ['auth_token', 'auth_refresh', 'auth_user']) {
    await prefs.remove(key);
  }
}

Future<void> deleteScentlyAccount(String password) async {
  await _requestJson('auth/account', await _ownerHeaders(), {
    'password': password,
  }, 'DELETE');
  final prefs = await SharedPreferences.getInstance();
  for (final key in [
    'auth_token',
    'auth_refresh',
    'auth_user',
    'saved',
    'notes',
  ]) {
    await prefs.remove(key);
  }
}

Future<List<Map<String, dynamic>>> adminRecords(
  String section, {
  Map<String, Object>? change,
}) async {
  final result = await _requestJson(
    'admin/$section',
    await _ownerHeaders(),
    change,
  );
  return List<Map<String, dynamic>>.from(result as List);
}

Future<Map<String, dynamic>> loyaltyProgress() async {
  final result = await _requestJson('loyalty', await _ownerHeaders());
  return Map<String, dynamic>.from(result as Map);
}

class _ChatPage extends StatefulWidget {
  const _ChatPage({required this.requestId, this.shopHeaders});

  final String requestId;
  final Map<String, String>? shopHeaders;

  @override
  State<_ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<_ChatPage> {
  final input = TextEditingController();
  late Future<List<dynamic>> messages = fetch();
  bool sending = false;

  Future<List<dynamic>> fetch([String? message]) async {
    final path =
        "${widget.shopHeaders == null ? '' : 'shop/'}requests/${widget.requestId}/messages";
    final result = await _requestJson(
      path,
      widget.shopHeaders ?? await _ownerHeaders(),
      message == null ? null : {'message': message},
    );
    return result as List<dynamic>;
  }

  Future<void> send() async {
    final message = input.text.trim();
    if (sending || message.isEmpty) return;
    setState(() => sending = true);
    try {
      final data = await fetch(message);
      if (!mounted) return;
      input.clear();
      setState(() => messages = Future.value(data));
    } on RequestError catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: _requestBar(
      'Request messages',
      refresh: () => setState(() => messages = fetch()),
    ),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: FutureBuilder(
              future: messages,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return const Center(
                    child: Text(
                      'Could not load messages. Tap Refresh to try again.',
                    ),
                  );
                }
                final data = snapshot.data ?? [];
                if (data.isEmpty) {
                  return const Center(child: Text('No messages yet.'));
                }
                return ListView(
                  reverse: true,
                  padding: const EdgeInsets.all(20),
                  children: [
                    for (final message in data.reversed)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _RequestSurface(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "${message['sender'] == 'shop' ? 'Shop' : 'Customer'} · ${message['created_at']} UTC",
                                style: const TextStyle(color: _quiet),
                              ),
                              SelectableText(message['body'] as String),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: input,
                    maxLength: 1000,
                    maxLines: 3,
                    minLines: 1,
                    enabled: !sending,
                    decoration: const InputDecoration(
                      labelText: 'Message',
                      border: _fieldBorder,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: sending ? null : send,
                  tooltip: 'Send',
                  icon: const Icon(Icons.send_outlined),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _ShopReviewPage extends StatefulWidget {
  const _ShopReviewPage({required this.headers});

  final Map<String, String> headers;

  @override
  State<_ShopReviewPage> createState() => _ShopReviewPageState();
}

class _ShopReviewPageState extends State<_ShopReviewPage> {
  late Future<dynamic> reviews = _requestJson('shop/reviews', widget.headers);

  void refresh() =>
      setState(() => reviews = _requestJson('shop/reviews', widget.headers));

  Future<void> respond(Map review) async {
    var reply = review['shop_reply'] as String? ?? '';
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reply to review'),
        content: TextFormField(
          initialValue: reply,
          maxLength: 1000,
          maxLines: 4,
          onChanged: (value) => reply = value,
          decoration: const InputDecoration(labelText: 'Public reply'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save reply'),
          ),
        ],
      ),
    );
    if (save != true || !mounted) return;
    try {
      await _requestJson("shop/reviews/${review['id']}/reply", widget.headers, {
        'reply': reply,
      }, 'POST');
      if (mounted) refresh();
    } on RequestError catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: _requestBar('Customer reviews', refresh: refresh),
    body: FutureBuilder(
      future: reviews,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return const Center(child: Text('Could not load reviews.'));
        }
        final items = snapshot.data as List? ?? [];
        if (items.isEmpty) {
          return const Center(child: Text('No customer reviews yet.'));
        }
        return _RequestPageBody(
          children: [
            for (final review in items)
              ListTile(
                title: Text("${review['perfume']} · ${review['rating']} ★"),
                subtitle: Text("${review['body']}\n${review['shop_reply']}"),
                trailing: TextButton(
                  onPressed: () => respond(review as Map),
                  child: const Text('Reply'),
                ),
              ),
          ],
        );
      },
    ),
  );
}
