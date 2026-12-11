import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const defaultCategories = ['Floral', 'Fresh', 'Woody', 'Musk'];
const defaultQuestionsMm = [
  'ဘယ်နေရာမှာ သုံးမလဲ?',
  'ဘယ်အနံ့မျိုး ကြိုက်လဲ?',
  'ဘယ်အနံ့ကို ရှောင်ချင်လဲ?',
  'Sample budget ဘယ်လောက်လဲ?',
];
const defaultQuestionsEn = [
  'Where will you wear it?',
  'Which scent family do you like?',
  'Which scent family do you avoid?',
  'What is your sample budget?',
];

class AdminPage extends StatefulWidget {
  final bool english;
  final List<String> categories, questionsMm, questionsEn;
  final ValueChanged<List<String>> onCategories;
  final void Function(List<String>, List<String>) onQuestions;
  final void Function(String, String) onReassign;
  const AdminPage({
    super.key,
    required this.english,
    required this.categories,
    required this.questionsMm,
    required this.questionsEn,
    required this.onCategories,
    required this.onQuestions,
    required this.onReassign,
  });
  @override
  State<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<AdminPage> {
  late List<String> categories = [...widget.categories];
  late List<String> mm = [...widget.questionsMm], en = [...widget.questionsEn];
  String t(String my, String english) => widget.english ? english : my;
  Future<String?> ask(String title, String initial) async {
    var value = initial;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextFormField(
          initialValue: initial,
          onChanged: (text) => value = text,
          autofocus: true,
          decoration: InputDecoration(labelText: t('အမည်', 'Name')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('မလုပ်တော့', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, value.trim()),
            child: Text(t('သိမ်းမယ်', 'Save')),
          ),
        ],
      ),
    );
    return result;
  }

  Future<void> saveCategories() async {
    widget.onCategories([...categories]);
    (await SharedPreferences.getInstance()).setStringList(
      'admin_categories',
      categories,
    );
  }

  Future<void> saveQuestions() async {
    widget.onQuestions([...mm], [...en]);
    (await SharedPreferences.getInstance()).setString(
      'admin_questions',
      jsonEncode({'mm': mm, 'en': en}),
    );
  }

  Future<void> addCategory() async {
    final v = await ask(t('Category အသစ်', 'New category'), '');
    if (v == null ||
        v.isEmpty ||
        categories.any((x) => x.toLowerCase() == v.toLowerCase())) {
      return;
    }
    setState(() => categories.add(v));
    await saveCategories();
  }

  Future<void> editCategory(int i) async {
    final oldName = categories[i];
    final v = await ask(t('Category ပြင်မယ်', 'Edit category'), oldName);
    if (v == null ||
        v.isEmpty ||
        categories.any(
          (x) => x.toLowerCase() == v.toLowerCase() && x != categories[i],
        )) {
      return;
    }
    setState(() => categories[i] = v);
    widget.onReassign(oldName, v);
    await saveCategories();
  }

  Future<void> deleteCategory(int i) async {
    if (categories.length == 1) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t('Category ဖျက်မလား?', 'Delete category?')),
        content: Text(
          t(
            'Filter နှင့် quiz မှ ဖယ်ရှားပါမည်။ ရေမွှေး data ကို မဖျက်ပါ။',
            'This removes it from filters and the quiz. Perfume data remains.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('မလုပ်တော့', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('ဖျက်မယ်', 'Delete')),
          ),
        ],
      ),
    );
    if (yes != true) return;
    final oldName = categories[i];
    setState(() => categories.removeAt(i));
    widget.onReassign(oldName, categories.first);
    await saveCategories();
  }

  Future<void> editQuestion(int i, bool english) async {
    final v = await ask(
      english ? 'Question ${i + 1} · English' : 'မေးခွန်း ${i + 1} · မြန်မာ',
      english ? en[i] : mm[i],
    );
    if (v == null || v.isEmpty) return;
    setState(() {
      if (english) {
        en[i] = v;
      } else {
        mm[i] = v;
      }
    });
    await saveQuestions();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Admin demo')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          color: const Color(0xfffff1db),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              t(
                'ဤ editor သည် ဒီဖုန်း/Browser တစ်ခုတည်းအတွက် demo ဖြစ်ပြီး sign-in မရှိပါ။ Production အတွက် secure backend လိုပါသည်။',
                'This editor saves on this device/browser only and has no sign-in. A secure backend is required for production.',
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: Text(
                t('အနံ့ Category များ', 'Scent categories'),
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            IconButton(
              onPressed: addCategory,
              tooltip: t('ထည့်မယ်', 'Add'),
              icon: const Icon(Icons.add_circle_outline),
            ),
          ],
        ),
        ...categories.asMap().entries.map(
          (e) => Card(
            child: ListTile(
              title: Text(e.value),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    onPressed: () => editCategory(e.key),
                    tooltip: t('ပြင်မယ်', 'Edit'),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                  IconButton(
                    onPressed: () => deleteCategory(e.key),
                    tooltip: t('ဖျက်မယ်', 'Delete'),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 26),
        Text(
          t('Find My Scent မေးခွန်းများ', 'Find My Scent questions'),
          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 5),
        Text(
          t(
            'Quiz အလုပ်လုပ်ရန် မေးခွန်း ၄ ခု၏ အစီအစဉ်ကို ထိန်းထားပါ။ စာသားကို ဘာသာစကားနှစ်မျိုးစလုံး ပြင်နိုင်သည်။',
            'The four question roles stay fixed for matching. You can edit wording in both languages.',
          ),
        ),
        const SizedBox(height: 10),
        ...List.generate(
          4,
          (i) => Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  ListTile(
                    title: Text(mm[i]),
                    subtitle: const Text('မြန်မာ'),
                    trailing: IconButton(
                      onPressed: () => editQuestion(i, false),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                  ),
                  ListTile(
                    title: Text(en[i]),
                    subtitle: const Text('English'),
                    trailing: IconButton(
                      onPressed: () => editQuestion(i, true),
                      icon: const Icon(Icons.edit_outlined),
                    ),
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
