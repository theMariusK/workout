// An account's data as many small records, so two devices can each change
// something without undoing the other. Plain data in, plain data out: it works
// on what the app saves to the phone.

import 'dart:convert';

/// Record key to its JSON.
typedef Records = Map<String, String>;

const _profile = [
  'name', 'goal', 'sex', 'activity', 'height', 'kcalOverride', 'hasSample', //
  'lang', 'draft',
];

/// The plan and saved meals. With a partner linked these are shared with them
/// instead, so they aren't part of your own records.
bool isSharedRecord(String key) =>
    key.startsWith('plan/') || key.startsWith('meal/');

/// A saved account has at least a profile and a weight.
bool hasData(Records records) =>
    records.containsKey('profile/goal') &&
    records.keys.any((k) => k.startsWith('body/'));

/// The saved document a record belongs in. Things that pile up go by month, so
/// no document outgrows the database's limit.
String chunkOf(String key) {
  final slash = key.indexOf('/');
  final type = key.substring(0, slash);
  return const ['session', 'eaten', 'plan'].contains(type)
      ? '$type-${key.substring(slash + 1, slash + 8)}'
      : type;
}

/// A food with its ingredients written out, instead of pointing into the table.
Map<String, dynamic> _inline(List<dynamic> table, int i) {
  final row = table[i] as Map;
  return {
    ...Map<String, dynamic>.from(row),
    'parts': [
      for (final p in row['parts'] as List) [_inline(table, p[0] as int), p[1]],
    ],
  };
}

/// [save] is what the app saves; [blank] is the same for a brand new app, which
/// tells the built-in foods and exercises from yours.
Records toRecords(Map<String, dynamic> save, Map<String, dynamic> blank) {
  final table = save['foodTable'] as List;
  final records = <String, String>{};
  void put(String key, Object? value) {
    if (value != null) records[key] = jsonEncode(value);
  }

  final builtInExercises = {for (final e in blank['library'] as List) e[0]};
  final builtInFoods = {
    for (final i in blank['foods'] as List) blank['foodTable'][i]['name'],
  };

  for (final field in _profile) {
    put('profile/$field', save[field]);
  }
  put('profile/age', [save['age'], save['ageSetOn']]);
  final workouts = save['workouts'] as List;
  final picked = save['picked'] as int?;
  if (picked != null && picked >= 0) {
    put('profile/picked', workouts[picked]['name']);
  }
  for (final b in save['body'] as List) {
    put('body/${(b[0] as String).substring(0, 10)}', b);
  }
  for (final e in save['library'] as List) {
    if (!builtInExercises.contains(e[0])) put('exercise/${e[0]}', e[1]);
  }
  for (var i = 0; i < workouts.length; i++) {
    put('workout/${workouts[i]['name']}',
        {'items': workouts[i]['items'], 'order': i});
  }
  for (final s in save['sessions'] as List) {
    put('session/${s['date']}/${s['workout']}', s);
  }
  for (final i in save['foods'] as List) {
    final name = table[i as int]['name'];
    if (!builtInFoods.contains(name)) put('food/$name', _inline(table, i));
  }
  for (final i in save['meals'] as List) {
    put('meal/${table[i as int]['id']}', _inline(table, i));
  }
  for (final list in ['eaten', 'plan']) {
    for (final e in save[list] as List) {
      put('$list/${(e[0] as String).substring(0, 10)}/${e[4]}',
          [...e as List]..[2] = _inline(table, e[2] as int));
    }
  }
  return records;
}

/// The reverse: [into] with everything the records hold put in its place.
Map<String, dynamic> fromRecords(
    Records records, Map<String, dynamic> into, Map<String, dynamic> blank) {
  final table = <dynamic>[];
  final seen = <String, int>{};
  int intern(dynamic food) {
    final row = {
      ...Map<String, dynamic>.from(food as Map),
      'parts': [
        for (final p in food['parts'] as List) [intern(p[0]), p[1]],
      ],
    };
    return seen.putIfAbsent(jsonEncode(row), () {
      table.add(row);
      return table.length - 1;
    });
  }

  final keys = records.keys.toList()..sort();
  List<MapEntry<String, dynamic>> of(String type) => [
        for (final k in keys)
          if (k.startsWith('$type/'))
            MapEntry(k.substring(type.length + 1), jsonDecode(records[k]!)),
      ];
  dynamic read(String key) =>
      records[key] == null ? null : jsonDecode(records[key]!);

  final save = Map<String, dynamic>.from(into);
  for (final field in _profile) {
    final value = read('profile/$field');
    if (value != null || field == 'draft' || field == 'kcalOverride') {
      save[field] = value;
    }
  }
  final age = read('profile/age');
  if (age != null) {
    save['age'] = age[0];
    save['ageSetOn'] = age[1];
  }
  save['body'] = [for (final e in of('body')) e.value];
  save['library'] = [
    ...blank['library'] as List,
    for (final e in of('exercise')) [e.key, e.value],
  ];
  final workouts = of('workout')
    ..sort((a, b) {
      final order = (a.value['order'] as num).compareTo(b.value['order'] as num);
      return order != 0 ? order : a.key.compareTo(b.key);
    });
  save['workouts'] = [
    for (final e in workouts) {'name': e.key, 'items': e.value['items']},
  ];
  final picked = workouts.indexWhere((e) => e.key == read('profile/picked'));
  save['picked'] = picked < 0 ? null : picked;
  save['sessions'] = [for (final e in of('session')) e.value];
  save['foods'] = [
    for (final i in blank['foods'] as List)
      intern(_inline(blank['foodTable'] as List, i as int)),
    for (final e in of('food')) intern(e.value),
  ];
  save['meals'] = [for (final e in of('meal')) intern(e.value)];
  for (final list in ['eaten', 'plan']) {
    final entries = [for (final e in of(list)) e.value as List]
      ..sort((a, b) => (a[4] as String).compareTo(b[4] as String));
    save[list] = [
      for (final e in entries) [...e]..[2] = intern(e[2]),
    ];
  }
  save['foodTable'] = table;
  return save;
}

/// A short stand-in for a record, to remember what was last saved without
/// keeping a second copy of everything.
String mark(String value) {
  var hash = 0;
  for (final c in value.codeUnits) {
    hash = (hash * 31 + c) & 0x3fffffff; // stays exact on the web
  }
  return '${value.length}.$hash';
}

Map<String, String> marks(Records records) =>
    {for (final e in records.entries) e.key: mark(e.value)};

/// Record by record: what you changed here since [base] wins, and everything
/// else follows the account.
Records merge(Map<String, String> base, Records mine, Records theirs) {
  final merged = <String, String>{};
  for (final key in {...mine.keys, ...theirs.keys}) {
    final here = mine[key];
    final changed = (here == null ? null : mark(here)) != base[key];
    final value = changed ? here : theirs[key];
    if (value != null) merged[key] = value;
  }
  return merged;
}
