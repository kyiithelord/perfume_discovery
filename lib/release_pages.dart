import 'package:flutter/material.dart';

import 'sample_requests.dart';

const supportEmail = String.fromEnvironment('SCENTLY_SUPPORT_EMAIL');

class LegalPage extends StatelessWidget {
  const LegalPage({super.key, required this.privacy});

  final bool privacy;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(privacy ? 'Privacy Policy' : 'Terms of Service'),
    ),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (privacy) ...[
              const Text(
                'Scently stores your account name, email, password hash, session records, guest request identifier, sample requests, chats, wishlist and reviews on its server. Request participants can read their own chat. Tasting notes are stored on your device.',
              ),
              const SizedBox(height: 16),
              const Text(
                'The shop you request a sample from can see your request and the contact details you submit. Your review and display name may appear publicly with the perfume. Our email provider processes addresses and messages needed to deliver request updates. When diagnostics are enabled, Scently receives error types and technical fingerprints without message text or account identifiers.',
              ),
              const SizedBox(height: 16),
              const Text(
                'Delete your account from Account → Delete account. A shop may retain its own communications with you. Database backups are retained according to the deployed service’s published retention policy.',
              ),
            ] else ...[
              const Text(
                'Scently helps you discover perfumes and request samples from independent shops. Requests are subject to shop confirmation and availability. Contact details are shared with the relevant shop so it can respond.',
              ),
              const SizedBox(height: 16),
              const Text(
                'The shop handles payment, shipping and any refunds directly under its stated terms. You can cancel a pending or confirmed request in Scently. For payments already made to a shop, contact that shop about refunds.',
              ),
            ],
            if (supportEmail.isNotEmpty) ...[
              const SizedBox(height: 16),
              SelectableText('Contact Scently at $supportEmail.'),
            ],
          ],
        ),
      ),
    ),
  );
}

Future<bool> confirmAccountDeletion(BuildContext context) async {
  var password = '';
  var busy = false;
  String? error;
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => PopScope(
            canPop: !busy,
            child: AlertDialog(
              title: const Text('Delete account?'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Your account, requests, wishlist and reviews will be removed.',
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    obscureText: true,
                    enabled: !busy,
                    onChanged: (value) => password = value,
                    decoration: InputDecoration(
                      labelText: 'Password',
                      errorText: error,
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: busy ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          if (password.isEmpty) {
                            update(() => error = 'Enter your password.');
                            return;
                          }
                          update(() => busy = true);
                          try {
                            await deleteScentlyAccount(password);
                            if (context.mounted) Navigator.pop(context, true);
                          } on RequestError catch (e) {
                            if (context.mounted) {
                              update(() {
                                error = e.message;
                                busy = false;
                              });
                            }
                          }
                        },
                  child: Text(busy ? 'Deleting…' : 'Delete account'),
                ),
              ],
            ),
          ),
        ),
      ) ??
      false;
}

class ReleaseAdminPage extends StatefulWidget {
  const ReleaseAdminPage({super.key});

  @override
  State<ReleaseAdminPage> createState() => _ReleaseAdminPageState();
}

class _ReleaseAdminPageState extends State<ReleaseAdminPage> {
  String section = 'shops';
  late Future<List<Map<String, dynamic>>> rows = adminRecords(section);
  bool saving = false;

  Future<void> change(Map<String, dynamic> row, bool enabled) async {
    final target = section;
    String email = row['notification_email'] as String? ?? '';
    if (target == 'shops' && enabled) {
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Approve ${row['name']}?'),
          content: TextFormField(
            initialValue: email,
            onChanged: (value) => email = value.trim(),
            decoration: const InputDecoration(
              labelText: 'Shop notification email',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Approve shop'),
            ),
          ],
        ),
      );
      if (!mounted || approved != true) return;
    }
    String? rights;
    if (target == 'catalog' && enabled) {
      rights = await showDialog<String>(
        context: context,
        builder: (context) {
          var value = row['photo_license'] as String? ?? '';
          return AlertDialog(
            title: const Text('Publish perfume'),
            content: TextFormField(
              initialValue: value,
              onChanged: (text) => value = text.trim(),
              maxLength: 400,
              decoration: const InputDecoration(
                labelText: 'Photo rights reference',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, value),
                child: const Text('Publish'),
              ),
            ],
          );
        },
      );
      if (!mounted || rights == null) return;
    }
    setState(() => saving = true);
    try {
      final updated = await adminRecords(
        target,
        change: {
          'id': row['id'] as Object,
          'enabled': enabled,
          if (target == 'shops') 'notification_email': email,
          'photo_license': ?rights,
        },
      );
      if (mounted) setState(() => rows = Future.value(updated));
    } on RequestError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scently admin')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1000),
        child: Column(
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final label in [
                  'shops',
                  'catalog',
                  'requests',
                  'reviews',
                  'diagnostics',
                ])
                  ChoiceChip(
                    label: Text(label[0].toUpperCase() + label.substring(1)),
                    selected: section == label,
                    onSelected: saving
                        ? null
                        : (_) => setState(() {
                            section = label;
                            rows = adminRecords(section);
                          }),
                  ),
              ],
            ),
            Expanded(
              child: FutureBuilder(
                future: rows,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    final error = snapshot.error;
                    return Center(
                      child: Text(
                        error is RequestError
                            ? error.message
                            : 'Could not load records.',
                      ),
                    );
                  }
                  final records = snapshot.data ?? [];
                  return ListView.builder(
                    itemCount: records.length,
                    itemBuilder: (context, index) {
                      final row = records[index];
                      final enabled = switch (section) {
                        'shops' => row['verified'] == 1,
                        'catalog' => row['published'] == 1,
                        _ => row['hidden'] != 1,
                      };
                      return ListTile(
                        title: Text(
                          (row['name'] ??
                                  row['perfume_name'] ??
                                  row['author_name'] ??
                                  row['type'])
                              .toString(),
                        ),
                        subtitle: Text(switch (section) {
                          'reviews' =>
                            "${row['rating']} ★ · ${row['reports']} reports\n${row['body']}",
                          'diagnostics' =>
                            "${row['count']} events · ${row['last_seen']} UTC",
                          'requests' =>
                            "${row['id']} · ${row['shop_name']} · ${row['status']}",
                          'shops' => enabled ? 'Approved' : 'Awaiting approval',
                          _ => enabled ? 'Published' : 'Unpublished',
                        }),
                        trailing:
                            (section == 'requests' || section == 'diagnostics')
                            ? null
                            : Switch(
                                value: enabled,
                                onChanged: saving
                                    ? null
                                    : (value) => change(row, value),
                              ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<bool> showChangePassword(BuildContext context) async {
  String current = '', next = '', confirmation = '';
  String? error;
  var saving = false;
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => PopScope(
            canPop: !saving,
            child: AlertDialog(
              title: const Text('Change password'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'You’ll sign in again after changing your password.',
                    ),
                    const SizedBox(height: 12),
                    for (final (label, onChange)
                        in <(String, ValueChanged<String>)>[
                          ('Current password', (value) => current = value),
                          ('New password', (value) => next = value),
                          (
                            'Confirm new password',
                            (value) => confirmation = value,
                          ),
                        ])
                      TextField(
                        enabled: !saving,
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        onChanged: onChange,
                        decoration: InputDecoration(labelText: label),
                      ),
                    if (error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: saving
                      ? null
                      : () async {
                          if (current.isEmpty ||
                              next.length < 8 ||
                              next.length > 256 ||
                              next != confirmation) {
                            update(
                              () => error = 'Enter your current password and confirm a new password of 8 to 256 characters.',
                            );
                            return;
                          }
                          update(() {
                            saving = true;
                            error = null;
                          });
                          try {
                            await changeScentlyPassword(current, next);
                            if (context.mounted) Navigator.pop(context, true);
                          } on RequestError catch (problem) {
                            if (context.mounted) {
                              update(() {
                                error = problem.message;
                                saving = false;
                              });
                            }
                          }
                        },
                  child: Text(saving ? 'Saving…' : 'Change password'),
                ),
              ],
            ),
          ),
        ),
      ) ??
      false;
}
