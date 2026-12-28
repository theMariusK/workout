// Workout tracker.
// The app is in this file; sharing with a partner talks to Firebase from
// sync.dart.
// Everything is saved on the phone after each change; see "Saving" below.
//
// DartPad doesn't start plugins, so saving and linking there need each plugin
// registered in main(). Don't keep those lines here: they break phone builds.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/cupertino.dart'
    show CupertinoLocalizations, DefaultCupertinoLocalizations;
import 'package:flutter/foundation.dart' show SynchronousFuture, kIsWeb, mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'records.dart';
import 'sync.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadApp();
  runApp(AppScope(child: const WorkoutApp()));
  unawaited(account.resume());
  unawaited(link.start());
}

// ---------------------------------------------------------------------------
// Design tokens
// ---------------------------------------------------------------------------

class C {
  static const ink = Color(0xFF16202C);
  static const muted = Color(0xFF4A5865);
  static const steel = Color(0xFFD3DAE0);
  static const line = Color(0xFFC6CED5);
  static const chalk = Color(0xFFF3F5F7);
  static const white = Color(0xFFFFFFFF);
  static const blue = Color(0xFF1B4FA8);

  // Plate colours follow the competition standard for 5 to 25 kg.
  static const plateRed = Color(0xFFC52F2A);
  static const plateYellow = Color(0xFFF0B411);
  static const plateGreen = Color(0xFF2A7F4F);
  static const plateGrey = Color(0xFF5B6874);
  static const bar = Color(0xFF98A5B0);
}

/// Condensed face for titles and every number you read mid-set.
TextStyle display(double size, {Color color = C.ink, FontWeight? weight}) =>
    GoogleFonts.barlowCondensed(
      fontSize: size,
      height: 1.05,
      color: color,
      fontWeight: weight ?? FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

const _body = TextStyle(fontSize: 16, height: 1.35, color: C.ink);
final _bodyBold = GoogleFonts.barlow(
    fontSize: 16, height: 1.35, color: C.ink, fontWeight: FontWeight.w600);
const _small = TextStyle(fontSize: 14, height: 1.35, color: C.muted);

ThemeData buildTheme() {
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: C.blue,
      primary: C.ink,
      onPrimary: C.white,
      secondary: C.blue,
      surface: C.chalk,
      onSurface: C.ink,
      error: C.plateRed,
    ),
    scaffoldBackgroundColor: C.chalk,
  );
  OutlineInputBorder border(Color c, double w) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c, width: w),
      );
  return base.copyWith(
    // Applied by family name: works with both the classic and the new
    // stand-alone Material package.
    textTheme: base.textTheme.apply(
      fontFamily: GoogleFonts.barlow().fontFamily,
      bodyColor: C.ink,
      displayColor: C.ink,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: C.chalk,
      surfaceTintColor: Colors.transparent,
      foregroundColor: C.ink,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: display(24),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 54),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle:
            GoogleFonts.barlow(fontSize: 18, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        foregroundColor: C.ink,
        side: const BorderSide(color: C.muted),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle:
            GoogleFonts.barlow(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        foregroundColor: C.blue,
        textStyle:
            GoogleFonts.barlow(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: C.white,
      errorMaxLines: 2,
      border: border(C.muted, 1),
      enabledBorder: border(C.muted, 1),
      focusedBorder: border(C.blue, 2),
      errorBorder: border(C.plateRed, 1),
      focusedErrorBorder: border(C.plateRed, 2),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: C.white,
      surfaceTintColor: Colors.transparent,
      indicatorColor: C.steel,
      labelTextStyle: WidgetStatePropertyAll(
        GoogleFonts.barlow(
            fontSize: 13, fontWeight: FontWeight.w600, color: C.ink),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: C.chalk,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
    ),
    dividerTheme: const DividerThemeData(color: C.line, space: 1, thickness: 1),
  );
}

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

enum Goal {
  loseWeight('Lose weight', 'Progress opens on your weight and waist'),
  gainMuscle('Gain muscle', 'Progress opens on your lifts'),
  getStronger('Get stronger', 'Progress opens on your lifts'),
  stayHealthy('Stay healthy', 'Progress opens on your weight and waist');

  const Goal(this.label, this.detail);
  final String label;
  final String detail;

  bool get bodyFirst => this == loseWeight || this == stayHealthy;
}

enum Sex {
  male('Male', 5),
  female('Female', -161);

  const Sex(this.label, this.offset);
  final String label;
  final double offset; // from the Mifflin-St Jeor formula
}

enum Activity {
  low('Mostly sitting', 'Little or no exercise', 1.2),
  light('Lightly active', '1 to 3 workouts a week', 1.375),
  moderate('Active', '3 to 5 workouts a week', 1.55),
  high('Very active', '6 or more workouts, or a physical job', 1.725);

  const Activity(this.label, this.detail, this.factor);
  final String label;
  final String detail;
  final double factor;
}

enum Gear {
  barbell('Barbell', 2.5),
  dumbbell('Dumbbell', 2),
  machine('Machine', 5),
  bodyweight('Bodyweight', 2.5);

  const Gear(this.label, this.step);
  final String label;
  final double step;
}

class Exercise {
  const Exercise(this.name, this.gear);
  final String name;
  final Gear gear;
}

class PlanItem {
  PlanItem(this.exercise, {this.sets = 3, this.reps = 8});
  final Exercise exercise;
  int sets;
  int reps;

  PlanItem copy() => PlanItem(exercise, sets: sets, reps: reps);
}

class Workout {
  Workout(this.name, this.items);
  String name;
  List<PlanItem> items;
}

class SetEntry {
  SetEntry(this.weight, this.reps, {this.done = false});
  double weight;
  int reps;
  bool done;
}

class LoggedExercise {
  LoggedExercise(this.exercise, this.sets);
  final Exercise exercise;
  final List<SetEntry> sets;

  SetEntry get top => sets.reduce((a, b) =>
      b.weight > a.weight || (b.weight == a.weight && b.reps > a.reps) ? b : a);
}

class Session {
  Session(this.date, this.workoutName, this.exercises);
  final DateTime date;
  String workoutName;
  final List<LoggedExercise> exercises;

  bool get anyDone => exercises.any((e) => e.sets.any((s) => s.done));

  /// Only the sets that were done.
  Session get finished => Session(date, workoutName, [
        for (final e in exercises)
          if (e.sets.any((s) => s.done))
            LoggedExercise(e.exercise, e.sets.where((s) => s.done).toList()),
      ]);
}

class BodyEntry {
  BodyEntry(this.date, this.weight, this.waist);
  final DateTime date;
  final double weight;
  final double? waist;
}

enum Meal {
  breakfast('Breakfast'),
  lunch('Lunch'),
  dinner('Dinner'),
  snacks('Snacks');

  const Meal(this.label);
  final String label;

  static Meal forHour(int h) => h < 11
      ? breakfast
      : h < 16
          ? lunch
          : h < 21
              ? dinner
              : snacks;
}

/// Calories and protein are per 100 g, as on a label.
///
/// A saved meal is also a food: its parts are what one serving is made of, and
/// [portion] is what one serving weighs. Foods never change once made, so
/// editing a meal leaves the days you already logged as they were.
class Food {
  const Food(this.name, this.kcal, this.protein, this.portion,
      {this.parts = const [], this.servings = 1, this.id, this.by});

  factory Food.meal(String name, List<Part> items, int servings) {
    final grams = items.fold(0.0, (n, p) => n + p.grams);
    final kcal = items.fold(0.0, (n, p) => n + p.food.kcal * p.grams / 100);
    final protein =
        items.fold(0.0, (n, p) => n + p.food.protein * p.grams / 100);
    return Food(
      name,
      kcal / grams * 100,
      protein / grams * 100,
      grams / servings,
      parts: [for (final p in items) Part(p.food, p.grams / servings)],
      servings: servings,
    );
  }

  final String name;
  final double kcal;
  final double protein;
  final double portion; // grams suggested the first time
  final List<Part> parts;
  final int servings; // how many the recipe makes

  // Your saved meals only.
  final String? id; // stays the same when the recipe is edited
  final String? by; // who added it; null means you, before linking

  Food tagged(String id, String? by) => Food(name, kcal, protein, portion,
      parts: parts, servings: servings, id: id, by: by);

  bool get isMeal => parts.isNotEmpty;
  double get portionKcal => kcal * portion / 100;
  double get portionProtein => protein * portion / 100;

  /// 80 g for a food, 1.5 servings for a meal.
  String amountText(double grams) =>
      isMeal ? servingsText(grams / portion) : amount(grams);
}

class Part {
  Part(this.food, this.grams);
  final Food food;
  double grams;
}

class FoodEntry {
  FoodEntry(this.day, this.meal, this.food, this.grams,
      {String? id,
      this.partnerGrams = 0,
      this.by,
      Set<String>? bought,
      this.used = false,
      this.sample = false})
      : id = id ?? newId(),
        bought = bought ?? {};

  final String id;
  final DateTime day;
  final Meal meal;
  Food food;
  double grams; // yours

  // The rest matters for the plan only.
  double partnerGrams;
  String? by; // who added it; null means you, before linking
  Set<String> bought; // ingredients ticked off the shopping list
  bool used; // logged as eaten
  final bool sample;

  double get kcal => food.kcal * grams / 100;
  double get protein => food.protein * grams / 100;
}

/// Sorts in the order things were added, and two phones won't make the same one.
String newId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
    '${math.Random().nextInt(1 << 30).toRadixString(36)}';

/// One line of the shopping list.
class ShoppingItem {
  ShoppingItem(this.food);
  final Food food;
  double open = 0; // grams still to buy
  double bought = 0;
  final Set<String?> by = {}; // who planned what needs it
  final List<FoodEntry> entries = [];

  bool get ticked => open <= 0;
  double get shown => ticked ? bought : open;
}

double sumKcal(Iterable<FoodEntry> e) => e.fold(0, (n, x) => n + x.kcal);
double sumProtein(Iterable<FoodEntry> e) => e.fold(0, (n, x) => n + x.protein);

class Point {
  const Point(this.date, this.value);
  final DateTime date;
  final double value;
}

const _bench = Exercise('Bench press', Gear.barbell);
const _ohp = Exercise('Overhead press', Gear.barbell);
const _incline = Exercise('Incline dumbbell press', Gear.dumbbell);
const _pushdown = Exercise('Triceps pushdown', Gear.machine);
const _deadlift = Exercise('Deadlift', Gear.barbell);
const _row = Exercise('Barbell row', Gear.barbell);
const _pullup = Exercise('Pull-up', Gear.bodyweight);
const _curl = Exercise('Biceps curl', Gear.dumbbell);
const _squat = Exercise('Back squat', Gear.barbell);
const _rdl = Exercise('Romanian deadlift', Gear.barbell);
const _legPress = Exercise('Leg press', Gear.machine);
const _calf = Exercise('Calf raise', Gear.machine);

// Typical values. Weigh food raw or dry, so the shopping list adds up.
const _oats = Food('Oats', 370, 13, 80);
const _banana = Food('Banana', 89, 1.1, 120);
const _yogurt = Food('Greek yogurt', 73, 10, 150);
const _eggs = Food('Eggs', 143, 12.6, 110);
const _rye = Food('Rye bread', 259, 8.5, 80);
const _cheese = Food('Cheese', 350, 25, 30);
const _chicken = Food('Chicken breast (raw)', 110, 23, 200);
const _rice = Food('Rice (dry)', 360, 7, 90);
const _buckwheat = Food('Buckwheat (dry)', 343, 13, 90);
const _pasta = Food('Pasta (dry)', 371, 13, 100);
const _beef = Food('Lean minced beef (raw)', 137, 21, 180);
const _salmon = Food('Salmon (raw)', 208, 20, 180);
const _potatoes = Food('Potatoes (raw)', 77, 2, 350);
const _broccoli = Food('Broccoli', 35, 2.8, 200);
const _oil = Food('Olive oil', 884, 0, 10);
const _curd = Food('Curd (9% fat)', 157, 16, 180);
const _apple = Food('Apple', 52, 0.3, 180);
const _almonds = Food('Almonds', 579, 21, 30);
const _milk = Food('Milk (2.5% fat)', 52, 3.3, 200);

/// Two example days the sample data alternates between.
const _sampleDays = <Map<Meal, Map<Food, double>>>[
  {
    Meal.breakfast: {_oats: 80, _yogurt: 150, _banana: 120},
    Meal.lunch: {_chicken: 200, _rice: 90, _broccoli: 200, _oil: 10},
    Meal.dinner: {_salmon: 180, _potatoes: 350},
    Meal.snacks: {_curd: 180, _apple: 180},
  },
  {
    Meal.breakfast: {_eggs: 165, _rye: 80, _cheese: 30},
    Meal.lunch: {_beef: 180, _buckwheat: 90, _broccoli: 150},
    Meal.dinner: {_pasta: 100, _chicken: 180, _cheese: 30, _oil: 10},
    Meal.snacks: {_almonds: 30, _banana: 120},
  },
];

class AppState extends ChangeNotifier {
  bool ready = false;
  String name = '';

  // Your account. All empty for a guest, whose data stays on the device.
  String? account; // its id
  String? email;

  /// What the account had when this device was last in step with it.
  Map<String, String> base = {};

  // Linking with a partner. All empty until you link.
  String? uid; // your account
  String? household; // what the two of you share
  String? partnerId;
  Map<String, String> names = {};

  /// The shared plan as the database has it, so only changes are sent.
  Map<String, dynamic> synced = {};
  Map<String, dynamic> syncedMeals = {}; // the same, for My meals

  bool get hasPartner => household != null && partnerId != null;
  String get partnerName => names[partnerId] ?? 'Partner';
  String nameOf(String? id) =>
      id == null || id == uid ? name : names[id] ?? 'Partner';
  Goal goal = Goal.gainMuscle;
  double height = 0;
  Sex sex = Sex.male;
  Activity activity = Activity.light;
  int _age = 0;
  DateTime _ageSetOn = DateTime.now();
  bool hasSample = false;

  /// Starts in Lithuanian on a Lithuanian device, in English anywhere else.
  Lang lang = PlatformDispatcher.instance.locale.languageCode == 'lt'
      ? Lang.lt
      : Lang.en;

  final List<Exercise> library = [
    _bench, _ohp, _incline, _pushdown, _deadlift, _row, _pullup, _curl, //
    _squat, _rdl, _legPress, _calf,
    const Exercise('Front squat', Gear.barbell),
    const Exercise('Hip thrust', Gear.barbell),
    const Exercise('Lateral raise', Gear.dumbbell),
    const Exercise('Lunge', Gear.dumbbell),
    const Exercise('Lat pulldown', Gear.machine),
    const Exercise('Seated cable row', Gear.machine),
    const Exercise('Leg curl', Gear.machine),
    const Exercise('Dip', Gear.bodyweight),
    const Exercise('Push-up', Gear.bodyweight),
  ];
  final List<Workout> workouts = [];
  final List<Session> sessions = []; // oldest first
  final List<BodyEntry> body = []; // oldest first
  final List<Food> foods = [
    _oats, _banana, _yogurt, _eggs, _rye, _cheese, _chicken, _rice, //
    _buckwheat, _pasta, _beef, _salmon, _potatoes, _broccoli, _oil, _curd,
    _apple, _almonds,
    _milk,
    const Food('Kefir (2.5% fat)', 51, 3, 250),
    const Food('Tuna in water', 110, 25, 120),
    const Food('Tomatoes', 18, 0.9, 150),
    const Food('Cucumber', 15, 0.7, 150),
    const Food('Whey protein', 380, 78, 30),
    const Food('Dark chocolate', 560, 8, 25),
  ];
  final List<Food> meals = [];

  void saveMeal(Food? old, Food recipe) => change(() {
        final meal = recipe.tagged(old?.id ?? newId(), old == null ? uid : old.by);
        // Found by id: your partner may have changed it while you were editing.
        final i = old == null ? -1 : meals.indexWhere((m) => m.id == old.id);
        if (i < 0) {
          meals.add(meal);
          return;
        }
        final before = meals[i];
        meals[i] = meal;
        // Plans follow the new recipe. What you already ate doesn't.
        for (final e in plan) {
          if (!identical(e.food, before) && !identical(e.food, old)) continue;
          e.grams = e.grams / e.food.portion * meal.portion;
          e.partnerGrams = e.partnerGrams / e.food.portion * meal.portion;
          e.food = meal;
        }
      });

  final List<FoodEntry> eaten = [];
  final List<FoodEntry> plan = [];

  /// Set once you choose your own daily calories.
  double? kcalOverride;

  /// Counts up by itself a year after you enter it.
  int get age => _age + daysBetween(_ageSetOn, DateTime.now()) ~/ 365;
  set age(int v) {
    _age = v;
    _ageSetOn = DateTime.now();
  }

  /// What you burn in a day: resting energy (Mifflin-St Jeor) times activity.
  double get kcalBurned =>
      (10 * body.last.weight + 6.25 * height - 5 * age + sex.offset) *
      activity.factor;

  /// What you burn, moved up or down for the goal.
  double get kcalEstimate {
    final shift = switch (goal) {
      Goal.loseWeight => -400,
      Goal.gainMuscle => 300,
      Goal.getStronger => 150,
      Goal.stayHealthy => 0,
    };
    final v = ((kcalBurned + shift) / 50).round() * 50;
    return v.clamp(sex == Sex.male ? 1500 : 1200, 5000).toDouble();
  }

  double get kcalTarget => kcalOverride ?? kcalEstimate;
  double get proteinTarget => (body.last.weight * 1.8).roundToDouble();

  List<FoodEntry> foodOn(List<FoodEntry> list, DateTime day) =>
      [for (final e in list) if (daysBetween(e.day, day) == 0) e];

  double usualAmount(Food food) {
    if (food.isMeal) return food.portion;
    for (final e in eaten.reversed) {
      if (e.food.name == food.name) return e.grams;
    }
    return food.portion;
  }

  /// Everything planned from today on that hasn't been eaten. Alone, logging
  /// that meal counts too; with a partner, only "Log as eaten" does, so both
  /// phones show the same list.
  List<FoodEntry> get toBuy => [
        for (final e in plan)
          if (daysBetween(DateTime.now(), e.day) >= 0 &&
              !e.used &&
              (household != null ||
                  !foodOn(eaten, e.day).any((x) => x.meal == e.meal)))
            e,
      ];

  /// The ingredients for [toBuy], added up.
  List<ShoppingItem> shoppingList() {
    final items = <String, ShoppingItem>{};
    for (final e in toBuy) {
      final total = e.grams + e.partnerGrams;
      final parts = e.food.isMeal
          ? [
              for (final p in e.food.parts)
                Part(p.food, p.grams * total / e.food.portion),
            ]
          : [Part(e.food, total)];
      for (final p in parts) {
        final item =
            items.putIfAbsent(p.food.name, () => ShoppingItem(p.food));
        if (e.bought.contains(p.food.name)) {
          item.bought += p.grams;
        } else {
          item.open += p.grams;
        }
        item.by.add(e.by);
        item.entries.add(e);
      }
    }
    return items.values.toList()
      ..sort((a, b) => byName(a.food.name, b.food.name));
  }

  void setUp({
    required String name,
    required Goal goal,
    required Sex sex,
    required int age,
    required Activity activity,
    required double height,
    required double weight,
    double? waist,
  }) {
    this.name = name;
    this.goal = goal;
    this.sex = sex;
    this.age = age;
    this.activity = activity;
    this.height = height;
    _seed(weight, waist);
    ready = true;
    notifyListeners();
  }

  /// Runs a change and refreshes every screen that listens.
  void change(VoidCallback fn) {
    fn();
    notifyListeners();
  }

  void logBody(double weight, double? waist) => change(() {
        final now = DateTime.now();
        body.removeWhere((b) => daysBetween(b.date, now) == 0);
        body.add(BodyEntry(now, weight, waist));
      });

  /// Forgets everything, back to the setup screen.
  void reset() => change(() {
        final fresh = AppState();
        ready = false;
        name = '';
        uid = household = partnerId = null;
        names = {};
        synced = {};
        syncedMeals = {};
        base = {};
        goal = fresh.goal;
        height = fresh.height;
        sex = fresh.sex;
        activity = fresh.activity;
        _age = fresh._age;
        _ageSetOn = fresh._ageSetOn;
        kcalOverride = null;
        hasSample = false;
        lang = fresh.lang;
        picked = null;
        draft = null;
        library
          ..clear()
          ..addAll(fresh.library);
        foods
          ..clear()
          ..addAll(fresh.foods);
        workouts.clear();
        sessions.clear();
        body.clear();
        meals.clear();
        eaten.clear();
        plan.clear();
        _received.clear();
      });

  void clearSample() => change(() {
        final last = body.last;
        workouts.clear();
        sessions.clear();
        eaten.clear();
        // A shared plan stays: it isn't only yours.
        plan.removeWhere((e) => household == null || e.sample);
        // Shared meals stay too.
        if (household == null) meals.clear();
        body
          ..clear()
          ..add(last);
        draft = null;
        hasSample = false;
      });

  double? get latestWaist {
    for (final b in body.reversed) {
      if (b.waist != null) return b.waist;
    }
    return null;
  }

  DateTime? lastDone(Workout w) {
    for (final s in sessions.reversed) {
      if (s.workoutName == w.name) return s.date;
    }
    return null;
  }

  /// The workout chosen on Today, if any. Cleared once a workout is logged.
  Workout? picked;

  /// A workout with sets logged but not finished yet. Kept so it survives the
  /// phone closing the app halfway through.
  Session? draft;

  bool isOpen(Workout w) => draft?.workoutName == w.name;

  /// Null drops the unfinished workout.
  void keepDraft(Session? session) => change(() {
        // Starting another workout doesn't lose the one left open.
        if (session != null && draft?.workoutName != session.workoutName) {
          _fileDraft();
        }
        draft = session;
        picked = null;
      });

  void _fileDraft() {
    final open = draft;
    draft = null;
    if (open != null && open.anyDone) _insert(open.finished);
  }

  void removeWorkout(Workout w) => change(() {
        if (isOpen(w)) _fileDraft();
        workouts.remove(w);
      });

  void renameWorkout(Workout w, String name) {
    // Past workouts are found by name, so they follow along.
    for (final s in [...sessions, if (draft != null) draft!]) {
      if (s.workoutName == w.name) s.workoutName = name;
    }
    w.name = name;
  }

  /// The chosen workout, or else the unfinished one, or else the one that has
  /// waited longest.
  Workout? get next {
    if (workouts.isEmpty) return null;
    if (workouts.contains(picked)) return picked;
    for (final w in workouts) {
      if (isOpen(w)) return w;
    }
    final epoch = DateTime(2000);
    return workouts.reduce((a, b) =>
        (lastDone(b) ?? epoch).isBefore(lastDone(a) ?? epoch) ? b : a);
  }

  List<(Session, LoggedExercise)> historyOf(String name) => [
        for (final s in sessions)
          for (final e in s.exercises)
            if (e.exercise.name == name) (s, e),
      ];

  /// The latest log of an exercise, optionally only looking before a date.
  LoggedExercise? lastLog(String name, {DateTime? before}) {
    for (final (s, e) in historyOf(name).reversed) {
      if (before == null || s.date.isBefore(before)) return e;
    }
    return null;
  }

  void addSession(Session session) => change(() {
        _insert(session);
        draft = null;
        picked = null;
      });

  List<Session> sessionsOn(DateTime day) => [
        for (final s in sessions)
          if (daysBetween(s.date, day) == 0) s,
      ];

  /// Puts what was really done in place of one exercise of one finished
  /// workout. The workout's plan and every other day stay as they were.
  void replaceLogged(DateTime date, String workout, String old,
          LoggedExercise logged) =>
      change(() {
        for (final s in sessions) {
          if (s.date != date || s.workoutName != workout) continue;
          final i = s.exercises.indexWhere((e) => e.exercise.name == old);
          if (i >= 0) s.exercises[i] = logged;
          return;
        }
      });

  /// Keeps the list in date order when an earlier day is logged.
  void _insert(Session session) {
    final i = sessions.indexWhere((s) => s.date.isAfter(session.date));
    sessions.insert(i < 0 ? sessions.length : i, session);
  }

  /// Exercises that have been logged at least once, most recent first.
  List<Exercise> get trained {
    final seen = <String>{};
    return [
      for (final s in sessions.reversed)
        for (final e in s.exercises)
          if (seen.add(e.exercise.name)) e.exercise,
    ];
  }

  String exportJson() => const JsonEncoder.withIndent('  ').convert({
        'name': name,
        'goal': goal.label,
        'sex': sex.label,
        'age': age,
        'activity': activity.label,
        'height_cm': height,
        'body': [
          for (final b in body)
            {
              'date': isoDate(b.date),
              'weight_kg': b.weight,
              'waist_cm': b.waist,
            },
        ],
        'daily_kcal_target': kcalTarget,
        'meals': [
          for (final m in meals)
            {
              'name': m.name,
              'servings': m.servings,
              'items': [
                for (final p in m.parts)
                  {
                    'name': p.food.name,
                    'grams': round1(p.grams * m.servings),
                  },
              ],
            },
        ],
        'food': [
          for (final e in eaten)
            {
              'date': isoDate(e.day),
              'meal': e.meal.label,
              'name': e.food.name,
              'grams': round1(e.grams),
              'kcal': e.kcal.round(),
              'protein_g': round1(e.protein),
            },
        ],
        'workouts': [
          for (final s in sessions)
            {
              'date': isoDate(s.date),
              'name': s.workoutName,
              'exercises': [
                for (final e in s.exercises)
                  {
                    'name': e.exercise.name,
                    'sets': [
                      for (final x in e.sets)
                        {'weight_kg': x.weight, 'reps': x.reps},
                    ],
                  },
              ],
            },
        ],
      });

  String exportCsv() {
    String q(String s) => '"${s.replaceAll('"', '""')}"';
    final out = StringBuffer(
        'date,type,workout,exercise,set,weight_kg,reps,waist_cm,'
        'meal,food,grams,kcal,protein_g\n');
    for (final b in body) {
      out.writeln('${isoDate(b.date)},body,,,,${b.weight},,${b.waist ?? ''},,,,,');
    }
    for (final s in sessions) {
      for (final e in s.exercises) {
        for (var i = 0; i < e.sets.length; i++) {
          out.writeln('${isoDate(s.date)},set,${q(s.workoutName)},'
              '${q(e.exercise.name)},${i + 1},${e.sets[i].weight},'
              '${e.sets[i].reps},,,,,,');
        }
      }
    }
    for (final e in eaten) {
      out.writeln('${isoDate(e.day)},food,,,,,,,${e.meal.label},'
          '${q(e.food.name)},${round1(e.grams)},${e.kcal.round()},'
          '${round1(e.protein)}');
    }
    return out.toString();
  }

  /// Everything needed to open the app again as it was left.
  ///
  /// Foods are written once and pointed at by number, because editing a meal
  /// has to keep telling apart the old version you ate from the new one.
  Map<String, Object?> toSave() {
    final table = <Object>[];
    final ids = Map<Food, int>.identity();
    int id(Food f) {
      final known = ids[f];
      if (known != null) return known;
      final parts = [
        for (final p in f.parts) [id(p.food), p.grams],
      ];
      table.add({
        'name': f.name,
        'kcal': f.kcal,
        'protein': f.protein,
        'portion': f.portion,
        'parts': parts,
        'servings': f.servings,
        if (f.id != null) 'id': f.id,
        if (f.by != null) 'by': f.by,
      });
      return ids[f] = table.length - 1;
    }

    List<Object> entries(List<FoodEntry> list) => [
          for (final e in list)
            [
              e.day.toIso8601String(),
              e.meal.name,
              id(e.food),
              e.grams,
              e.id,
              e.by,
              e.partnerGrams,
              e.bought.toList(),
              e.used,
              e.sample,
            ],
        ];
    Object session(Session s) => {
          'date': s.date.toIso8601String(),
          'workout': s.workoutName,
          'exercises': [
            for (final e in s.exercises)
              {
                'name': e.exercise.name,
                'gear': e.exercise.gear.name,
                'sets': [
                  for (final x in e.sets) [x.weight, x.reps, x.done],
                ],
              },
          ],
        };
    return {
      'version': _saveVersion,
      'lang': lang.name,
      'name': name,
      'uid': uid,
      'household': household,
      'partnerId': partnerId,
      'names': names,
      'synced': synced,
      'syncedMeals': syncedMeals,
      'base': base,
      'goal': goal.name,
      'sex': sex.name,
      'activity': activity.name,
      'height': height,
      'age': _age,
      'ageSetOn': _ageSetOn.toIso8601String(),
      'kcalOverride': kcalOverride,
      'hasSample': hasSample,
      'body': [
        for (final b in body) [b.date.toIso8601String(), b.weight, b.waist],
      ],
      'library': [
        for (final e in library) [e.name, e.gear.name],
      ],
      'workouts': [
        for (final w in workouts)
          {
            'name': w.name,
            'items': [
              for (final i in w.items)
                [i.exercise.name, i.exercise.gear.name, i.sets, i.reps],
            ],
          },
      ],
      'picked': picked == null ? null : workouts.indexOf(picked!),
      'sessions': [for (final s in sessions) session(s)],
      'draft': draft == null ? null : session(draft!),
      'foods': [for (final f in foods) id(f)],
      'meals': [for (final f in meals) id(f)],
      'eaten': entries(eaten),
      'plan': entries(plan),
      'foodTable': table,
    };
  }

  /// Puts back what [toSave] wrote. Reads everything before changing anything,
  /// so data that can't be read leaves the app as it was.
  void restore(Map<String, dynamic> m) {
    if (m['version'] != _saveVersion) {
      throw FormatException('Unknown version ${m['version']}');
    }
    double number(Object? v) => (v as num).toDouble();
    double? maybe(Object? v) => v == null ? null : number(v);
    DateTime date(Object? v) => DateTime.parse(v as String);
    Exercise exercise(Object? name, Object? gear) =>
        Exercise(name as String, Gear.values.byName(gear as String));
    Session session(dynamic s) =>
        Session(date(s['date']), s['workout'] as String, [
          for (final e in s['exercises'] as List)
            LoggedExercise(exercise(e['name'], e['gear']), [
              for (final x in e['sets'] as List)
                SetEntry(number(x[0]), x[1] as int, done: x[2] as bool),
            ]),
        ]);

    final table = <Food>[];
    final isSavedMeal = {for (final i in m['meals'] as List) i as int};
    for (final f in m['foodTable'] as List) {
      table.add(Food(
        f['name'] as String,
        number(f['kcal']),
        number(f['protein']),
        number(f['portion']),
        parts: [
          for (final p in f['parts'] as List)
            Part(table[p[0] as int], number(p[1])),
        ],
        servings: f['servings'] as int,
        // Meals saved before they were shared have no id yet.
        id: f['id'] as String? ??
            (isSavedMeal.contains(table.length) ? newId() : null),
        by: f['by'] as String?,
      ));
    }
    List<Food> foodList(Object? ids) =>
        [for (final i in ids as List) table[i as int]];
    FoodEntry entry(List<dynamic> e) {
      final extra = e.length > 4; // saved before linking was added if not
      return FoodEntry(date(e[0]), Meal.values.byName(e[1] as String),
          table[e[2] as int], number(e[3]),
          id: extra ? e[4] as String : null,
          by: extra ? e[5] as String? : null,
          partnerGrams: extra ? number(e[6]) : 0,
          bought: extra ? Set<String>.from(e[7] as List) : null,
          used: extra && e[8] as bool,
          sample: extra && e[9] as bool);
    }

    List<FoodEntry> entries(Object? list) =>
        [for (final e in list as List) entry(e as List)];

    final newLang = Lang.values.byName(m['lang'] as String);
    final newGoal = Goal.values.byName(m['goal'] as String);
    final newSex = Sex.values.byName(m['sex'] as String);
    final newActivity = Activity.values.byName(m['activity'] as String);
    final newHeight = number(m['height']);
    final newAge = m['age'] as int;
    final newAgeSetOn = date(m['ageSetOn']);
    final newKcal = maybe(m['kcalOverride']);
    final newSample = m['hasSample'] as bool;
    final newBody = [
      for (final b in m['body'] as List)
        BodyEntry(date(b[0]), number(b[1]), maybe(b[2])),
    ];
    if (newBody.isEmpty) throw const FormatException('No body weight');
    final newLibrary = [
      for (final e in m['library'] as List) exercise(e[0], e[1]),
    ];
    final newWorkouts = [
      for (final w in m['workouts'] as List)
        Workout(w['name'] as String, [
          for (final i in w['items'] as List)
            PlanItem(exercise(i[0], i[1]),
                sets: i[2] as int, reps: i[3] as int),
        ]),
    ];
    final newPicked = m['picked'] as int?;
    final newSessions = [for (final s in m['sessions'] as List) session(s)];
    final newDraft = m['draft'] == null ? null : session(m['draft']);
    final newFoods = foodList(m['foods']);
    final newMeals = foodList(m['meals']);
    final newEaten = entries(m['eaten']);
    final newPlan = entries(m['plan']);

    // Built-in exercises and foods added in a later version still show up.
    final knownExercises = {for (final e in newLibrary) e.name};
    final knownFoods = {for (final f in newFoods) f.name};
    newLibrary.addAll(library.where((e) => !knownExercises.contains(e.name)));
    newFoods.addAll(foods.where((f) => !knownFoods.contains(f.name)));

    void put<T>(List<T> list, List<T> items) => list
      ..clear()
      ..addAll(items);
    lang = newLang;
    name = m['name'] as String? ?? '';
    uid = m['uid'] as String?;
    household = m['household'] as String?;
    partnerId = m['partnerId'] as String?;
    names = Map<String, String>.from(m['names'] as Map? ?? const {});
    synced = Map<String, dynamic>.from(m['synced'] as Map? ?? const {});
    syncedMeals =
        Map<String, dynamic>.from(m['syncedMeals'] as Map? ?? const {});
    base = Map<String, String>.from(m['base'] as Map? ?? const {});
    goal = newGoal;
    sex = newSex;
    activity = newActivity;
    height = newHeight;
    _age = newAge;
    _ageSetOn = newAgeSetOn;
    kcalOverride = newKcal;
    hasSample = newSample;
    put(body, newBody);
    put(library, newLibrary);
    put(workouts, newWorkouts);
    picked = newPicked == null ? null : workouts.elementAtOrNull(newPicked);
    put(sessions, newSessions);
    draft = newDraft;
    put(foods, newFoods);
    put(meals, newMeals);
    put(eaten, newEaten);
    put(plan, newPlan);
    ready = true;
  }

  void _seed(double weight, double? waist) {
    hasSample = true;
    workouts.addAll([
      Workout('Push day', [
        PlanItem(_bench),
        PlanItem(_ohp),
        PlanItem(_incline, reps: 10),
        PlanItem(_pushdown, reps: 12),
      ]),
      Workout('Pull day', [
        PlanItem(_deadlift, reps: 5),
        PlanItem(_row),
        PlanItem(_pullup, reps: 7),
        PlanItem(_curl, reps: 12),
      ]),
      Workout('Leg day', [
        PlanItem(_squat, reps: 5),
        PlanItem(_rdl),
        PlanItem(_legPress, reps: 10),
        PlanItem(_calf, reps: 15),
      ]),
    ]);
    const lifts = <String, List<double>>{
      'Bench press': [50, 52.5, 52.5, 55, 57.5, 57.5, 60, 62.5],
      'Overhead press': [30, 30, 32.5, 35, 35, 35, 37.5, 37.5],
      'Incline dumbbell press': [16, 16, 18, 18, 18, 20, 20, 22],
      'Triceps pushdown': [20, 20, 25, 25, 25, 25, 30, 30],
      'Deadlift': [80, 85, 90, 90, 95, 100, 102.5, 105],
      'Barbell row': [40, 42.5, 45, 45, 47.5, 50, 50, 52.5],
      'Pull-up': [0, 0, 0, 0, 0, 0, 0, 0],
      'Biceps curl': [10, 10, 10, 12, 12, 12, 12, 14],
      'Back squat': [60, 65, 67.5, 70, 75, 77.5, 80, 82.5],
      'Romanian deadlift': [50, 55, 55, 60, 60, 65, 65, 67.5],
      'Leg press': [100, 110, 110, 120, 120, 130, 135, 140],
      'Calf raise': [40, 40, 45, 45, 50, 50, 50, 55],
    };
    final now = DateTime.now();
    for (var round = 0; round < 8; round++) {
      for (var w = 0; w < 3; w++) {
        final ago = (7 - round) * 7 + const [6, 4, 2][w];
        final date = DateTime(now.year, now.month, now.day - ago, 18);
        sessions.add(Session(date, workouts[w].name, [
          for (final item in workouts[w].items)
            LoggedExercise(item.exercise, [
              for (var s = 0; s < item.sets; s++)
                SetEntry(
                  lifts[item.exercise.name]![round],
                  item.exercise == _pullup
                      ? math.max(3, 4 + round ~/ 2 - s)
                      : item.reps - (s == 2 && round.isOdd ? 1 : 0),
                  done: true,
                ),
            ]),
        ]));
      }
    }
    const loss = [3.4, 3.1, 2.5, 2.6, 1.9, 1.3, 0.9, 0.4];
    const gain = [-2.1, -1.8, -1.8, -1.3, -1.0, -0.8, -0.3, -0.2];
    final drift = goal.bodyFirst ? loss : gain;
    for (var i = 0; i < 8; i++) {
      body.add(BodyEntry(
        DateTime(now.year, now.month, now.day - (8 - i) * 7, 8),
        round1(weight + drift[i]),
        waist == null
            ? null
            : round1(waist + drift[i] * (goal.bodyFirst ? 0.9 : 0.3)),
      ));
    }
    body.add(BodyEntry(now, weight, waist));
    meals.add(Food.meal('Mac and cheese with chicken', [
      Part(_pasta, 320),
      Part(_cheese, 160),
      Part(_chicken, 500),
      Part(_milk, 300),
    ], 4).tagged(newId(), null));
    for (var d = -7; d <= 4; d++) {
      final day = DateTime(now.year, now.month, now.day + d);
      _sampleDays[(d + 8) % 2].forEach((meal, items) {
        items.forEach((food, grams) {
          // Today has only breakfast logged; the rest is still planned.
          if (d < 0 || (d == 0 && meal == Meal.breakfast)) {
            eaten.add(FoodEntry(day, meal, food, grams));
          }
          if (d >= 0) {
            plan.add(FoodEntry(day, meal, food, grams, sample: true));
          }
        });
      });
    }
  }
}

final app = AppState();

/// Shares [app] with the widget tree. A widget that calls [watch] in its build
/// method rebuilds whenever the data changes, even when it is const.
class AppScope extends InheritedNotifier<AppState> {
  AppScope({super.key, required super.child}) : super(notifier: app);
}

AppState watch(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

// ---------------------------------------------------------------------------
// Sharing with a partner
// ---------------------------------------------------------------------------

final cloud = Cloud();
final link = PartnerLink();

Map<String, Object?> foodDoc(Food f) => {
      'name': f.name,
      'kcal': f.kcal,
      'protein': f.protein,
      'portion': f.portion,
      'servings': f.servings,
      'parts': [
        for (final p in f.parts) {...foodDoc(p.food), 'grams': p.grams},
      ],
    };

final _received = <String, Food>{};

Food _readFood(Map<dynamic, dynamic> d, {String? id, String? by}) {
  double number(Object? v) => (v as num).toDouble();
  return Food(
    d['name'] as String,
    number(d['kcal']),
    number(d['protein']),
    number(d['portion']),
    servings: (d['servings'] as num).toInt(),
    parts: [
      for (final p in d['parts'] as List)
        Part(foodFromDoc(p as Map), number(p['grams'])),
    ],
    id: id,
    by: by,
  );
}

/// A saved meal as the database holds it.
Map<String, Object?> mealDoc(Food m) => {...foodDoc(m), 'by': m.by ?? app.uid};

/// The food you already have that is just like this one, or else a new one.
Food foodFromDoc(Map<dynamic, dynamic> d) {
  final food = _readFood(d);
  final key = jsonEncode(foodDoc(food));
  for (final f in [...app.meals, ...app.foods]) {
    if (jsonEncode(foodDoc(f)) == key) return f;
  }
  return _received[key] ??= food;
}

/// Adds the foods in something your partner made to yours, so you can use
/// them too. Meals themselves are shared separately.
void _keep(Food food) {
  for (final p in food.parts) {
    _keep(p.food);
  }
  if (food.isMeal) return;
  final known = [...app.meals, ...app.foods]
      .any((f) => f.name.toLowerCase() == food.name.toLowerCase());
  if (!known) app.foods.add(food);
}

/// A planned entry as the database holds it, with amounts kept per person.
Map<String, Object?> planDoc(FoodEntry e) => {
      'day': isoDate(e.day),
      'meal': e.meal.name,
      'food': foodDoc(e.food),
      'portions': {
        if (e.grams > 0) app.uid!: e.grams,
        if (e.partnerGrams > 0 && app.partnerId != null)
          app.partnerId!: e.partnerGrams,
      },
      'by': e.by ?? app.uid,
      'bought': e.bought.toList()..sort(),
      'used': e.used,
    };

/// Keeps the meal plan and My meals the same as the shared ones.
class PartnerLink {
  StreamSubscription<Household>? _household;
  StreamSubscription<Map<String, Map<String, dynamic>>>? _plan;
  StreamSubscription<Map<String, Map<String, dynamic>>>? _meals;
  Map<String, Map<String, dynamic>>? _remote;
  Map<String, Map<String, dynamic>>? _remoteMeals;
  bool _starting = false;

  /// What went wrong, if anything, to show on the partner screen.
  final problem = ValueNotifier<String?>(null);

  bool get live => _household != null;

  void _failed(Object e) {
    debugPrint('Sharing: $e');
    problem.value = problemText(e);
  }

  Future<void> start() async {
    if (app.household == null || _starting || live || !kIsWeb) return;
    _starting = true;
    try {
      await cloud.ready();
      if (app.household == null) return;
      if (cloud.uid != app.uid) {
        // Signed out, for example because browser data was cleared.
        app.change(_forget);
        problem.value = 'You were signed out, so link again.';
        return;
      }
      _listen(app.household!);
      _push();
    } catch (e) {
      _failed(e);
    } finally {
      _starting = false;
    }
  }

  void stop() {
    _household?.cancel();
    _plan?.cancel();
    _meals?.cancel();
    _household = null;
    _plan = null;
    _meals = null;
    _remote = null;
    _remoteMeals = null;
  }

  void _listen(String id) {
    _household = cloud.household(id).listen((h) {
      problem.value = null;
      if (!h.members.contains(app.uid)) {
        stop();
        app.change(_forget);
        return;
      }
      final partner = h.members.where((m) => m != app.uid).firstOrNull;
      final names = {...app.names, ...h.names};
      if (partner != app.partnerId || !mapEquals(names, app.names)) {
        app.change(() {
          final moved = partner != app.partnerId;
          app.partnerId = partner;
          app.names = names;
          if (moved) _apply();
        });
      }
      // Only now is it known who the partner is, which reading the plan needs.
      _plan ??= cloud.plan(id).listen((docs) {
        _remote = docs;
        app.change(_apply);
      }, onError: _failed);
      _meals ??= cloud.meals(id).listen((docs) {
        _remoteMeals = docs;
        app.change(_applyMeals);
      }, onError: _failed);
    }, onError: _failed);
  }

  /// Makes the plan on this phone match the shared one. Entries are updated in
  /// place, so a sheet that has one open still changes the right thing.
  void _apply() {
    final docs = _remote;
    if (docs == null) return;
    final current = {for (final e in app.plan) e.id: e};
    final plan = <FoodEntry>[];
    final synced = <String, dynamic>{};
    for (final id in docs.keys.toList()..sort()) {
      try {
        final d = docs[id]!;
        final portions = d['portions'] as Map;
        double amountOf(String? who) =>
            (portions[who] as num?)?.toDouble() ?? 0;
        final mine = amountOf(app.uid);
        final theirs = app.partnerId == null ? 0.0 : amountOf(app.partnerId);
        if (mine <= 0 && theirs <= 0) continue;
        final food = foodFromDoc(d['food'] as Map);
        final entry = current[id] ??
            FoodEntry(DateTime.parse(d['day'] as String),
                Meal.values.byName(d['meal'] as String), food, mine,
                id: id);
        entry
          ..food = food
          ..grams = mine
          ..partnerGrams = theirs
          ..by = d['by'] as String?
          ..used = d['used'] == true
          ..bought = Set<String>.from(d['bought'] as List? ?? const []);
        plan.add(entry);
        synced[id] = planDoc(entry);
        if (!app.synced.containsKey(id)) _keep(food);
      } catch (e) {
        debugPrint('Skipped a shared entry: $e');
      }
    }
    app.plan
      ..clear()
      ..addAll(plan);
    app.synced = synced;
    _relink();
  }

  /// Brings in your partner's changes to meals, keeping what you changed here
  /// and haven't sent yet.
  void _applyMeals() {
    final docs = _remoteMeals;
    if (docs == null) return;
    final base = app.syncedMeals; // what was shared before these changes
    final local = {for (final m in app.meals) m.id!: m};
    final synced = <String, dynamic>{};
    final meals = <Food>[];
    for (final id in {...local.keys, ...docs.keys}) {
      final mine = local[id];
      Food? theirs;
      final d = docs[id];
      if (d != null) {
        try {
          theirs = _readFood(d, id: id, by: d['by'] as String?);
          synced[id] = mealDoc(theirs);
        } catch (e) {
          debugPrint('Skipped a shared meal: $e');
          if (mine != null) meals.add(mine);
          continue;
        }
      }
      if (mine == null) {
        // New from your partner, unless you have just deleted it.
        if (theirs != null && !base.containsKey(id)) meals.add(theirs);
      } else if (jsonEncode(mealDoc(mine)) != jsonEncode(base[id])) {
        meals.add(mine); // your change, not sent yet
      } else if (theirs != null) {
        final same = jsonEncode(mealDoc(mine)) == jsonEncode(synced[id]);
        meals.add(same ? mine : theirs);
      } // else your partner deleted it
    }
    for (final m in meals) {
      for (final p in m.parts) {
        _keep(p.food);
      }
    }
    // The same recipe twice, for example the sample meal on both phones,
    // becomes one. Both phones keep the same one.
    final kept = <String, Food>{};
    for (final m in meals) {
      final key = jsonEncode(foodDoc(m));
      final other = kept[key];
      if (other == null || m.id!.compareTo(other.id!) < 0) kept[key] = m;
    }
    app.meals
      ..clear()
      ..addAll(meals.where((m) => identical(kept[jsonEncode(foodDoc(m))], m)));
    app.syncedMeals = synced;
    _relink();
  }

  /// Planned meals point at your saved meal with the same recipe, so editing it
  /// updates them.
  void _relink() {
    final saved = {for (final m in app.meals) jsonEncode(foodDoc(m)): m};
    for (final e in app.plan) {
      if (e.food.isMeal) e.food = saved[jsonEncode(foodDoc(e.food))] ?? e.food;
    }
  }

  /// Sends what changed on this phone.
  void _push() {
    final id = app.household;
    if (id == null || app.uid == null) return;
    void send(Future<void> write) => unawaited(write.catchError(_failed));
    // Old plans aren't worth sharing, or loading every time.
    app.plan.removeWhere((e) => daysBetween(e.day, DateTime.now()) > 14);
    final now = {for (final e in app.plan) e.id: planDoc(e)};
    now.forEach((key, doc) {
      final old = app.synced[key] as Map?;
      if (old == null) {
        send(cloud.addEntry(id, key, doc));
        return;
      }
      final changes = {
        for (final field in doc.keys)
          if (jsonEncode(doc[field]) != jsonEncode(old[field]))
            field: doc[field],
      };
      if (changes.isNotEmpty) send(cloud.changeEntry(id, key, changes));
    });
    for (final key in app.synced.keys) {
      if (!now.containsKey(key)) send(cloud.removeEntry(id, key));
    }
    app.synced = now;

    // Not before the shared meals have been read once: a write the database
    // refuses must not later look like your partner deleting the meal.
    if (_remoteMeals == null) return;
    final meals = {for (final m in app.meals) m.id!: mealDoc(m)};
    meals.forEach((key, doc) {
      if (jsonEncode(doc) != jsonEncode(app.syncedMeals[key])) {
        send(cloud.saveMeal(id, key, doc));
      }
    });
    for (final key in app.syncedMeals.keys) {
      if (!meals.containsKey(key)) send(cloud.removeMeal(id, key));
    }
    app.syncedMeals = meals;
  }

  void onChange() {
    if (app.household == null) return;
    if (!live) {
      unawaited(start());
      return;
    }
    _push();
    if (app.name.isNotEmpty && app.names[app.uid] != app.name) {
      app.names = {...app.names, app.uid!: app.name};
      unawaited(cloud.setName(app.household!, app.name).catchError(_failed));
    }
  }

  void _attach(String uid, String household) {
    stop();
    app.change(() {
      // Made-up sample meals would only get in your partner's way.
      app.plan.removeWhere((e) => e.sample);
      app.uid = uid;
      app.household = household;
      app.partnerId = null;
      app.names = {uid: app.name};
      app.synced = {};
      app.syncedMeals = {};
      // New ids, so meals you once shared can't write over your partner's
      // newer versions. Identical ones are merged once both are read.
      for (var i = 0; i < app.meals.length; i++) {
        app.meals[i] = app.meals[i].tagged(newId(), app.meals[i].by);
      }
      _relink();
    });
    unawaited(start());
  }

  /// Back to planning alone, keeping your own amounts.
  void _forget() {
    stop();
    app.household = null;
    app.partnerId = null;
    app.synced = {};
    app.syncedMeals = {};
    app.plan.removeWhere((e) => e.grams <= 0);
    for (final e in app.plan) {
      e.partnerGrams = 0;
    }
  }

  /// Makes a code for your partner, setting up the shared plan first if needed.
  Future<String> invite() async {
    final uid = await cloud.me();
    if (app.household == null) _attach(uid, await cloud.create(app.name));
    return cloud.invite(app.household!);
  }

  Future<void> join(String code) async {
    final uid = await cloud.me();
    _attach(uid, await cloud.join(code, app.name));
  }

  Future<void> unlink() async {
    final id = app.household!;
    await cloud.ready();
    stop(); // so your own leaving isn't read back as a change
    try {
      await cloud.leave(id);
    } catch (e) {
      unawaited(start());
      rethrow;
    }
    app.change(_forget);
  }
}

// ---------------------------------------------------------------------------
// Your account
// ---------------------------------------------------------------------------

final account = AccountSync();

/// What the app would save, as plain data.
Map<String, dynamic> _plain(AppState state) =>
    jsonDecode(jsonEncode(state.toSave())) as Map<String, dynamic>;

/// Keeps a signed-in account's data the same on every device it's used on.
/// Guests have no account, and nothing of theirs leaves the device.
class AccountSync {
  StreamSubscription<Records>? _data;
  Records? _remote;
  bool _starting = false;

  /// What went wrong, if anything, to show on the account screen.
  final problem = ValueNotifier<String?>(null);

  /// The session is gone, for example because browser data was cleared.
  bool signedOut = false;

  late final Map<String, dynamic> _blank = _plain(AppState());

  void _failed(Object e) {
    debugPrint('Account: $e');
    problem.value = problemText(e);
  }

  /// Your data as records. With a partner linked, the plan and meals are
  /// theirs too and are kept with them instead.
  Records _records() {
    if (!app.ready) return {};
    final records = toRecords(_plain(app), _blank);
    if (app.household != null) {
      records.removeWhere((key, _) => isSharedRecord(key));
    }
    return records;
  }

  Future<void> resume() async {
    if (app.account != null) return start();
    // Accounts saved before they held everything: move this device's data in.
    if (!kIsWeb || app.uid == null) return;
    try {
      await cloud.ready();
      final email = cloud.email;
      if (email != null && cloud.uid == app.uid) {
        await _use(cloud.uid!, email, null);
      }
    } catch (e) {
      debugPrint('Account: $e');
    }
  }

  Future<void> start() async {
    if (app.account == null || _data != null || _starting || !kIsWeb) return;
    _starting = true;
    try {
      await cloud.ready();
      if (app.account == null) return;
      signedOut = cloud.uid != app.account;
      if (signedOut) {
        problem.value = 'You were signed out. Sign in again.';
        return;
      }
      problem.value = null;
      _data = cloud.data(app.account!).listen((records) {
        problem.value = null;
        _remote = records;
        _apply();
      }, onError: _failed);
      unawaited(_findPartner());
    } catch (e) {
      _failed(e);
    } finally {
      _starting = false;
    }
  }

  /// Another of your devices may have linked or unlinked a partner.
  Future<void> _findPartner() async {
    final before = app.household;
    try {
      final home = await cloud.findHousehold();
      if (app.account == null || app.household != before) return;
      if (home != null && home != before) {
        link._attach(app.account!, home);
      } else if (home == null && before != null) {
        app.change(link._forget);
      }
    } catch (e) {
      debugPrint('Account: $e');
    }
  }

  void stop() {
    _data?.cancel();
    _data = null;
    _remote = null;
    signedOut = false;
    problem.value = null;
  }

  /// Sends what changed here. Not before the account has been read once.
  void onChange() {
    if (app.account == null || _remote == null || !app.ready) return;
    final mine = _records();
    final now = marks(mine);
    final changed = <String, String?>{
      for (final key in {...now.keys, ...app.base.keys})
        if (now[key] != app.base[key]) key: mine[key],
    };
    app.base = now;
    _send(changed);
  }

  void _send(Map<String, String?> changed) {
    if (changed.isEmpty) return;
    final chunks = <String, Map<String, String?>>{};
    changed.forEach(
        (key, value) => (chunks[chunkOf(key)] ??= {})[key] = value);
    unawaited(cloud.writeData(app.account!, chunks).catchError(_failed));
  }

  /// Brings in what other devices changed, keeping what was changed here and
  /// isn't saved yet.
  void _apply() {
    final remote = _remote;
    if (remote == null || app.account == null) return;
    final theirs = app.household == null
        ? remote
        : {
            for (final e in remote.entries)
              if (!isSharedRecord(e.key)) e.key: e.value,
          };
    // A new account, or one that was cleared, still going through set-up.
    if (!app.ready && !hasData(theirs)) return;
    final mine = _records();
    final merged = app.ready ? merge(app.base, mine, theirs) : theirs;
    app.base = marks(merged);
    _send({
      for (final key in {...remote.keys, ...merged.keys})
        if (remote[key] != merged[key]) key: merged[key],
    });
    if (mapEquals(merged, mine)) {
      app.change(() {}); // to save what is now in step
    } else {
      _show(merged);
    }
  }

  void _show(Records records) {
    if (!hasData(records)) {
      // Cleared on another device.
      link.stop();
      app.reset();
      return;
    }
    final all = {
      ...records,
      if (app.household != null)
        for (final e in toRecords(_plain(app), _blank).entries)
          if (isSharedRecord(e.key)) e.key: e.value,
    };
    app.change(() {
      app.restore(fromRecords(all, _plain(app), _blank));
      link._relink();
    });
  }

  Future<void> create(String email, String password) async {
    final uid = await cloud.createAccount(email, password);
    await _use(uid, email, null);
  }

  Future<void> signIn(String email, String password) async {
    if (app.account == null && app.household != null) {
      throw const CloudProblem(
          'Unlink from your partner first, or create an account instead to keep the link.');
    }
    final uid = await cloud.signInWithEmail(email, password);
    if (app.account == uid) {
      stop();
      await start();
      unawaited(link.start());
      return;
    }
    final Records saved;
    try {
      saved = await cloud.fetchData(uid);
    } catch (e) {
      await cloud.signOut();
      rethrow;
    }
    if (app.account != null) {
      link.stop();
      app.reset(); // another account's data mustn't end up in this one
    }
    await _use(uid, email, hasData(saved) ? saved : null);
  }

  /// Makes this device work on the account. With [saved] it shows what the
  /// account holds, and guest data stays put for after logging out. Without,
  /// what is on the device moves into the account.
  Future<void> _use(String uid, String email, Records? saved) async {
    stop();
    final wasGuest = app.account == null;
    if (saved != null) link.stop();
    app.change(() {
      app.account = uid;
      app.email = email;
      app.base = {};
      if (saved != null) {
        _received.clear();
        app.restore(fromRecords(saved, _blank, _blank));
        app.base = marks(saved);
      }
    });
    if (_diskWorks) {
      await _disk.setString(
          _loginKey, jsonEncode({'uid': uid, 'email': email}));
      if (app.ready) {
        await _disk.setString(_accountKey, jsonEncode(app.toSave()));
      } else {
        await _disk.remove(_accountKey);
      }
      if (saved == null && wasGuest) await _disk.remove(_saveKey);
    }
    await start();
  }

  /// Whether everything done here has reached the account.
  Future<bool> allSaved() async {
    if (!app.ready) return true;
    onChange();
    if (!mapEquals(marks(_records()), app.base)) return false;
    try {
      await cloud.ready();
      await cloud.flush();
      return problem.value == null;
    } catch (_) {
      return false;
    }
  }

  /// Takes the account off this device and goes back to being a guest.
  Future<void> logOut() async {
    await cloud.ready();
    stop();
    link.stop();
    await cloud.signOut();
    final guest = _diskWorks ? await _disk.getString(_saveKey) : null;
    app.change(() {
      final lang = app.lang;
      app.reset();
      app.lang = lang; // still the same person at the screen
      app.account = app.email = null;
    });
    if (_diskWorks) {
      await _disk.remove(_accountKey);
      await _disk.remove('${_accountKey}_unreadable');
      await _disk.remove(_loginKey);
    }
    if (guest != null) {
      try {
        app.change(
            () => app.restore(jsonDecode(guest) as Map<String, dynamic>));
      } catch (e) {
        debugPrint('Guest data could not be opened: $e');
      }
    }
    unawaited(link.start());
  }
}

// ---------------------------------------------------------------------------
// Saving
// ---------------------------------------------------------------------------

const _saveKey = 'workout_data'; // a guest's
const _accountKey = 'workout_data_account'; // the signed-in account's
const _loginKey = 'workout_account'; // which account that is
const _saveVersion = 1;

final _disk = SharedPreferencesAsync();

String get _activeKey => app.account == null ? _saveKey : _accountKey;

/// Lets a message show from anywhere, such as when saving fails.
final _messenger = GlobalKey<ScaffoldMessengerState>();

/// True when there was saved data but it couldn't be opened.
bool loadFailed = false;

bool _diskWorks = true;
bool _saving = false;
bool _unsaved = false;
bool _warned = false;

/// Opens what was saved last time, then saves again after every change.
Future<void> loadApp() async {
  try {
    final login = await _disk.getString(_loginKey);
    if (login != null) {
      try {
        final m = jsonDecode(login) as Map;
        app.email = m['email'] as String;
        app.account = m['uid'] as String;
      } catch (e) {
        debugPrint('Saved login could not be read: $e');
      }
    }
    final text = await _disk.getString(_activeKey);
    if (text != null) {
      try {
        app.restore(jsonDecode(text) as Map<String, dynamic>);
      } catch (e) {
        debugPrint('Saved data could not be opened: $e');
        // Set aside, so starting over doesn't write over it.
        await _disk.setString('${_activeKey}_unreadable', text);
        loadFailed = true;
      }
    }
  } catch (e) {
    // Nothing could be read, so don't risk writing over what may be there.
    debugPrint('Storage is not available: $e');
    _diskWorks = false;
  }
  // These go first, so what they note is saved too.
  app.addListener(link.onChange);
  app.addListener(account.onChange);
  app.addListener(saveApp);
}

/// Changes made while a save is running are picked up by one more save.
Future<void> saveApp() async {
  if (!app.ready) return;
  _unsaved = true;
  if (_saving) return;
  _saving = true;
  while (_unsaved && app.ready) {
    _unsaved = false;
    try {
      if (!_diskWorks) throw StateError('Storage is not available');
      await _disk.setString(_activeKey, jsonEncode(app.toSave()));
      _warned = false;
    } catch (e) {
      debugPrint('Could not save: $e');
      if (!_warned) {
        _warned = true;
        _messenger.currentState?.showSnackBar(const SnackBar(
          content: Tr(
              'Your changes couldn’t be saved. Export your data so you don’t lose it.'),
          backgroundColor: C.ink,
        ));
      }
    }
  }
  _saving = false;
}

/// Deletes everything, on this device and in your account, and goes back to
/// the setup screen. Ending a partner link and emptying the account need the
/// internet: if that fails, nothing on the device is deleted. The email login
/// stays.
Future<void> clearMyData() async {
  final uid = app.account;
  account.stop();
  try {
    if (app.household != null) await link.unlink();
    if (uid != null) {
      if (await cloud.me() != uid) {
        throw const CloudProblem('You were signed out. Sign in again.');
      }
      // If this fails halfway, what is here gets saved to the account again.
      app.change(() => app.base = {});
      await cloud.deleteData(uid);
    }
  } catch (_) {
    unawaited(account.start());
    rethrow;
  }
  if (_diskWorks) {
    for (final key in [_saveKey, _accountKey]) {
      await _disk.remove(key);
      await _disk.remove('${key}_unreadable');
    }
  }
  app.reset();
  unawaited(account.start());
}

// ---------------------------------------------------------------------------
// Language
// ---------------------------------------------------------------------------

enum Lang {
  en('English'),
  lt('Lietuvių');

  const Lang(this.label);
  final String label;
}

/// Translates a text. The English text is the key; {0}, {1} are filled in from
/// [args], which are translated too. Anything unknown, such as a name you typed
/// yourself, comes back unchanged.
String t(String text, [List<Object> args = const []]) {
  var out = app.lang == Lang.lt ? _lt[text] ?? text : text;
  for (var i = 0; i < args.length; i++) {
    out = out.replaceAll('{$i}', t('${args[i]}'));
  }
  return out;
}

/// A [Text] that shows the chosen language.
class Tr extends StatelessWidget {
  const Tr(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.textScaler,
    this.semanticsLabel,
  });
  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final TextScaler? textScaler;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    watch(context);
    return Text(
      t(text),
      style: style,
      textAlign: textAlign,
      textScaler: textScaler,
      semanticsLabel: semanticsLabel == null ? null : t(semanticsLabel!),
    );
  }
}

/// For searching and sorting: ignores case and Lithuanian accents.
String fold(String s) {
  const from = 'ąčęėįšųūž';
  const to = 'aceeisuuz';
  var out = s.toLowerCase();
  for (var i = 0; i < from.length; i++) {
    out = out.replaceAll(from[i], to[i]);
  }
  return out;
}

String capital(String s) =>
    s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// Built-in names are stored in English and shown in the chosen language, so
/// these compare what is on screen.
int byName(String a, String b) => fold(t(a)).compareTo(fold(t(b)));
bool nameHas(String name, String typed) => fold(t(name)).contains(fold(typed));
bool isNamed(String name, String typed) =>
    typed.toLowerCase() == name.toLowerCase() ||
    typed.toLowerCase() == t(name).toLowerCase();

/// What was typed, or the stored name if the text was left as it was.
String typedName(TextEditingController field, String? stored) {
  final text = field.text.trim();
  return stored != null && text == t(stored) ? stored : text;
}

/// Lithuanian has three plural forms, and a fourth case for fractions:
/// 1 porcija, 2 porcijos, 10 porcijų, 1,5 porcijos.
String _ltForm(num n, String one, String few, String many) {
  if (n != n.roundToDouble()) return few;
  final i = n.round();
  if (i % 10 == 0 || (i % 100 > 10 && i % 100 < 20)) return many;
  return i % 10 == 1 ? one : few;
}

const _ltNouns = <String, (String, String, String)>{
  'set': ('serija', 'serijos', 'serijų'),
  'rep': ('pakart.', 'pakart.', 'pakart.'),
  'exercise': ('pratimas', 'pratimai', 'pratimų'),
  'workout': ('treniruotė', 'treniruotės', 'treniruočių'),
  'check-in': ('matavimas', 'matavimai', 'matavimų'),
  'food log': ('maisto įrašas', 'maisto įrašai', 'maisto įrašų'),
  'serving': ('porcija', 'porcijos', 'porcijų'),
};

/// Flutter's own texts, such as those in the date picker.
class _LtMaterial extends DefaultMaterialLocalizations {
  const _LtMaterial();

  @override
  String get okButtonLabel => 'Gerai';
  @override
  String get cancelButtonLabel => 'Atšaukti';
  @override
  String get closeButtonTooltip => 'Uždaryti';
  @override
  String get backButtonTooltip => 'Atgal';
  @override
  String get modalBarrierDismissLabel => 'Uždaryti';
  @override
  String get scrimLabel => 'Fonas';
  @override
  String get cutButtonLabel => 'Iškirpti';
  @override
  String get copyButtonLabel => 'Kopijuoti';
  @override
  String get pasteButtonLabel => 'Įklijuoti';
  @override
  String get selectAllButtonLabel => 'Pasirinkti viską';
  @override
  String get previousMonthTooltip => 'Ankstesnis mėnuo';
  @override
  String get nextMonthTooltip => 'Kitas mėnuo';
  @override
  String get selectYearSemanticsLabel => 'Pasirinkti metus';
  @override
  String get inputDateModeButtonLabel => 'Įvesti ranka';
  @override
  String get calendarModeButtonLabel => 'Rodyti kalendorių';
  @override
  String get dateInputLabel => 'Įvesk datą';
  @override
  String get dateHelpText => 'mmmm-mm-dd';
  @override
  String get invalidDateFormatLabel => 'Įvesk datą taip: 2026-12-27';
  @override
  String get dateOutOfRangeLabel => 'Šios datos pasirinkti negalima';
  @override
  String get currentDateLabel => 'Šiandien';
  @override
  String tabLabel({required int tabIndex, required int tabCount}) =>
      '$tabIndex skirtukas iš $tabCount';
  @override
  int get firstDayOfWeekIndex => 1;
  @override
  List<String> get narrowWeekdays =>
      const ['S', 'P', 'A', 'T', 'K', 'P', 'Š']; // Sunday first
  @override
  String formatMonthYear(DateTime date) =>
      '${date.year} m. ${_monthNamesLt[date.month - 1]}';
  @override
  String formatMediumDate(DateTime date) => capital(shortDate(date));
  @override
  String formatShortDate(DateTime date) => isoDate(date);
  @override
  String formatShortMonthDay(DateTime date) => shortDate(date);
  @override
  String formatFullDate(DateTime date) => '${date.year} m. ${longDate(date)}';
  @override
  String formatCompactDate(DateTime date) => isoDate(date);
  @override
  DateTime? parseCompactDate(String? text) =>
      text == null ? null : DateTime.tryParse(text.trim());
}

class _LtMaterialDelegate
    extends LocalizationsDelegate<MaterialLocalizations> {
  const _LtMaterialDelegate();
  @override
  bool isSupported(Locale locale) => locale.languageCode == 'lt';
  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture(const _LtMaterial());
  @override
  bool shouldReload(_LtMaterialDelegate old) => false;
}

class _LtCupertinoDelegate
    extends LocalizationsDelegate<CupertinoLocalizations> {
  const _LtCupertinoDelegate();
  @override
  bool isSupported(Locale locale) => locale.languageCode == 'lt';
  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      SynchronousFuture(const DefaultCupertinoLocalizations());
  @override
  bool shouldReload(_LtCupertinoDelegate old) => false;
}

const _lt = <String, String>{
  // Tabs and shared words
  'Today': 'Šiandien',
  'Tomorrow': 'Rytoj',
  'Yesterday': 'Vakar',
  'Workouts': 'Treniruotės',
  'Food': 'Maistas',
  'Progress': 'Pažanga',
  'Profile': 'Profilis',
  'Add': 'Pridėti',
  'Log': 'Įrašyti',
  'Save': 'Išsaugoti',
  'Start': 'Pradėti',
  'Done': 'Baigta',
  'Name': 'Pavadinimas',
  'Remove': 'Pašalinti',
  'Keep it': 'Palikti',
  'Delete {0}?': 'Ištrinti „{0}“?',
  'Remove {0}': 'Pašalinti: {0}',
  'Add {0}': 'Pridėti: {0}',
  '{0}, {1} and {2}': '{0}, {1} ir {2}',

  // Goal, sex, activity
  'Lose weight': 'Numesti svorio',
  'Gain muscle': 'Auginti raumenis',
  'Get stronger': 'Sustiprėti',
  'Stay healthy': 'Palaikyti sveikatą',
  'Progress opens on your weight and waist':
      'Pažangoje pirmiausia rodomas svoris ir liemuo',
  'Progress opens on your lifts': 'Pažangoje pirmiausia rodomi pratimai',
  'Male': 'Vyras',
  'Female': 'Moteris',
  'Mostly sitting': 'Daugiausia sėdžiu',
  'Little or no exercise': 'Sportuoju mažai arba visai ne',
  'Lightly active': 'Šiek tiek judu',
  '1 to 3 workouts a week': '1–3 treniruotės per savaitę',
  'Active': 'Judu aktyviai',
  '3 to 5 workouts a week': '3–5 treniruotės per savaitę',
  'Very active': 'Judu labai aktyviai',
  '6 or more workouts, or a physical job':
      '6 ar daugiau treniruočių arba fizinis darbas',

  // Saving
  'Your changes couldn’t be saved. Export your data so you don’t lose it.':
      'Pakeitimų išsaugoti nepavyko. Eksportuok duomenis, kad jų neprarastum.',
  'Your saved data couldn’t be opened, so you’re starting fresh. A copy of it is kept on this phone.':
      'Išsaugotų duomenų atidaryti nepavyko, todėl pradedi iš naujo. Jų kopija '
          'liko šiame telefone.',

  // Partner
  'Your name': 'Tavo vardas',
  'Enter your name': 'Įvesk savo vardą',
  'Save name': 'Išsaugoti vardą',
  'Partner': 'Partneris',
  'Link partner': 'Susieti partnerį',
  'Not linked': 'Nesusieta',
  'Linked with {0}': 'Susieta: {0}',
  'Waiting for your partner to join': 'Laukiama, kol prisijungs partneris',
  'Plan meals and shop together. You share your meals, the meal plan and the shopping list. Workouts, weight and what you eat stay private.':
      'Planuokite valgius ir apsipirkite kartu. Bendri bus tik patiekalai, '
          'valgiaraštis ir pirkinių sąrašas. Treniruotės, svoris ir tai, ką valgai, lieka '
          'tik tau.',
  'Create invite code': 'Sukurti pakvietimo kodą',
  'New invite code': 'Naujas pakvietimo kodas',
  'Send this code to your partner. It works once, for 24 hours.':
      'Nusiųsk šį kodą partneriui. Jis galioja vieną kartą, 24 valandas.',
  'Copy code': 'Kopijuoti kodą',
  'Code copied': 'Kodas nukopijuotas',
  'Got a code from your partner?': 'Gavai kodą iš partnerio?',
  'Invite code': 'Pakvietimo kodas',
  'Join': 'Prisijungti',
  'Unlink': 'Atsieti',
  'Unlink from your partner?': 'Atsieti nuo partnerio?',
  'You keep the meals and what you planned for yourself. Sharing stops.':
      'Patiekalai ir tai, ką suplanavai sau, liks. Bendrinimas sustos.',
  'Linking works in the web version for now.':
      'Kol kas susieti galima tik internetinėje versijoje.',
  'Account': 'Paskyra',
  'Sign in': 'Prisijungti prie paskyros',
  'Signed in as {0}': 'Prisijungta: {0}',
  'Email': 'El. paštas',
  'Password': 'Slaptažodis',
  'Forgot password?': 'Pamiršai slaptažodį?',
  'Check your email for a link to set a new password.':
      'Paštu gausi nuorodą naujam slaptažodžiui nustatyti.',
  'This removes every workout and all history, including anything you added. Your profile, latest check-in, meals and the shared meal plan stay.':
      'Bus ištrintos visos treniruotės ir istorija, taip pat ir tai, ką '
          'pridėjai. Profilis, paskutiniai matavimai, patiekalai ir bendras '
          'valgiaraštis liks.',
  'It’s removed for your partner too.': 'Jis dings ir partneriui.',
  'You were signed out, so link again.':
      'Buvai atjungtas, todėl susiek iš naujo.',
  'That code doesn’t work. It may be mistyped, used or expired.':
      'Šis kodas netinka. Gal įvestas su klaida, panaudotas ar nebegalioja.',
  'The database refused this. Check that its rules are published.':
      'Duomenų bazė atmetė užklausą. Patikrink, ar paskelbtos jos taisyklės.',
  'This way of signing in isn’t turned on in Firebase.':
      'Toks prisijungimo būdas neįjungtas „Firebase“.',
  'That email already has an account. Sign in.':
      'Šis el. paštas jau turi paskyrą. Prisijunk.',
  'That doesn’t look like an email address.': 'Tai nepanašu į el. paštą.',
  'Use a password of at least 6 characters.':
      'Slaptažodį turi sudaryti bent 6 ženklai.',
  'The email or password is wrong.': 'Neteisingas el. paštas arba slaptažodis.',
  'Too many tries. Wait a while and try again.':
      'Per daug bandymų. Palauk ir bandyk dar kartą.',
  'Couldn’t connect. Check your internet and try again.':
      'Prisijungti nepavyko. Patikrink internetą ir bandyk dar kartą.',
  'Who is it for?': 'Kam?',
  'Me': 'Man',
  'Both': 'Abiem',
  'You': 'Tu',
  'Only you': 'Tik tau',
  'Only {0}: {1}': 'Tik {0}: {1}',
  'You both, {0}: {1}': 'Abiem, {0}: {1}',
  'Added by {0}': 'Pridėjo {0}',

  // Set-up
  'What are you training for?': 'Koks tavo tikslas?',
  'Pick a goal': 'Pasirink tikslą',
  'About you': 'Apie tave',
  'Used to work out your daily calories.':
      'Pagal tai apskaičiuojamos dienos kalorijos.',
  'Pick one': 'Pasirink',
  'How active are you?': 'Kiek judi?',
  'Pick how active you are': 'Pasirink, kiek judi',
  'Start tracking': 'Pradėti',

  // Numbers and units
  'Age': 'Amžius',
  'Height': 'Ūgis',
  'Weight': 'Svoris',
  'Waist': 'Liemuo',
  'Added weight': 'Papildomas svoris',
  'Reps': 'Pakartojimai',
  'Amount': 'Kiekis',
  'Servings': 'Porcijos',
  'Calories': 'Kalorijos',
  'Protein': 'Baltymai',
  'years': 'm.',
  'reps': 'pakart.',
  '{0} reps': '{0} pakart.',
  'Optional': 'Nebūtina',
  '{0}, tap to type': '{0}, paliesk ir įvesk',
  'Use {0} to {1}': 'Nuo {0} iki {1}',
  'Enter your age': 'Įvesk amžių',
  'Enter your height': 'Įvesk ūgį',
  'Enter your weight': 'Įvesk svorį',
  'Enter your added weight': 'Įvesk papildomą svorį',
  'Enter your reps': 'Įvesk pakartojimus',
  'Enter your amount': 'Įvesk kiekį',
  'Enter your servings': 'Įvesk porcijas',
  'Enter the calories': 'Įvesk kalorijas',
  'Enter the protein': 'Įvesk baltymus',
  'Set weight': 'Nustatyti svorį',
  'Set added weight': 'Nustatyti papildomą svorį',
  'Set reps': 'Nustatyti pakartojimus',
  'Set amount': 'Nustatyti kiekį',
  'Set servings': 'Nustatyti porcijas',
  'Save age': 'Išsaugoti amžių',
  'Save height': 'Išsaugoti ūgį',
  'Less weight': 'Mažiau svorio',
  'More weight': 'Daugiau svorio',
  'Less added weight': 'Mažiau papildomo svorio',
  'More added weight': 'Daugiau papildomo svorio',
  'Less reps': 'Mažiau pakartojimų',
  'Fewer reps': 'Mažiau pakartojimų',
  'More reps': 'Daugiau pakartojimų',
  'Less amount': 'Mažesnis kiekis',
  'More amount': 'Didesnis kiekis',
  'Less servings': 'Mažiau porcijų',
  'Fewer servings': 'Mažiau porcijų',
  'More servings': 'Daugiau porcijų',
  'Fewer sets': 'Mažiau serijų',
  'More sets': 'Daugiau serijų',

  // Barbell
  'Lighter than the empty 20 kg bar': 'Lengviau nei tuščias 20 kg grifas',
  'Just the 20 kg bar': 'Tik 20 kg grifas',
  '{0} kg each side': 'Kiekvienoje pusėje: {0} kg',
  '{0} kg a side doesn’t fit standard plates':
      'Po {0} kg kiekvienoje pusėje standartiniais svoriais neuždėsi',
  '{0} kg each side, {1} kg a side doesn’t fit standard plates':
      'Kiekvienoje pusėje: {0} kg, dar po {1} kg standartiniais svoriais '
          'neuždėsi',
  '{0}, {1} kg: {2}': '{0}, {1} kg. {2}',

  // Today
  'Last done {0}': 'Paskutinį kartą {0}',
  'Not done yet': 'Dar nedaryta',
  'Start workout': 'Pradėti treniruotę',
  'Continue workout': 'Tęsti treniruotę',
  'Continue': 'Tęsti',
  'Started {0}, not finished yet': 'Pradėta {0}, dar nebaigta',
  'Choose another workout': 'Pasirinkti kitą treniruotę',
  'Choose a workout': 'Pasirink treniruotę',
  'Build your first workout': 'Susikurk pirmą treniruotę',
  'Pick the exercises once, then log your weights each time.':
      'Pratimus pasirink vieną kartą, o svorius įrašyk kaskart.',
  'This week': 'Ši savaitė',
  'Last week': 'Praėjusi savaitė',
  'Week before': 'Ankstesnė savaitė',
  'Week after': 'Kita savaitė',
  'Back to this week': 'Grįžti į šią savaitę',
  '{0}, trained': '{0}, sportuota',
  '{0}, no workout': '{0}, be treniruotės',
  'Weekly check-in': 'Savaitės matavimai',
  'Last logged {0}. Time to measure again.':
      'Paskutinį kartą įrašyta {0}. Laikas vėl pasimatuoti.',
  'Next one on {0}': 'Kitas kartas: {0}',
  'Not logged': 'Neįrašyta',
  'Save check-in': 'Išsaugoti matavimus',

  // Workouts
  'No workouts yet. Create one with the exercises you do together, like a push day.':
      'Treniruočių dar nėra. Sukurk pirmą iš pratimų, kuriuos darai kartu, '
          'pavyzdžiui, stūmimo dieną.',
  'New workout': 'Nauja treniruotė',
  'Edit workout': 'Keisti treniruotę',
  'Delete workout': 'Ištrinti treniruotę',
  'Name this workout': 'Pavadink treniruotę',
  'You already have a workout called {0}': 'Treniruotė „{0}“ jau yra',
  'Add at least one exercise': 'Pridėk bent vieną pratimą',
  'The weights you logged stay in your progress.':
      'Įrašyti svoriai liks pažangoje.',
  'Add exercise': 'Pridėti pratimą',
  'Drag to reorder': 'Tempk, kad pakeistum tvarką',
  'Search or name a new exercise': 'Ieškok arba įrašyk naują pratimą',
  'Create “{0}” as': 'Sukurti „{0}“. Pasirink įrangą:',
  'Barbell': 'Štanga',
  'Dumbbell': 'Hanteliai',
  'Machine': 'Treniruoklis',
  'Bodyweight': 'Kūno svoris',

  // Logging a workout
  'When did you do this workout?': 'Kada darei šią treniruotę?',
  'Log at least one set first': 'Pirmiausia įrašyk bent vieną seriją',
  'Discard this workout?': 'Atmesti šią treniruotę?',
  'The sets you logged will be lost.': 'Įrašytos serijos dings.',
  'Discard': 'Atmesti',
  'Keep going': 'Tęsti',
  'Close workout': 'Uždaryti treniruotę',
  'Finish': 'Baigti',
  'Finish workout': 'Baigti treniruotę',
  'Add set': 'Pridėti seriją',
  'Swap': 'Keisti',
  'Set {0}': 'Serija {0}',
  'Instead of {0}': 'Vietoj: {0}',
  'Tap an exercise to fix its sets, or swap it for what you did instead. Only this day changes.':
      'Paspausk pratimą, kad pataisytum serijas, arba pakeisk jį tuo, ką darei vietoj jo. Keičiasi tik ši diena.',
  'Remove set {0}': 'Pašalinti seriją {0}',
  'Log set {0}': 'Įrašyti seriją {0}',
  'Go to set {0}': 'Eiti į seriją {0}',
  'Next: {0}': 'Toliau: {0}',
  'Logged': 'Įrašyta',
  'Last time {0}': 'Praeitą kartą {0}',
  'First time logged': 'Įrašyta pirmą kartą',
  '{0} kg since last time': '{0} kg nuo praeito karto',
  '{0} rep since last time': '{0} pakart. nuo praeito karto',
  '{0} reps since last time': '{0} pakart. nuo praeito karto',
  'Same as last time': 'Tiek pat, kiek praeitą kartą',
  '{0} logged': 'Įrašyta: {0}',
  '{0} across {1}': '{0}, {1}',
  '{0} across {1} on {2}': '{0}, {1} ({2})',

  // Food
  'Breakfast': 'Pusryčiai',
  'Lunch': 'Pietūs',
  'Dinner': 'Vakarienė',
  'Snacks': 'Užkandžiai',
  'Add to breakfast': 'Pridėti prie pusryčių',
  'Add to lunch': 'Pridėti prie pietų',
  'Add to dinner': 'Pridėti prie vakarienės',
  'Add to snacks': 'Pridėti prie užkandžių',
  'Plan for breakfast': 'Suplanuoti pusryčiams',
  'Plan for lunch': 'Suplanuoti pietums',
  'Plan for dinner': 'Suplanuoti vakarienei',
  'Plan for snacks': 'Suplanuoti užkandžiams',
  'Eaten': 'Suvalgyta',
  'Meal plan': 'Planas',
  'My meals': 'Patiekalai',
  'Foods': 'Produktai',
  'Day before': 'Ankstesnė diena',
  'Day after': 'Kita diena',
  'Copy to the next day': 'Kopijuoti į kitą dieną',
  'kcal planned': 'kcal suplanuota',
  'kcal over': 'kcal per daug',
  'kcal left': 'kcal liko',
  'Your target is {0} kcal': 'Tavo tikslas – {0} kcal',
  '{0} of {1} kcal eaten': 'Suvalgyta {0} iš {1} kcal',
  '{0} of {1} g protein': '{0} iš {1} g baltymų',
  '{0}, {1} g protein': '{0}, {1} g baltymų',
  '{0} kcal, {1} g protein': '{0} kcal, {1} g baltymų',
  '{0} g protein, {1}': '{0} g baltymų, {1}',
  '{0} kcal and {1} g protein per serving':
      '{0} kcal ir {1} g baltymų porcijoje',
  '{0} kcal and {1} g protein per 100 g':
      '100 g – {0} kcal ir {1} g baltymų',
  'Planned: {0}': 'Suplanuota: {0}',
  'Log as eaten': 'Suvalgiau',
  'Nothing logged': 'Nieko neįrašyta',
  'Nothing planned': 'Nieko nesuplanuota',
  'Save amount': 'Išsaugoti kiekį',
  'Search or name a new food': 'Ieškok arba įrašyk naują produktą',
  'Create “{0}”': 'Sukurti „{0}“',
  'Copy these from the label, per 100 g.':
      'Nurašyk nuo etiketės, kiek yra 100 g produkto.',
  'Create food': 'Sukurti produktą',

  // Meals
  'Put together something you eat often, then add it in one go.':
      'Susidėk tai, ką valgai dažnai, ir pridėk vienu paspaudimu.',
  'New meal': 'Naujas patiekalas',
  'Edit meal': 'Keisti patiekalą',
  'Delete meal': 'Ištrinti patiekalą',
  'Name this meal': 'Pavadink patiekalą',
  'You already have {0} in your foods': '„{0}“ jau yra tavo sąraše',
  'Add item': 'Pridėti produktą',
  'Add at least one item': 'Pridėk bent vieną produktą',
  'Add to meal': 'Pridėti į patiekalą',
  'Days where you logged or planned it stay as they are.':
      'Dienos, kuriose jį įrašei ar suplanavai, nepasikeis.',
  'How many servings does it make?': 'Kiek porcijų išeina?',
  'One serving': 'Viena porcija',

  // Shopping
  'Shopping list': 'Pirkinių sąrašas',
  'Copy list': 'Kopijuoti',
  'List copied': 'Sąrašas nukopijuotas',
  'Allow clipboard access, then copy again':
      'Leisk naudoti iškarpinę ir kopijuok dar kartą',
  'Plan some meals and what you need for them shows up here.':
      'Suplanuok, ką valgysi, ir čia matysi, ko reikia.',
  'Everything you’ve planned for today.': 'Viskas, ką suplanavai šiandienai.',
  'Everything you’ve planned up to {0}.': 'Viskas, ką suplanavai iki {0}',
  'Match this list to products on Barbora and see what it all costs.':
      'Surask šias prekes „Barboroje“ ir pamatyk, kiek viskas kainuos.',
  'Find prices on Barbora': 'Rasti kainas „Barboroje“',
  'Prices aren’t built yet.': 'Kainos dar nesukurtos.',

  // Calories
  'Daily calories': 'Dienos kalorijos',
  'You burn roughly {0} kcal a day. For your goal, start at {1} kcal and adjust it if your weight isn’t moving the way you want.':
      'Per dieną sudegini maždaug {0} kcal. Pagal tavo tikslą pradėk nuo '
          '{1} kcal ir pakoreguok, jei svoris kinta ne taip, kaip nori.',
  'Save daily calories': 'Išsaugoti kalorijas',

  // Progress
  'Lifts': 'Pratimai',
  'Body': 'Kūnas',
  'Log weight and waist': 'Įrašyti svorį ir liemenį',
  'Finish a workout and each exercise shows up here with its history.':
      'Baik treniruotę ir čia matysi kiekvieno pratimo istoriją.',
  'Logged once': 'Įrašyta kartą',
  'No change since {0}': 'Nepakito nuo {0}',
  '{0} {1} since {2}': '{0} {1} nuo {2}',
  'Heaviest set': 'Sunkiausia serija',
  'Most reps in a set': 'Daugiausia pakartojimų serijoje',
  'Every session': 'Visos treniruotės',
  'Same': 'Tiek pat',
  'The chart starts with your second entry.':
      'Grafikas atsiras po antro įrašo.',

  // Profile
  'Goal': 'Tikslas',
  'Activity': 'Aktyvumas',
  'Sex': 'Lytis',
  'Estimated from your profile': 'Apskaičiuota pagal tavo profilį',
  'Set by you': 'Tavo nustatyta',
  'Settings': 'Nustatymai',
  'Language': 'Kalba',
  'Your data': 'Tavo duomenys',
  'Export data': 'Eksportuoti duomenis',
  'Copy everything as JSON or CSV': 'Kopijuok viską JSON arba CSV formatu',
  'Copy {0}': 'Kopijuoti {0}',
  '{0} copied. Paste it anywhere.': '{0} nukopijuota. Įklijuok, kur reikia.',
  'The clipboard is blocked here. Allow clipboard access and copy again.':
      'Iškarpinė čia užblokuota. Leisk ją naudoti ir kopijuok dar kartą.',
  'Best for assistants and other apps.':
      'Tinka asistentams ir kitoms programėlėms.',
  'Best for Excel and Google Sheets.':
      'Tinka „Excel“ ir „Google“ skaičiuoklėms.',
  'Clear sample data': 'Išvalyti pavyzdinius duomenis',
  'Guest: your data stays on this device':
      'Svečias: duomenys lieka šiame įrenginyje',
  'Create account':
      'Sukurti paskyrą',
  'Create account or sign in':
      'Sukurti paskyrą arba prisijungti',
  'I already have an account':
      'Jau turiu paskyrą',
  'Account created':
      'Paskyra sukurta',
  'Log out':
      'Atsijungti',
  'Log out?':
      'Atsijungti?',
  'Log out anyway':
      'Vis tiek atsijungti',
  'Your data stays in your account and is removed from the app on this device.':
      'Duomenys liks tavo paskyroje, o iš programėlės šiame įrenginyje bus pašalinti.',
  'Not everything is saved':
      'Ne viskas išsaugota',
  'Some changes made here haven’t reached your account yet. If you log out now they are lost.':
      'Kai kurie čia padaryti pakeitimai dar nepasiekė paskyros. Atsijungus dabar jie dings.',
  'Accounts work in the web version for now.':
      'Paskyros kol kas veikia tik interneto versijoje.',
  'You’re using the app as a guest. Your data is saved only on this device.':
      'Naudojiesi programėle kaip svečias. Duomenys saugomi tik šiame įrenginyje.',
  'With an account it’s saved online too, and follows you to other devices.':
      'Su paskyra jie saugomi ir internete, tad bus prieinami kituose įrenginiuose.',
  'Your data is saved to your account and follows you to other devices.':
      'Duomenys saugomi tavo paskyroje ir bus prieinami kituose įrenginiuose.',
  'What’s on this device moves into your account.':
      'Tai, kas yra šiame įrenginyje, bus perkelta į paskyrą.',
  'You’ll see your account’s data. Anything here as a guest stays for when you log out. An empty account takes it over.':
      'Matysi paskyros duomenis. Tai, kas čia įrašyta svečio, liks iki atsijungsi. Tuščia paskyra juos perims.',
  'You were signed out. Sign in again.':
      'Buvai atjungtas. Prisijunk iš naujo.',
  'Unlink from your partner first, or create an account instead to keep the link.':
      'Pirma atsiek partnerį arba sukurk paskyrą, kad susiejimas liktų.',
  'Create an account so you don’t lose this link.':
      'Sukurk paskyrą, kad neprarastum susiejimo.',
  'Linking needs an account, so the link isn’t lost when you change devices.':
      'Susiejimui reikia paskyros, kad jis nedingtų pakeitus įrenginį.',
  'This removes your profile, workouts, weight, food log, meals, meal plan and shopping list from your account and every device signed in to it. You can’t undo it.':
      'Iš paskyros ir visų prie jos prijungtų įrenginių bus ištrintas profilis, treniruotės, svoris, maisto žurnalas, patiekalai, mitybos planas ir pirkinių sąrašas. Atšaukti negalėsi.',
  'Clear my data': 'Išvalyti mano duomenis',
  'Clear your data?': 'Išvalyti tavo duomenis?',
  'Clearing…': 'Valoma…',
  'This removes your profile, workouts, weight, food log, meals, meal plan and shopping list from this phone. You can’t undo it.':
      'Iš šio telefono bus ištrintas profilis, treniruotės, svoris, maisto '
          'žurnalas, patiekalai, mitybos planas ir pirkinių sąrašas. Atšaukti '
          'negalėsi.',
  'You’ll be unlinked from your partner and your amounts leave the shared plan. Shared meals stay with your partner.':
      'Būsi atsietas nuo partnerio, o tavo porcijos dings iš bendro plano. '
          'Bendri patiekalai liks partneriui.',
  'Your email login is kept.': 'El. pašto prisijungimas liks.',
  'Nothing was cleared.': 'Niekas neištrinta.',
  'Clear sample data?': 'Išvalyti pavyzdinius duomenis?',
  'Start with an empty log': 'Pradėk nuo tuščio žurnalo',
  'This removes every workout, meal and all history, including anything you added. Your profile and latest check-in stay.':
      'Bus ištrintos visos treniruotės, patiekalai ir istorija, taip pat ir '
          'tai, ką pridėjai. Profilis ir paskutiniai matavimai liks.',

  // Assistant
  'Assistant access': 'Asistento prieiga',
  'Let Claude or ChatGPT work with your log':
      'Leisk „Claude“ ar „ChatGPT“ dirbti su tavo įrašais',
  'Connect an assistant over MCP and ask it things like “why has my bench stalled?”':
      'Prijunk asistentą per MCP ir klausk, pavyzdžiui, „kodėl nebekyla '
          'spaudimo svoris?“',
  'It can read': 'Gali skaityti',
  'It can change': 'Gali keisti',
  'Workouts and lifts': 'Treniruotės ir pratimai',
  'Every set, with weight and reps':
      'Kiekviena serija su svoriu ir pakartojimais',
  'Your profile, weight and waist': 'Profilis, svoris ir liemuo',
  'What you ate and your meal plan': 'Ką valgei ir ką planuoji',
  'Create and edit workouts for you': 'Kurti ir keisti tavo treniruotes',
  'Connect an assistant': 'Prijungti asistentą',
  'Connecting isn’t built yet. Until then, export your data and paste it into a chat.':
      'Prijungimas dar nesukurtas. Kol kas eksportuok duomenis ir įklijuok '
          'juos į pokalbį.',

  // Built-in workouts, exercises and foods
  'Push day': 'Stūmimo diena',
  'Pull day': 'Traukimo diena',
  'Leg day': 'Kojų diena',
  'Bench press': 'Štangos spaudimas gulint',
  'Overhead press': 'Štangos spaudimas stovint',
  'Incline dumbbell press': 'Hantelių spaudimas kampu',
  'Triceps pushdown': 'Tricepso spaudimas žemyn',
  'Deadlift': 'Mirties trauka',
  'Barbell row': 'Štangos trauka pasilenkus',
  'Pull-up': 'Prisitraukimai',
  'Biceps curl': 'Bicepso lenkimas',
  'Back squat': 'Pritūpimai su štanga',
  'Romanian deadlift': 'Rumuniška trauka',
  'Leg press': 'Kojų spaudimas',
  'Calf raise': 'Stiebimasis ant pirštų',
  'Front squat': 'Pritūpimai su štanga priekyje',
  'Hip thrust': 'Dubens kėlimas su štanga',
  'Lateral raise': 'Hantelių kėlimas į šonus',
  'Lunge': 'Įtūpstai',
  'Lat pulldown': 'Viršutinio skriemulio trauka',
  'Seated cable row': 'Horizontali trauka sėdint',
  'Leg curl': 'Kojų lenkimas',
  'Dip': 'Atsispaudimai ant lygiagrečių',
  'Push-up': 'Atsispaudimai',
  'Mac and cheese with chicken': 'Makaronai su sūriu ir vištiena',
  'Oats': 'Avižiniai dribsniai',
  'Banana': 'Bananai',
  'Greek yogurt': 'Graikiškas jogurtas',
  'Eggs': 'Kiaušiniai',
  'Rye bread': 'Ruginė duona',
  'Cheese': 'Sūris',
  'Chicken breast (raw)': 'Vištienos krūtinėlė (žalia)',
  'Rice (dry)': 'Ryžiai (sausi)',
  'Buckwheat (dry)': 'Grikiai (sausi)',
  'Pasta (dry)': 'Makaronai (sausi)',
  'Lean minced beef (raw)': 'Liesas jautienos faršas (žalias)',
  'Salmon (raw)': 'Lašiša (žalia)',
  'Potatoes (raw)': 'Bulvės (žalios)',
  'Broccoli': 'Brokoliai',
  'Olive oil': 'Alyvuogių aliejus',
  'Curd (9% fat)': 'Varškė (9 % riebumo)',
  'Apple': 'Obuoliai',
  'Almonds': 'Migdolai',
  'Milk (2.5% fat)': 'Pienas (2,5 % riebumo)',
  'Kefir (2.5% fat)': 'Kefyras (2,5 % riebumo)',
  'Tuna in water': 'Tunas savo sultyse',
  'Tomatoes': 'Pomidorai',
  'Cucumber': 'Agurkai',
  'Whey protein': 'Išrūgų baltymai',
  'Dark chocolate': 'Juodasis šokoladas',
};

// ---------------------------------------------------------------------------
// Formatting
// ---------------------------------------------------------------------------

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];
const _weekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', //
  'Sunday',
];

// Month names as used in a date, then on their own.
const _monthsLt = [
  'sausio', 'vasario', 'kovo', 'balandžio', 'gegužės', 'birželio', //
  'liepos', 'rugpjūčio', 'rugsėjo', 'spalio', 'lapkričio', 'gruodžio',
];
const _monthNamesLt = [
  'sausis', 'vasaris', 'kovas', 'balandis', 'gegužė', 'birželis', //
  'liepa', 'rugpjūtis', 'rugsėjis', 'spalis', 'lapkritis', 'gruodis',
];
const _shortMonthsLt = [
  'saus.', 'vas.', 'kov.', 'bal.', 'geg.', 'birž.', //
  'liep.', 'rugp.', 'rugs.', 'spal.', 'lapkr.', 'gruod.',
];
const _weekdaysLt = [
  'pirmadienis', 'antradienis', 'trečiadienis', 'ketvirtadienis', //
  'penktadienis', 'šeštadienis', 'sekmadienis',
];
const _shortWeekdaysLt = ['Pr', 'An', 'Tr', 'Kt', 'Pn', 'Št', 'Sk'];

bool get _inLt => app.lang == Lang.lt;

double round1(double v) => (v * 10).round() / 10;

String fmt(double v) {
  final s = v.toStringAsFixed(2);
  final short = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return _inLt ? short.replaceFirst('.', ',') : short;
}

String signed(double v) => v > 0 ? '+${fmt(v)}' : '−${fmt(v.abs())}';

String shortDate(DateTime d) => _inLt
    ? '${_shortMonthsLt[d.month - 1]} ${d.day}'
    : '${d.day} ${_months[d.month - 1].substring(0, 3)}';

String longDate(DateTime d) => _inLt
    ? '${_monthsLt[d.month - 1]} ${d.day} d., ${_weekdaysLt[d.weekday - 1]}'
    : '${_weekdays[d.weekday - 1]}, ${d.day} ${_months[d.month - 1]}';

String shortWeekday(DateTime d) => _inLt
    ? _shortWeekdaysLt[d.weekday - 1]
    : _weekdays[d.weekday - 1].substring(0, 3);

String isoDate(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

int daysBetween(DateTime a, DateTime b) => DateTime.utc(b.year, b.month, b.day)
    .difference(DateTime.utc(a.year, a.month, a.day))
    .inDays;

String ago(DateTime d) => switch (daysBetween(d, DateTime.now())) {
      0 => _inLt ? 'šiandien' : 'today',
      1 => _inLt ? 'vakar' : 'yesterday',
      final n => _inLt
          ? 'prieš $n ${_ltForm(n, 'dieną', 'dienas', 'dienų')}'
          : '$n days ago',
    };

DateTime dayOnly(DateTime d) => DateTime(d.year, d.month, d.day);

String dayName(DateTime d) => switch (daysBetween(DateTime.now(), d)) {
      0 => 'Today',
      1 => 'Tomorrow',
      -1 => 'Yesterday',
      _ => capital(longDate(d)),
    };

/// 2150.4 becomes 2,150, or 2 150 in Lithuanian.
String whole(double v) => v.round().toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]}${_inLt ? '\u00A0' : ','}');

String amount(double grams) => grams >= 1000
    ? '${fmt(grams / 1000)} kg'
    : '${grams.round()} g';

String servingsText(double n) => '${fmt(n)} ${noun(n, 'serving')}';

String plural(int n, String word) => '$n ${noun(n.toDouble(), word)}';

/// The word alone, in the form that goes with [n]: serving or servings.
String noun(double n, String word) {
  if (_inLt) {
    final (one, few, many) = _ltNouns[word]!;
    return _ltForm(round2(n), one, few, many);
  }
  return fmt(n) == '1' ? word : '${word}s';
}

double round2(double v) => (v * 100).round() / 100;

/// Accepts both 72.5 and 72,5.
double? parseNumber(String s) => double.tryParse(s.trim().replaceAll(',', '.'));

String setText(SetEntry s, Gear gear) => gear == Gear.bodyweight && s.weight == 0
    ? t('{0} reps', [s.reps])
    : '${fmt(s.weight)} kg × ${s.reps}';

/// What an exercise is charted by: reps when no weight was ever added.
({List<Point> points, String unit}) seriesFor(String name) {
  final h = app.historyOf(name);
  final byReps = h.every((e) => e.$2.top.weight == 0);
  return (
    points: [
      for (final (s, e) in h)
        Point(s.date, byReps ? e.top.reps.toDouble() : e.top.weight),
    ],
    unit: byReps ? 'reps' : 'kg',
  );
}

// ---------------------------------------------------------------------------
// App shell
// ---------------------------------------------------------------------------

final _theme = buildTheme();

class WorkoutApp extends StatelessWidget {
  const WorkoutApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Workout',
      debugShowCheckedModeBanner: false,
      theme: _theme,
      scaffoldMessengerKey: _messenger,
      locale: Locale(watch(context).lang.name),
      supportedLocales: [for (final l in Lang.values) Locale(l.name)],
      localizationsDelegates: const [
        _LtMaterialDelegate(),
        _LtCupertinoDelegate(),
      ],
      // Keeps phone proportions in a wide preview pane.
      builder: (context, child) => ColoredBox(
        color: C.line,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: ClipRect(child: child),
          ),
        ),
      ),
      home: Builder(
        builder: (context) =>
            watch(context).ready ? const Shell() : const SetupScreen(),
      ),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int tab = 0;

  @override
  Widget build(BuildContext context) {
    watch(context);
    return Scaffold(
      body: switch (tab) {
        0 => const TodayScreen(),
        1 => const WorkoutsScreen(),
        2 => const FoodScreen(),
        3 => const ProgressScreen(),
        _ => const ProfileScreen(),
      },
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: [
          for (final (icon, label) in const [
            (Icons.today, 'Today'),
            (Icons.fitness_center, 'Workouts'),
            (Icons.restaurant, 'Food'),
            (Icons.show_chart, 'Progress'),
            (Icons.person_outline, 'Profile'),
          ])
            NavigationDestination(icon: Icon(icon), label: t(label)),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared pieces
// ---------------------------------------------------------------------------

const _gutter = EdgeInsets.symmetric(horizontal: 20);

void push(BuildContext context, Widget screen) => Navigator.of(context)
    .push(MaterialPageRoute<void>(builder: (_) => screen));

void toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Tr(text), backgroundColor: C.ink));

Future<void> showSheet(BuildContext context, Widget child) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: child,
      ),
    );

Future<bool> confirm(BuildContext context,
    {required String title,
    required String text,
    required String action,
    required String cancel}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: C.chalk,
      title: Tr(title, style: display(26)),
      content: Tr(text, style: _body),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Tr(cancel)),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          style: TextButton.styleFrom(foregroundColor: C.plateRed),
          child: Tr(action),
        ),
      ],
    ),
  );
  return ok ?? false;
}

class PageTitle extends StatelessWidget {
  const PageTitle(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
        child: Row(children: [
          const SizedBox(height: 48),
          Expanded(
            child: Semantics(
                header: true, child: Tr(text, style: display(36))),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 28, 12, 8),
        child: Row(children: [
          Expanded(
            child: Semantics(
                header: true, child: Tr(text, style: display(24))),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

/// A full-width row. Rows sit on the page and are split by a hairline.
class LineRow extends StatelessWidget {
  const LineRow({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Container(
          margin: _gutter,
          padding: const EdgeInsets.symmetric(vertical: 14),
          constraints: const BoxConstraints(minHeight: 56),
          decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: C.line))),
          child: Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Tr(title, style: _bodyBold),
                  if (subtitle != null) Tr(subtitle!, style: _small),
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
          ]),
        ),
      );
}

class NumberField extends StatelessWidget {
  const NumberField({
    super.key,
    required this.label,
    required this.unit,
    required this.controller,
    required this.min,
    required this.max,
    this.optional = false,
    this.autofocus = false,
    this.whose = 'your',
  });
  final String whose;
  final String label;
  final String unit;
  final TextEditingController controller;
  final double min;
  final double max;
  final bool optional;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: controller,
        autofocus: autofocus,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        style: display(24),
        decoration: InputDecoration(
          labelText: t(label),
          helperText: optional ? t('Optional') : null,
          suffixText: t(unit),
          suffixStyle: display(18, color: C.muted),
        ),
        validator: (text) {
          if (text == null || text.trim().isEmpty) {
            return optional ? null : t('Enter $whose ${label.toLowerCase()}');
          }
          final v = parseNumber(text);
          if (v == null || v < min || v > max) {
            return t('Use {0} to {1}', [fmt(min), fmt(max)]);
          }
          return null;
        },
      );
}

/// A short list where one option is picked.
class OptionPicker<T> extends StatelessWidget {
  const OptionPicker({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    required this.label,
    this.detail,
  });
  final List<T> options;
  final T? value;
  final ValueChanged<T> onChanged;
  final String Function(T) label;
  final String Function(T)? detail;

  @override
  Widget build(BuildContext context) => Column(children: [
        for (final o in options)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(
              selected: o == value,
              button: true,
              child: Material(
                color: o == value ? C.ink : C.white,
                borderRadius: BorderRadius.circular(8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onChanged(o),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    child: Row(children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Tr(label(o),
                                style: _bodyBold.copyWith(
                                    color: o == value ? C.white : C.ink)),
                            if (detail != null)
                              Tr(detail!(o),
                                  style: _small.copyWith(
                                      color:
                                          o == value ? C.steel : C.muted)),
                          ],
                        ),
                      ),
                      if (o == value)
                        const Icon(Icons.check, color: C.white, size: 20),
                    ]),
                  ),
                ),
              ),
            ),
          ),
      ]);
}

/// Switches between two views of the same thing.
class Segments extends StatelessWidget {
  const Segments({
    super.key,
    required this.labels,
    required this.selected,
    required this.onChanged,
  });
  final List<String> labels;
  final int? selected; // null until something is picked
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => SegmentedButton<int>(
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          minimumSize: const Size(64, 46),
          backgroundColor: C.white,
          foregroundColor: C.ink,
          selectedBackgroundColor: C.ink,
          selectedForegroundColor: C.white,
          side: const BorderSide(color: C.ink),
          textStyle: _bodyBold,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        segments: [
          for (final (i, l) in labels.indexed)
            ButtonSegment(value: i, label: Tr(l)),
        ],
        emptySelectionAllowed: selected == null,
        selected: {if (selected != null) selected!},
        onSelectionChanged: (s) => onChanged(s.first),
      );
}

/// Minus, a value you can tap to type, plus.
class BigStepper extends StatelessWidget {
  const BigStepper({
    super.key,
    required this.label,
    required this.value,
    required this.unit,
    required this.step,
    required this.max,
    required this.onChanged,
    this.min = 0,
  });
  final String label;
  final double value;
  final String unit;
  final double step;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  void _set(double v) => onChanged(v.clamp(min, max).toDouble());

  Future<void> _type(BuildContext context) async {
    final controller = TextEditingController(text: fmt(value));
    controller.selection =
        TextSelection(baseOffset: 0, extentOffset: controller.text.length);
    final form = GlobalKey<FormState>();
    void save() {
      if (!form.currentState!.validate()) return;
      final v = parseNumber(controller.text)!;
      Navigator.pop(context);
      _set(unit == 'kg' || step < 1 ? v : v.roundToDouble());
    }

    await showSheet(
      context,
      Form(
        key: form,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          NumberField(
            label: label,
            unit: unit,
            controller: controller,
            min: min,
            max: max,
            autofocus: true,
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
                onPressed: save, child: Tr('Set ${label.toLowerCase()}')),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget button(IconData icon, String tip, double delta) => IconButton.filled(
          tooltip: tip,
          onPressed: () => _set(value + delta),
          icon: Icon(icon, size: 28),
          style: IconButton.styleFrom(
            fixedSize: const Size(64, 64),
            backgroundColor: C.white,
            foregroundColor: C.ink,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        );
    return Row(children: [
      button(Icons.remove, t('Less ${label.toLowerCase()}'), -step),
      Expanded(
        child: InkWell(
          onTap: () => _type(context),
          borderRadius: BorderRadius.circular(8),
          child: Semantics(
            label: t('{0}, tap to type', [label]),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Tr(fmt(value), style: display(60)),
                const SizedBox(width: 6),
                Tr(unit, style: display(22, color: C.muted)),
              ],
            ),
          ),
        ),
      ),
      button(Icons.add, t('More ${label.toLowerCase()}'), step),
    ]);
  }
}

// ---------------------------------------------------------------------------
// The barbell: shows what to load on each side
// ---------------------------------------------------------------------------

const _barWeight = 20.0;

class Plate {
  const Plate(this.kg, this.color, this.text, this.width, this.height);
  final double kg;
  final Color color;
  final Color text;
  final double width;
  final double height; // share of the full plate diameter
}

const _plates = [
  Plate(25, C.plateRed, C.white, 32, 1),
  Plate(20, C.blue, C.white, 28, 1),
  Plate(15, C.plateYellow, C.ink, 25, 1),
  Plate(10, C.plateGreen, C.white, 22, 1),
  Plate(5, C.white, C.ink, 19, .62),
  Plate(2.5, C.ink, C.white, 17, .5),
  Plate(1.25, C.plateGrey, C.white, 16, .42),
];

({List<Plate> plates, double left}) loadFor(double total) {
  var side = math.max(0.0, (total - _barWeight) / 2);
  final out = <Plate>[];
  for (final p in _plates) {
    while (side >= p.kg - 0.001) {
      out.add(p);
      side -= p.kg;
    }
  }
  return (plates: out, left: side < 0.01 ? 0 : side);
}

String loadText(double total) {
  if (total < _barWeight) {
    return t('Lighter than the empty 20 kg bar');
  }
  final load = loadFor(total);
  if (load.plates.isEmpty && load.left == 0) return t('Just the 20 kg bar');
  final names = load.plates.map((p) => fmt(p.kg)).join(' + ');
  if (load.left > 0) {
    final left = fmt(load.left);
    return names.isEmpty
        ? t('{0} kg a side doesn’t fit standard plates', [left])
        : t('{0} kg each side, {1} kg a side doesn’t fit standard plates',
            [names, left]);
  }
  return t('{0} kg each side', [names]);
}

class Barbell extends StatelessWidget {
  const Barbell(this.total, {super.key, this.size = 136});
  final double total;
  final double size;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final plates = loadFor(total).plates;
    // The same information is always written out next to the drawing.
    return ExcludeSemantics(
      child: SizedBox(
        height: size,
        child: Row(children: [
          // Shaft, running in from the edge of the screen.
          Container(width: 44, height: 9, color: C.bar),
          // Collar.
          Container(
            width: 11,
            height: 30,
            decoration: BoxDecoration(
                color: C.muted, borderRadius: BorderRadius.circular(2)),
          ),
          for (final (i, p) in plates.indexed)
            TweenAnimationBuilder<double>(
              key: ValueKey('$i-${p.kg}'),
              tween: Tween(begin: still ? 0 : 1, end: 0),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              builder: (_, t, child) => Transform.translate(
                offset: Offset(t * 60, 0),
                child: Opacity(opacity: 1 - t, child: child),
              ),
              child: _PlateView(p, size),
            ),
          // Sleeve.
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 110),
                height: 17,
                decoration: const BoxDecoration(
                  color: C.bar,
                  borderRadius:
                      BorderRadius.horizontal(right: Radius.circular(3)),
                ),
              ),
            ),
          ),
          const SizedBox(width: 20),
        ]),
      ),
    );
  }
}

class _PlateView extends StatelessWidget {
  const _PlateView(this.plate, this.size);
  final Plate plate;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: plate.width,
        height: size * plate.height,
        margin: const EdgeInsets.only(right: 1.5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: plate.color, borderRadius: BorderRadius.circular(4)),
        child: RotatedBox(
          quarterTurns: 3,
          child: Tr(
            fmt(plate.kg),
            textScaler: TextScaler.noScaling,
            style: display(plate.kg >= 10 ? 20 : 14, color: plate.text),
          ),
        ),
      );
}

// ---------------------------------------------------------------------------
// Set-up
// ---------------------------------------------------------------------------

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final form = GlobalKey<FormState>();
  final goalKey = GlobalKey();
  final bodyKey = GlobalKey();
  final activityKey = GlobalKey();
  final name = TextEditingController();
  final age = TextEditingController();
  final height = TextEditingController();
  final weight = TextEditingController();
  final waist = TextEditingController();
  Goal? goal;
  Sex? sex;
  Activity? activity;
  bool tried = false;

  @override
  void dispose() {
    name.dispose();
    age.dispose();
    height.dispose();
    weight.dispose();
    waist.dispose();
    super.dispose();
  }

  void start() {
    final ok = form.currentState!.validate();
    setState(() => tried = true);
    final problem = goal == null
        ? goalKey
        : sex == null || !ok
            ? bodyKey
            : activity == null
                ? activityKey
                : null;
    if (problem != null) {
      Scrollable.ensureVisible(problem.currentContext!,
          duration: const Duration(milliseconds: 250));
      return;
    }
    app.setUp(
      name: name.text.trim(),
      goal: goal!,
      sex: sex!,
      age: parseNumber(age.text)!.floor(),
      activity: activity!,
      height: parseNumber(height.text)!,
      weight: parseNumber(weight.text)!,
      waist: parseNumber(waist.text),
    );
  }

  /// Always the same kind of widget, even when there is nothing to say.
  /// Otherwise Flutter rebuilds the fields around it and their errors vanish.
  Widget _missing(Object? value, String text) {
    final show = tried && value == null;
    return Padding(
      padding: EdgeInsets.only(top: show ? 4 : 0),
      child: show
          ? Tr(text, style: _small.copyWith(color: C.plateRed))
          : const SizedBox.shrink(),
    );
  }

  Widget _pair(Widget a, Widget b) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: a),
          const SizedBox(width: 12),
          Expanded(child: b),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    return Scaffold(
      body: SafeArea(
        child: Form(
          key: form,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (loadFailed) ...[
                  Tr(
                      'Your saved data couldn’t be opened, so you’re starting fresh. A copy of it is kept on this phone.',
                      style: _body.copyWith(color: C.plateRed)),
                  const SizedBox(height: 24),
                ],
                Tr('What are you training for?',
                    key: goalKey, style: display(36)),
                const SizedBox(height: 16),
                OptionPicker(
                  options: Goal.values,
                  label: (g) => g.label,
                  value: goal,
                  onChanged: (g) => setState(() => goal = g),
                ),
                _missing(goal, 'Pick a goal'),
                const SizedBox(height: 20),
                Tr('About you', key: bodyKey, style: display(24)),
                const SizedBox(height: 4),
                const Tr('Used to work out your daily calories.',
                    style: _small),
                const SizedBox(height: 12),
                NameField(controller: name),
                const SizedBox(height: 12),
                Segments(
                  labels: [for (final x in Sex.values) x.label],
                  selected: sex?.index,
                  onChanged: (i) => setState(() => sex = Sex.values[i]),
                ),
                _missing(sex, 'Pick one'),
                const SizedBox(height: 12),
                _pair(
                  NumberField(
                      label: 'Age',
                      unit: 'years',
                      controller: age,
                      min: 18,
                      max: 100),
                  NumberField(
                      label: 'Height',
                      unit: 'cm',
                      controller: height,
                      min: 100,
                      max: 250),
                ),
                const SizedBox(height: 12),
                _pair(
                  NumberField(
                      label: 'Weight',
                      unit: 'kg',
                      controller: weight,
                      min: 30,
                      max: 300),
                  NumberField(
                      label: 'Waist',
                      unit: 'cm',
                      controller: waist,
                      min: 40,
                      max: 200,
                      optional: true),
                ),
                const SizedBox(height: 28),
                Tr('How active are you?',
                    key: activityKey, style: display(24)),
                const SizedBox(height: 12),
                OptionPicker(
                  options: Activity.values,
                  label: (a) => a.label,
                  detail: (a) => a.detail,
                  value: activity,
                  onChanged: (a) => setState(() => activity = a),
                ),
                _missing(activity, 'Pick how active you are'),
                const SizedBox(height: 20),
                FilledButton(
                    onPressed: start, child: const Tr('Start tracking')),
                if (kIsWeb && app.account == null)
                  TextButton(
                    onPressed: () =>
                        showAccountSheet(context, create: false),
                    child: const Tr('I already have an account'),
                  ),
                if (app.account != null) ...[
                  const SizedBox(height: 12),
                  Tr(t('Signed in as {0}', [app.email!]),
                      textAlign: TextAlign.center, style: _small),
                  TextButton(
                    onPressed: () => confirmLogOut(context),
                    child: const Tr('Log out'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Today
// ---------------------------------------------------------------------------

class TodayScreen extends StatelessWidget {
  const TodayScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final next = app.next;
    return ListView(padding: EdgeInsets.zero, children: [
      if (next == null) const _NoWorkoutHero() else _NextHero(next),
      const _WeekStrip(),
      const _FoodToday(),
      SectionTitle('Weekly check-in',
          trailing: TextButton(
              onPressed: () => showSheet(context, const CheckInSheet()),
              child: const Tr('Log'))),
      const _CheckInStatus(),
      const SizedBox(height: 32),
    ]);
  }
}

class _NextHero extends StatelessWidget {
  const _NextHero(this.workout);
  final Workout workout;

  @override
  Widget build(BuildContext context) {
    final last = app.lastDone(workout);
    // Lead with the first barbell lift that has a known weight.
    LoggedExercise? lead;
    for (final item in workout.items) {
      if (item.exercise.gear != Gear.barbell) continue;
      lead = app.lastLog(item.exercise.name);
      if (lead != null) break;
    }
    return Container(
      color: C.steel,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tr(capital(longDate(DateTime.now())),
                      style: _body.copyWith(color: C.muted)),
                  const SizedBox(height: 4),
                  Tr(workout.name, style: display(52)),
                  Tr(
                      app.isOpen(workout)
                          ? t('Started {0}, not finished yet',
                              [ago(app.draft!.date)])
                          : last == null
                              ? 'Not done yet'
                              : t('Last done {0}', [ago(last)]),
                      style: _body.copyWith(color: C.muted)),
                ],
              ),
            ),
            if (lead != null) ...[
              const SizedBox(height: 20),
              Barbell(lead.top.weight),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Tr(
                    t('{0}, {1} kg: {2}', [
                      lead.exercise.name,
                      fmt(lead.top.weight),
                      loadText(lead.top.weight),
                    ]),
                    style: _body),
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
              child: FilledButton(
                onPressed: () => push(context, SessionScreen(workout)),
                child: Tr(app.isOpen(workout)
                    ? 'Continue workout'
                    : 'Start workout'),
              ),
            ),
            if (app.workouts.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: OutlinedButton(
                  onPressed: () =>
                      showSheet(context, WorkoutChooser(current: workout)),
                  child: const Tr('Choose another workout'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class WorkoutChooser extends StatelessWidget {
  const WorkoutChooser({super.key, required this.current});
  final Workout current;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tr('Choose a workout', style: display(28)),
            const SizedBox(height: 16),
            for (final w in app.workouts)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Semantics(
                  selected: w == current,
                  child: ListTile(
                    tileColor: w == current ? C.ink : C.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8)),
                    title: Tr(w.name,
                        style: _bodyBold.copyWith(
                            color: w == current ? C.white : C.ink)),
                    subtitle: Tr(
                        app.lastDone(w) == null
                            ? 'Not done yet'
                            : t('Last done {0}', [ago(app.lastDone(w)!)]),
                        style: _small.copyWith(
                            color: w == current ? C.steel : C.muted)),
                    trailing: w == current
                        ? const Icon(Icons.check, color: C.white, size: 20)
                        : null,
                    onTap: () {
                      app.change(() => app.picked = w);
                      Navigator.pop(context);
                    },
                  ),
                ),
              ),
          ],
        ),
      );
}

class _NoWorkoutHero extends StatelessWidget {
  const _NoWorkoutHero();

  @override
  Widget build(BuildContext context) => Container(
        color: C.steel,
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tr(capital(longDate(DateTime.now())),
                        style: _body.copyWith(color: C.muted)),
                    const SizedBox(height: 4),
                    Tr('Build your first workout', style: display(44)),
                    const SizedBox(height: 4),
                    const Tr(
                        'Pick the exercises once, then log your weights each time.',
                        style: _body),
                  ],
                ),
              ),
              const Barbell(_barWeight, size: 60),
              Padding(
                padding: const EdgeInsets.all(20),
                child: FilledButton(
                  onPressed: () => push(context, const WorkoutEditor()),
                  child: const Tr('New workout'),
                ),
              ),
            ],
          ),
        ),
      );
}

/// The days you trained, one week at a time.
class _WeekStrip extends StatefulWidget {
  const _WeekStrip();
  @override
  State<_WeekStrip> createState() => _WeekStripState();
}

class _WeekStripState extends State<_WeekStrip> {
  int back = 0; // weeks before the current one

  static DateTime _monday(DateTime d) =>
      DateTime(d.year, d.month, d.day - d.weekday + 1);

  String _title(DateTime monday, DateTime now) {
    if (back == 0) return 'This week';
    if (back == 1) return 'Last week';
    final sunday = DateTime(monday.year, monday.month, monday.day + 6);
    if (_inLt) {
      final to = monday.month == sunday.month
          ? '${sunday.day}'
          : ' ${shortDate(sunday)}';
      final gap = monday.month == sunday.month ? '–' : ' –';
      final year = sunday.year == now.year ? '' : '${sunday.year} m. ';
      return capital('$year${shortDate(monday)}$gap$to');
    }
    final from = monday.month == sunday.month
        ? '${monday.day}–'
        : '${shortDate(monday)} – ';
    final year = sunday.year == now.year ? '' : ' ${sunday.year}';
    return '$from${shortDate(sunday)}$year';
  }

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final now = DateTime.now();
    final thisMonday = _monday(now);
    final monday = DateTime(
        thisMonday.year, thisMonday.month, thisMonday.day - back * 7);
    // Nothing to see before the first workout you logged.
    final canGoBack =
        app.sessions.isNotEmpty && app.sessions.first.date.isBefore(monday);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 8, 4),
        child: Row(children: [
          Expanded(
            child: Semantics(
              header: true,
              liveRegion: true,
              child: Tr(_title(monday, now), style: display(24)),
            ),
          ),
          IconButton(
            tooltip: t('Week before'),
            onPressed: canGoBack ? () => setState(() => back++) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          IconButton(
            tooltip: t('Week after'),
            onPressed: back > 0 ? () => setState(() => back--) : null,
            icon: const Icon(Icons.chevron_right),
          ),
          IconButton(
            tooltip: t('Back to this week'),
            onPressed: back > 0 ? () => setState(() => back = 0) : null,
            icon: const Icon(Icons.keyboard_double_arrow_right),
          ),
        ]),
      ),
      Padding(
        padding: _gutter,
        child: Row(children: [
          for (var i = 0; i < 7; i++)
            Expanded(
              child: _WeekDay(
                day: DateTime(monday.year, monday.month, monday.day + i),
                editable: back == 0,
              ),
            ),
        ]),
      ),
    ]);
  }
}

class _WeekDay extends StatelessWidget {
  const _WeekDay({required this.day, required this.editable});
  final DateTime day;
  final bool editable;

  @override
  Widget build(BuildContext context) {
    final trained =
        watch(context).sessions.any((s) => daysBetween(s.date, day) == 0);
    final today = daysBetween(day, DateTime.now()) == 0;
    final open =
        editable && trained ? () => push(context, DayScreen(day)) : null;
    return Semantics(
      label: t(trained ? '{0}, trained' : '{0}, no workout', [longDate(day)]),
      button: open != null,
      onTap: open,
      excludeSemantics: true,
      child: InkWell(
        onTap: open,
        borderRadius: BorderRadius.circular(12),
        child: Column(children: [
        Container(
          width: 38,
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: trained ? C.blue : null,
            border: Border.all(
              color: trained
                  ? C.blue
                  : today
                      ? C.ink
                      : C.line,
              width: today ? 2 : 1,
            ),
          ),
          child: trained
              ? const Icon(Icons.check, color: C.white, size: 20)
              : Tr('${day.day}', style: display(18)),
        ),
        const SizedBox(height: 6),
        Tr(shortWeekday(day),
            style: today ? _bodyBold.copyWith(fontSize: 14) : _small),
      ]),
      ),
    );
  }
}

/// What was done on a day of this week, open to corrections: an exercise
/// swapped for another on the spot, or a weight noted down wrong.
class DayScreen extends StatelessWidget {
  const DayScreen(this.day, {super.key});
  final DateTime day;

  static void _edit(BuildContext context, Session session,
          LoggedExercise old, Exercise exercise) =>
      showSheet(context, LoggedSheet(session, old, exercise));

  static Future<void> _swap(
      BuildContext context, Session session, LoggedExercise old) async {
    final picked = await showModalBottomSheet<Exercise>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ExercisePicker(
          exclude: {for (final e in session.exercises) e.exercise.name}),
    );
    if (picked == null || !context.mounted) return;
    _edit(context, session, old, picked);
  }

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    return Scaffold(
      appBar: AppBar(title: Tr(capital(longDate(day)))),
      body: ListView(children: [
        for (final session in app.sessionsOn(day)) ...[
          SectionTitle(session.workoutName),
          for (final e in session.exercises)
            LineRow(
              title: e.exercise.name,
              subtitle: e.sets
                  .map((s) => setText(s, e.exercise.gear))
                  .join(', '),
              trailing: TextButton.icon(
                onPressed: () => _swap(context, session, e),
                icon: const Icon(Icons.swap_horiz, size: 20),
                label: const Tr('Swap'),
              ),
              onTap: () => _edit(context, session, e, e.exercise),
            ),
        ],
        Padding(
          padding: const EdgeInsets.all(20),
          child: Tr(
              'Tap an exercise to fix its sets, or swap it for what you did instead. Only this day changes.',
              style: _body.copyWith(color: C.muted)),
        ),
      ]),
    );
  }
}

/// The sets of one finished exercise. Nothing changes until it is saved.
class LoggedSheet extends StatefulWidget {
  const LoggedSheet(this.session, this.old, this.exercise, {super.key});
  final Session session;
  final LoggedExercise old;

  /// The same as [old]'s, unless it is being swapped.
  final Exercise exercise;

  @override
  State<LoggedSheet> createState() => _LoggedSheetState();
}

class _LoggedSheetState extends State<LoggedSheet> {
  final form = GlobalKey<FormState>();
  late final List<(TextEditingController, TextEditingController)> sets = _start();

  bool get swapping => widget.exercise.name != widget.old.exercise.name;

  static (TextEditingController, TextEditingController) _fields(
          double weight, int reps) =>
      (
        TextEditingController(text: fmt(weight)),
        TextEditingController(text: '$reps'),
      );

  /// A swapped-in exercise starts from the weights last lifted with it.
  List<(TextEditingController, TextEditingController)> _start() {
    final last = swapping
        ? app.lastLog(widget.exercise.name, before: widget.session.date)?.sets
        : null;
    final blank = widget.exercise.gear == Gear.barbell ? _barWeight : 0.0;
    return [
      for (final (i, s) in widget.old.sets.indexed)
        _fields(
            !swapping
                ? s.weight
                : last == null
                    ? blank
                    : last[math.min(i, last.length - 1)].weight,
            s.reps),
    ];
  }

  @override
  void dispose() {
    for (final (weight, reps) in sets) {
      weight.dispose();
      reps.dispose();
    }
    super.dispose();
  }

  void save() {
    if (!form.currentState!.validate()) return;
    app.replaceLogged(
      widget.session.date,
      widget.session.workoutName,
      widget.old.exercise.name,
      LoggedExercise(widget.exercise, [
        for (final (weight, reps) in sets)
          SetEntry(parseNumber(weight.text)!, parseNumber(reps.text)!.round(),
              done: true),
      ]),
    );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Tr(widget.exercise.name, style: display(28)),
              if (swapping)
                Tr(t('Instead of {0}', [widget.old.exercise.name]),
                    style: _body.copyWith(color: C.muted)),
              for (final (i, (weight, reps)) in sets.indexed) ...[
                const SizedBox(height: 14),
                Tr(t('Set {0}', [i + 1]), style: _bodyBold),
                const SizedBox(height: 6),
                Row(
                    key: ObjectKey(weight),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: NumberField(
                            label: widget.exercise.gear == Gear.bodyweight
                                ? 'Added weight'
                                : 'Weight',
                            unit: 'kg',
                            controller: weight,
                            min: 0,
                            max: 400),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: NumberField(
                            label: 'Reps',
                            unit: 'reps',
                            controller: reps,
                            min: 1,
                            max: 100),
                      ),
                    ]),
              ],
              Row(children: [
                TextButton(
                  onPressed: () => setState(() => sets.add((
                        TextEditingController(text: sets.last.$1.text),
                        TextEditingController(text: sets.last.$2.text),
                      ))),
                  child: const Tr('Add set'),
                ),
                const Spacer(),
                if (sets.length > 1)
                  TextButton(
                    onPressed: () => setState(sets.removeLast),
                    style: TextButton.styleFrom(foregroundColor: C.muted),
                    child: Tr(t('Remove set {0}', [sets.length])),
                  ),
              ]),
              const SizedBox(height: 8),
              FilledButton(onPressed: save, child: const Tr('Save')),
            ],
          ),
        ),
      );
}

class _CheckInStatus extends StatelessWidget {
  const _CheckInStatus();

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final last = app.body.last;
    final waist = app.latestWaist;
    final due = DateTime(last.date.year, last.date.month, last.date.day + 7);
    final overdue = daysBetween(due, DateTime.now()) >= 0;
    return Padding(
      padding: _gutter,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: _Reading('Weight', last.weight, 'kg')),
          Expanded(child: _Reading('Waist', waist, 'cm')),
        ]),
        const SizedBox(height: 8),
        Tr(
            overdue
                ? t('Last logged {0}. Time to measure again.',
                    [ago(last.date)])
                : t('Next one on {0}', [longDate(due)]),
            style: _small),
      ]),
    );
  }
}

class _Reading extends StatelessWidget {
  const _Reading(this.label, this.value, this.unit);
  final String label;
  final double? value;
  final String unit;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tr(label, style: _small),
          if (value == null)
            Tr('Not logged', style: display(24, color: C.muted))
          else
            Text.rich(TextSpan(
              text: fmt(value!),
              style: display(34),
              children: [
                TextSpan(text: ' ${t(unit)}', style: display(18, color: C.muted)),
              ],
            )),
        ],
      );
}

class CheckInSheet extends StatefulWidget {
  const CheckInSheet({super.key});
  @override
  State<CheckInSheet> createState() => _CheckInSheetState();
}

class _CheckInSheetState extends State<CheckInSheet> {
  final form = GlobalKey<FormState>();
  late final weight = TextEditingController(text: fmt(app.body.last.weight));
  late final waist = TextEditingController(
      text: app.latestWaist == null ? '' : fmt(app.latestWaist!));

  @override
  void dispose() {
    weight.dispose();
    waist.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tr('Weekly check-in', style: display(28)),
            const SizedBox(height: 16),
            NumberField(
                label: 'Weight',
                unit: 'kg',
                controller: weight,
                min: 30,
                max: 300),
            const SizedBox(height: 12),
            NumberField(
                label: 'Waist',
                unit: 'cm',
                controller: waist,
                min: 40,
                max: 200,
                optional: true),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                app.logBody(
                    parseNumber(weight.text)!, parseNumber(waist.text));
                Navigator.pop(context);
              },
              child: const Tr('Save check-in'),
            ),
          ],
        ),
      );
}

// ---------------------------------------------------------------------------
// Workouts
// ---------------------------------------------------------------------------

class WorkoutsScreen extends StatelessWidget {
  const WorkoutsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    return SafeArea(
      child: ListView(children: [
        const PageTitle('Workouts'),
        if (app.workouts.isEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Tr(
                'No workouts yet. Create one with the exercises you do together, like a push day.',
                style: _body),
          ),
        for (final w in app.workouts)
          InkWell(
            onTap: () => push(context, WorkoutEditor(workout: w)),
            child: Container(
              margin: _gutter,
              padding: const EdgeInsets.symmetric(vertical: 16),
              decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: C.line))),
              child: Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Tr(w.name, style: display(26)),
                      const SizedBox(height: 4),
                      Tr(w.items.map((i) => t(i.exercise.name)).join(', '),
                          style: _body),
                      const SizedBox(height: 2),
                      Tr(
                          app.lastDone(w) == null
                              ? 'Not done yet'
                              : t('Last done {0}', [ago(app.lastDone(w)!)]),
                          style: _small),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                OutlinedButton(
                  onPressed: () => push(context, SessionScreen(w)),
                  child: Tr(app.isOpen(w) ? 'Continue' : 'Start'),
                ),
              ]),
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(20),
          child: FilledButton(
            onPressed: () => push(context, const WorkoutEditor()),
            child: const Tr('New workout'),
          ),
        ),
      ]),
    );
  }
}

class WorkoutEditor extends StatefulWidget {
  const WorkoutEditor({super.key, this.workout});
  final Workout? workout;
  @override
  State<WorkoutEditor> createState() => _WorkoutEditorState();
}

class _WorkoutEditorState extends State<WorkoutEditor> {
  late final name = TextEditingController(text: t(widget.workout?.name ?? ''));
  late final items = [
    for (final i in widget.workout?.items ?? <PlanItem>[]) i.copy(),
  ];
  String? nameError;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void save() {
    final n = typedName(name, widget.workout?.name);
    final taken =
        app.workouts.any((w) => w != widget.workout && isNamed(w.name, n));
    if (n.isEmpty || taken) {
      setState(() => nameError = n.isEmpty
          ? t('Name this workout')
          : t('You already have a workout called {0}', [n]));
      return;
    }
    if (items.isEmpty) {
      toast(context, 'Add at least one exercise');
      return;
    }
    app.change(() {
      final w = widget.workout;
      if (w == null) {
        app.workouts.add(Workout(n, items));
      } else {
        app.renameWorkout(w, n);
        w.items = items;
      }
    });
    Navigator.pop(context);
  }

  Future<void> add() async {
    final picked = await showModalBottomSheet<Exercise>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ExercisePicker(
          exclude: items.map((i) => i.exercise.name).toSet()),
    );
    if (picked != null) setState(() => items.add(PlanItem(picked)));
  }

  Future<void> delete() async {
    final ok = await confirm(
      context,
      title: t('Delete {0}?', [widget.workout!.name]),
      text: 'The weights you logged stay in your progress.',
      action: 'Delete workout',
      cancel: 'Keep it',
    );
    if (!ok || !mounted) return;
    app.removeWorkout(widget.workout!);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Tr(widget.workout == null ? 'New workout' : 'Edit workout'),
        actions: [
          TextButton(onPressed: save, child: const Tr('Save')),
          const SizedBox(width: 8),
        ],
      ),
      body: ReorderableListView(
        buildDefaultDragHandles: false,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: TextField(
            controller: name,
            style: display(24),
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) {
              if (nameError != null) setState(() => nameError = null);
            },
            decoration:
                InputDecoration(labelText: t('Name'), errorText: nameError),
          ),
        ),
        footer: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton(
                  onPressed: add, child: const Tr('Add exercise')),
              if (widget.workout != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: delete,
                  style: TextButton.styleFrom(foregroundColor: C.plateRed),
                  child: const Tr('Delete workout'),
                ),
              ],
            ],
          ),
        ),
        onReorder: (from, to) => setState(() {
          final item = items.removeAt(from);
          items.insert(to > from ? to - 1 : to, item);
        }),
        children: [
          for (final (i, item) in items.indexed)
            _PlanRow(
              key: ObjectKey(item),
              index: i,
              item: item,
              onChanged: () => setState(() {}),
              onRemove: () => setState(() => items.removeAt(i)),
            ),
        ],
      ),
    );
  }
}

class _PlanRow extends StatelessWidget {
  const _PlanRow({
    super.key,
    required this.index,
    required this.item,
    required this.onChanged,
    required this.onRemove,
  });
  final int index;
  final PlanItem item;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Container(
        margin: _gutter,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: C.line))),
        child: Column(children: [
          Row(children: [
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 12, 12, 12),
                child: Icon(Icons.drag_handle,
                    color: C.muted, semanticLabel: t('Drag to reorder')),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tr(item.exercise.name, style: _bodyBold),
                  Tr(item.exercise.gear.label, style: _small),
                ],
              ),
            ),
            IconButton(
              tooltip: t('Remove {0}', [item.exercise.name]),
              onPressed: onRemove,
              icon: const Icon(Icons.close, color: C.muted),
            ),
          ]),
          Row(children: [
            Expanded(
              child: _SmallStepper(
                value: item.sets,
                unit: 'set',
                max: 10,
                onChanged: (v) {
                  item.sets = v;
                  onChanged();
                },
              ),
            ),
            Expanded(
              child: _SmallStepper(
                value: item.reps,
                unit: 'rep',
                max: 50,
                onChanged: (v) {
                  item.reps = v;
                  onChanged();
                },
              ),
            ),
          ]),
        ]),
      );
}

class _SmallStepper extends StatelessWidget {
  const _SmallStepper({
    required this.value,
    required this.unit,
    required this.max,
    required this.onChanged,
  });
  final int value;
  final String unit;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            tooltip: t('Fewer ${unit}s'),
            onPressed: value > 1 ? () => onChanged(value - 1) : null,
            icon: const Icon(Icons.remove),
          ),
          Flexible(
              child: Tr(plural(value, unit),
                  style: display(20), textAlign: TextAlign.center)),
          IconButton(
            tooltip: t('More ${unit}s'),
            onPressed: value < max ? () => onChanged(value + 1) : null,
            icon: const Icon(Icons.add),
          ),
        ],
      );
}

class ExercisePicker extends StatefulWidget {
  const ExercisePicker({super.key, required this.exclude});
  final Set<String> exclude;
  @override
  State<ExercisePicker> createState() => _ExercisePickerState();
}

class _ExercisePickerState extends State<ExercisePicker> {
  String query = '';

  void create(Gear gear) {
    final e = Exercise(query.trim(), gear);
    app.change(() => app.library.add(e));
    Navigator.pop(context, e);
  }

  @override
  Widget build(BuildContext context) {
    final q = query.trim();
    final found = app.library
        .where((e) =>
            !widget.exclude.contains(e.name) && nameHas(e.name, q))
        .toList()
      ..sort((a, b) => byName(a.name, b.name));
    final canCreate =
        q.isNotEmpty && !app.library.any((e) => isNamed(e.name, q));
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .85,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: TextField(
              onChanged: (v) => setState(() => query = v),
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                  labelText: t('Search or name a new exercise'),
                  prefixIcon: const Icon(Icons.search)),
            ),
          ),
          Expanded(
            child: ListView(children: [
              for (final e in found)
                LineRow(
                  title: e.name,
                  subtitle: e.gear.label,
                  onTap: () => Navigator.pop(context, e),
                ),
              if (canCreate)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Tr(t('Create “{0}” as', [q]), style: _bodyBold),
                      const SizedBox(height: 10),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final g in Gear.values)
                          OutlinedButton(
                              onPressed: () => create(g),
                              child: Tr(g.label)),
                      ]),
                    ],
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Logging a workout
// ---------------------------------------------------------------------------

class SessionScreen extends StatefulWidget {
  const SessionScreen(this.workout, {super.key});
  final Workout workout;
  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen> {
  /// Carries on where an unfinished workout was left.
  late final Session? resumed =
      app.isOpen(widget.workout) ? app.draft : null;
  late final List<LoggedExercise> log = resumed?.exercises ??
      [
        for (final item in widget.workout.items)
          LoggedExercise(item.exercise, _prefill(item)),
      ];
  int current = 0;
  int selected = 0;

  /// The day being logged. Null means today.
  DateTime? day;
  DateTime get date => day ?? DateTime.now();

  Session get session => Session(date, widget.workout.name, log);

  @override
  void initState() {
    super.initState();
    if (resumed == null) return;
    if (daysBetween(resumed!.date, DateTime.now()) != 0) day = resumed!.date;
    final i = log.indexWhere((e) => e.sets.any((s) => !s.done));
    current = i < 0 ? 0 : i;
    selected = _firstOpen(log[current]);
  }

  /// Every change here is saved too, once a set is logged.
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    if (anyDone) {
      app.keepDraft(session);
    } else if (app.isOpen(widget.workout)) {
      app.keepDraft(null);
    }
  }

  Future<void> pickDay() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(now.year - 1, now.month, now.day),
      lastDate: now,
      helpText: t('When did you do this workout?'),
    );
    if (d == null || !mounted) return;
    setState(() => day = daysBetween(d, now) == 0
        ? null
        : DateTime(d.year, d.month, d.day, 12));
  }

  /// Starts each set from what was lifted last time.
  static List<SetEntry> _prefill(PlanItem item) {
    final last = app.lastLog(item.exercise.name)?.sets;
    final blank = item.exercise.gear == Gear.barbell ? _barWeight : 0.0;
    return [
      for (var i = 0; i < item.sets; i++)
        SetEntry(
          last == null ? blank : last[math.min(i, last.length - 1)].weight,
          item.reps,
        ),
    ];
  }

  LoggedExercise get ex => log[current];
  SetEntry get set => ex.sets[selected];
  bool get anyDone => session.anyDone;
  bool get exerciseDone => ex.sets.every((s) => s.done);

  int _firstOpen(LoggedExercise e) {
    final i = e.sets.indexWhere((s) => !s.done);
    return i < 0 ? e.sets.length - 1 : i;
  }

  void open(int i) => setState(() {
        current = i;
        selected = _firstOpen(log[i]);
      });

  void logSet() => setState(() {
        set.done = true;
        selected = _firstOpen(ex);
      });

  /// The next exercise that still has open sets, if any.
  int? get nextOpen {
    for (var k = 1; k < log.length; k++) {
      final i = (current + k) % log.length;
      if (log[i].sets.any((s) => !s.done)) return i;
    }
    return null;
  }

  void finish() {
    if (!anyDone) {
      toast(context, 'Log at least one set first');
      return;
    }
    final done = session.finished;
    final before = {
      for (final e in done.exercises)
        e.exercise.name: app.lastLog(e.exercise.name, before: date)?.top,
    };
    app.addSession(done);
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
        builder: (_) => SummaryScreen(done, before)));
  }

  Future<void> close() async {
    if (anyDone) {
      final ok = await confirm(
        context,
        title: 'Discard this workout?',
        text: 'The sets you logged will be lost.',
        action: 'Discard',
        cancel: 'Keep going',
      );
      if (!ok || !mounted) return;
      app.keepDraft(null);
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final gear = ex.exercise.gear;
    final last = app.lastLog(ex.exercise.name, before: date);
    final next = nextOpen;
    return PopScope(
      canPop: !anyDone,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) close();
      },
      child: Scaffold(
        backgroundColor: C.steel,
        appBar: AppBar(
          backgroundColor: C.steel,
          leading: IconButton(
              tooltip: t('Close workout'),
              onPressed: close,
              icon: const Icon(Icons.close)),
          // Two lines, because the day and Finish leave little room.
          title: Text(t(widget.workout.name),
              style: display(22), softWrap: true, maxLines: 2),
          actions: [
            TextButton.icon(
              onPressed: pickDay,
              icon: const Icon(Icons.calendar_today, size: 18),
              label: Tr(day == null ? 'Today' : capital(shortDate(day!))),
            ),
            TextButton(onPressed: finish, child: const Tr('Finish')),
            const SizedBox(width: 8),
          ],
        ),
        body: ListView(padding: const EdgeInsets.only(bottom: 16), children: [
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final (i, e) in log.indexed)
                  _ExerciseTab(
                    name: e.exercise.name,
                    done: e.sets.every((s) => s.done),
                    selected: i == current,
                    onTap: () => open(i),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (gear == Gear.barbell) ...[
            Barbell(set.weight),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
              child: Tr(loadText(set.weight), style: _body),
            ),
            const SizedBox(height: 12),
          ],
          Padding(
            padding: _gutter,
            child: Column(children: [
              BigStepper(
                label: gear == Gear.bodyweight ? 'Added weight' : 'Weight',
                value: set.weight,
                unit: 'kg',
                step: gear.step,
                max: 400,
                onChanged: (v) => setState(() {
                  // Carry the new weight to the sets still to come.
                  final old = set.weight;
                  for (var i = selected; i < ex.sets.length; i++) {
                    final s = ex.sets[i];
                    if (i == selected || (!s.done && s.weight == old)) {
                      s.weight = v;
                    }
                  }
                }),
              ),
              const SizedBox(height: 8),
              BigStepper(
                label: 'Reps',
                value: set.reps.toDouble(),
                unit: 'reps',
                step: 1,
                min: 1,
                max: 100,
                onChanged: (v) => setState(() => set.reps = v.round()),
              ),
            ]),
          ),
          const SizedBox(height: 20),
          Material(
            color: C.chalk,
            child: Column(children: [
              for (final (i, s) in ex.sets.indexed)
                _SetRow(
                  number: i + 1,
                  entry: s,
                  gear: gear,
                  last: last != null && i < last.sets.length
                      ? last.sets[i]
                      : null,
                  selected: i == selected,
                  onTap: () => setState(() => selected = i),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(children: [
                  TextButton(
                    onPressed: () => setState(() {
                      final l = ex.sets.last;
                      ex.sets.add(SetEntry(l.weight, l.reps));
                      selected = ex.sets.length - 1;
                    }),
                    child: const Tr('Add set'),
                  ),
                  const Spacer(),
                  if (ex.sets.length > 1)
                    TextButton(
                      onPressed: () => setState(() {
                        ex.sets.removeAt(selected);
                        selected = _firstOpen(ex);
                      }),
                      style: TextButton.styleFrom(foregroundColor: C.muted),
                      child: Tr(t('Remove set {0}', [selected + 1])),
                    ),
                ]),
              ),
            ]),
          ),
        ]),
        bottomNavigationBar: Container(
          color: C.white,
          child: SafeArea(
            minimum: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            child: FilledButton(
              onPressed: !exerciseDone
                  ? (set.done
                      ? () => setState(() => selected = _firstOpen(ex))
                      : logSet)
                  : next != null
                      ? () => open(next)
                      : finish,
              child: Tr(!exerciseDone
                  ? (set.done
                      ? t('Go to set {0}', [_firstOpen(ex) + 1])
                      : t('Log set {0}', [selected + 1]))
                  : next != null
                      ? t('Next: {0}', [log[next].exercise.name])
                      : 'Finish workout'),
            ),
          ),
        ),
      ),
    );
  }
}

class _ExerciseTab extends StatelessWidget {
  const _ExerciseTab({
    required this.name,
    required this.done,
    required this.selected,
    required this.onTap,
  });
  final String name;
  final bool done;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          onTap: onTap,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                    width: 3, color: selected ? C.ink : Colors.transparent),
              ),
            ),
            child: Row(children: [
              if (done) ...[
                Icon(Icons.check,
                    size: 18, color: C.blue, semanticLabel: t('Done')),
                const SizedBox(width: 4),
              ],
              Tr(name,
                  style: display(20, color: selected ? C.ink : C.muted)),
            ]),
          ),
        ),
      );
}

class _SetRow extends StatelessWidget {
  const _SetRow({
    required this.number,
    required this.entry,
    required this.gear,
    required this.last,
    required this.selected,
    required this.onTap,
  });
  final int number;
  final SetEntry entry;
  final Gear gear;
  final SetEntry? last;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        child: InkWell(
          onTap: onTap,
          child: Container(
            color: selected ? C.white : null,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Row(children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: entry.done ? C.blue : null,
                  border: Border.all(
                      color: entry.done
                          ? C.blue
                          : selected
                              ? C.ink
                              : C.line,
                      width: selected ? 2 : 1),
                ),
                child: entry.done
                    ? Icon(Icons.check,
                        size: 18, color: C.white, semanticLabel: t('Logged'))
                    : Tr('$number', style: display(16)),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Tr(setText(entry, gear),
                    style: display(22,
                        color: entry.done || selected ? C.ink : C.muted)),
              ),
              if (last != null)
                Tr(t('Last time {0}', [setText(last!, gear)]), style: _small),
            ]),
          ),
        ),
      );
}

class SummaryScreen extends StatelessWidget {
  const SummaryScreen(this.session, this.before, {super.key});
  final Session session;
  final Map<String, SetEntry?> before;

  String _compare(LoggedExercise e) {
    final b = before[e.exercise.name];
    if (b == null) return 'First time logged';
    final kg = e.top.weight - b.weight;
    if (kg != 0) return t('{0} kg since last time', [signed(kg)]);
    final reps = e.top.reps - b.reps;
    if (reps != 0) {
      return t(
          reps.abs() == 1
              ? '{0} rep since last time'
              : '{0} reps since last time',
          [signed(reps.toDouble())]);
    }
    return 'Same as last time';
  }

  @override
  Widget build(BuildContext context) {
    final sets = session.exercises.fold(0, (n, e) => n + e.sets.length);
    return Scaffold(
      body: SafeArea(
        child: ListView(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 40, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tr(t('{0} logged', [session.workoutName]), style: display(44)),
                const SizedBox(height: 4),
                Tr(
                    t(
                        daysBetween(session.date, DateTime.now()) == 0
                            ? '{0} across {1}'
                            : '{0} across {1} on {2}',
                        [
                          plural(sets, 'set'),
                          plural(session.exercises.length, 'exercise'),
                          longDate(session.date),
                        ]),
                    style: _body.copyWith(color: C.muted)),
              ],
            ),
          ),
          for (final e in session.exercises)
            LineRow(
              title: e.exercise.name,
              subtitle: _compare(e),
              trailing: Tr(setText(e.top, e.exercise.gear),
                  style: display(22)),
            ),
        ]),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        child: FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Tr('Done')),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Food
// ---------------------------------------------------------------------------

/// Where a new entry goes: the food log or the meal plan.
enum FoodList { eaten, plan }

Future<void> addFood(
    BuildContext context, FoodList list, DateTime day, Meal meal) async {
  final food = await showModalBottomSheet<Food>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const FoodPicker(),
  );
  if (food == null || !context.mounted) return;
  await addAmount(context, list, day, meal, food);
}

Future<void> addAmount(BuildContext context, FoodList list, DateTime day,
        Meal meal, Food food) =>
    showSheet(
    context,
    AmountSheet(
      food: food,
      grams: app.usualAmount(food),
      shared: list == FoodList.plan && app.hasPartner,
      // With a partner, planned food starts out as for both of you.
      partnerGrams: list == FoodList.plan && app.hasPartner
          ? app.usualAmount(food)
          : 0,
      action: list == FoodList.eaten
          ? t('Add to ${meal.label.toLowerCase()}')
          : t('Plan for ${meal.label.toLowerCase()}'),
      onSave: (g, theirs) => app.change(() =>
          (list == FoodList.eaten ? app.eaten : app.plan).add(FoodEntry(
              day, meal, food, g,
              partnerGrams: theirs, by: app.uid))),
    ),
  );

class FoodScreen extends StatefulWidget {
  const FoodScreen({super.key});
  @override
  State<FoodScreen> createState() => _FoodScreenState();
}

class _FoodScreenState extends State<FoodScreen> {
  int view = 0; // eaten, meal plan, my meals
  DateTime day = dayOnly(DateTime.now());

  bool get planning => view == 1;
  FoodList get list => planning ? FoodList.plan : FoodList.eaten;

  void move(int days) =>
      setState(() => day = DateTime(day.year, day.month, day.day + days));

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final today = dayOnly(DateTime.now());
    final entries = app.foodOn(planning ? app.plan : app.eaten, day);
    final tomorrow = DateTime(day.year, day.month, day.day + 1);
    return ListView(padding: EdgeInsets.zero, children: [
      Container(
        color: C.steel,
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageTitle('Food',
                  trailing: planning
                      ? TextButton(
                          onPressed: () =>
                              push(context, const ShoppingScreen()),
                          child: const Tr('Shopping list'))
                      : null),
              Padding(
                padding: _gutter,
                child: Segments(
                  labels: const ['Eaten', 'Meal plan', 'My meals'],
                  selected: view,
                  onChanged: (i) => setState(() {
                    view = i;
                    // You can plan ahead, but not eat ahead.
                    if (!planning && day.isAfter(today)) day = today;
                  }),
                ),
              ),
              if (view == 2)
                const SizedBox(height: 20)
              else ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(children: [
                  IconButton(
                    tooltip: t('Day before'),
                    onPressed: () => move(-1),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Expanded(
                    child: Tr(dayName(day),
                        textAlign: TextAlign.center, style: _bodyBold),
                  ),
                  IconButton(
                    tooltip: t('Day after'),
                    onPressed: planning || day.isBefore(today)
                        ? () => move(1)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ]),
              ),
              _DayTotals(entries: entries, planning: planning),
              ],
            ],
          ),
        ),
      ),
      if (view == 2)
        const _MyMeals()
      else
        for (final meal in Meal.values)
          _MealSection(meal: meal, day: day, list: list, entries: [
            for (final e in entries)
              if (e.meal == meal) e,
          ]),
      if (planning &&
          entries.isNotEmpty &&
          app.foodOn(app.plan, tomorrow).isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
          child: OutlinedButton(
            onPressed: () {
              app.change(() => app.plan.addAll([
                    for (final e in entries)
                      FoodEntry(tomorrow, e.meal, e.food, e.grams,
                          partnerGrams: e.partnerGrams, by: app.uid),
                  ]));
              move(1);
            },
            child: const Tr('Copy to the next day'),
          ),
        ),
      const SizedBox(height: 32),
    ]);
  }
}

class _DayTotals extends StatelessWidget {
  const _DayTotals({required this.entries, required this.planning});
  final List<FoodEntry> entries;
  final bool planning;

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final kcal = sumKcal(entries);
    final protein = sumProtein(entries);
    final left = app.kcalTarget - kcal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Tr(whole(planning ? kcal : left.abs()), style: display(60)),
            const SizedBox(width: 8),
            Tr(
                planning
                    ? 'kcal planned'
                    : left < 0
                        ? 'kcal over'
                        : 'kcal left',
                style: display(22, color: C.muted)),
          ],
        ),
        const SizedBox(height: 8),
        BudgetBar(parts: [
          for (final m in Meal.values)
            sumKcal(entries.where((e) => e.meal == m)),
        ], target: app.kcalTarget),
        const SizedBox(height: 6),
        Tr(
            planning
                ? t('Your target is {0} kcal', [whole(app.kcalTarget)])
                : t('{0} of {1} kcal eaten', [whole(kcal), whole(app.kcalTarget)]),
            style: _small),
        const SizedBox(height: 14),
        BudgetBar(parts: [protein], target: app.proteinTarget, height: 6),
        const SizedBox(height: 6),
        Tr(
            t('{0} of {1} g protein',
                [whole(protein), whole(app.proteinTarget)]),
            style: _small),
      ]),
    );
  }
}

/// One bar for the day, split where one meal ends and the next begins.
/// Past the target, a mark shows where the target was.
class BudgetBar extends StatelessWidget {
  const BudgetBar({
    super.key,
    required this.parts,
    required this.target,
    this.height = 16,
  });
  final List<double> parts;
  final double target;
  final double height;

  @override
  Widget build(BuildContext context) {
    final total = parts.fold(0.0, (a, b) => a + b);
    final scale = math.max(total, target);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 250);
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (_, box) => ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: Container(
            height: height,
            color: C.white,
            child: Stack(children: [
              Row(children: [
                for (final p in parts)
                  AnimatedContainer(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    width: p / scale * box.maxWidth,
                    decoration: BoxDecoration(
                      color: C.blue,
                      border: Border(
                        right: BorderSide(
                            color: C.white, width: p > 0 ? 2 : 0,
                            style: p > 0
                                ? BorderStyle.solid
                                : BorderStyle.none),
                      ),
                    ),
                  ),
              ]),
              if (total > target)
                Positioned(
                  left: target / scale * box.maxWidth - 1.5,
                  top: 0,
                  bottom: 0,
                  child: Container(width: 3, color: C.ink),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _MealSection extends StatelessWidget {
  const _MealSection({
    required this.meal,
    required this.day,
    required this.list,
    required this.entries,
  });
  final Meal meal;
  final DateTime day;
  final FoodList list;
  final List<FoodEntry> entries;

  /// Your amount, then in a shared plan who it is for and who added it.
  String _describe(FoodEntry e) {
    final mine = t('{0}, {1} g protein',
        [e.food.amountText(e.grams), whole(e.protein)]);
    if (list == FoodList.eaten || app.household == null) return mine;
    final theirs = e.food.amountText(e.partnerGrams);
    return [
      if (e.grams > 0) mine,
      if (e.grams <= 0)
        t('Only {0}: {1}', [app.partnerName, theirs])
      else if (e.partnerGrams > 0)
        t('You both, {0}: {1}', [app.partnerName, theirs])
      else if (app.hasPartner)
        t('Only you'),
      t('Added by {0}', [app.nameOf(e.by)]),
    ].join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final eating = list == FoodList.eaten;
    final planned = [
      if (eating && entries.isEmpty)
        for (final e in app.foodOn(app.plan, day))
          if (e.meal == meal && e.grams > 0) e,
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 8, 0),
        child: Row(children: [
          Semantics(
              header: true, child: Tr(meal.label, style: display(24))),
          const SizedBox(width: 10),
          Expanded(
            child: Tr(
                entries.isEmpty ? '' : '${whole(sumKcal(entries))} kcal',
                style: _small),
          ),
          TextButton(
            onPressed: () => addFood(context, list, day, meal),
            child: Tr('Add',
                semanticsLabel: 'Add to ${meal.label.toLowerCase()}'),
          ),
        ]),
      ),
      if (planned.isNotEmpty)
        Padding(
          padding: _gutter,
          child: Row(children: [
            Expanded(
              child: Tr(
                  t('Planned: {0}',
                      [planned.map((e) => t(e.food.name)).join(', ')]),
                  style: _small),
            ),
            const SizedBox(width: 12),
            OutlinedButton(
              onPressed: () => app.change(() {
                for (final e in planned) {
                  app.eaten.add(FoodEntry(day, meal, e.food, e.grams));
                  e.used = true;
                }
              }),
              child: const Tr('Log as eaten'),
            ),
          ]),
        )
      else if (entries.isEmpty)
        Padding(
          padding: _gutter,
          child: Tr(eating ? 'Nothing logged' : 'Nothing planned',
              style: _small),
        ),
      for (final e in entries)
        LineRow(
          title: e.food.name,
          subtitle: _describe(e),
          trailing: e.grams > 0
              ? Tr('${whole(e.kcal)} kcal', style: display(20))
              : null,
          onTap: () => showSheet(
            context,
            AmountSheet(
              food: e.food,
              grams: e.grams,
              partnerGrams: e.partnerGrams,
              shared: !eating && app.hasPartner,
              action: 'Save amount',
              onSave: (g, theirs) => app.change(() {
                e.grams = g;
                e.partnerGrams = theirs;
              }),
              onRemove: () => app.change(
                  () => (eating ? app.eaten : app.plan).remove(e)),
            ),
          ),
        ),
    ]);
  }
}

class _MyMeals extends StatelessWidget {
  const _MyMeals();

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final now = DateTime.now();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (app.meals.isEmpty)
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 24, 20, 0),
          child: Tr(
              'Put together something you eat often, then add it in one go.',
              style: _body),
        ),
      for (final m in app.meals)
        InkWell(
          onTap: () => push(context, MealEditor(meal: m)),
          child: Container(
            margin: _gutter,
            padding: const EdgeInsets.symmetric(vertical: 16),
            decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: C.line))),
            child: Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tr(m.name, style: display(26)),
                    const SizedBox(height: 4),
                    Tr(m.parts.map((p) => t(p.food.name)).join(', '),
                        style: _body),
                    const SizedBox(height: 2),
                    Tr(
                        t('{0} kcal and {1} g protein per serving',
                      [whole(m.portionKcal), whole(m.portionProtein)]),
                        style: _small),
                    if (app.household != null)
                      Tr(t('Added by {0}', [app.nameOf(m.by)]), style: _small),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              OutlinedButton(
                onPressed: () => addAmount(context, FoodList.eaten,
                    dayOnly(now), Meal.forHour(now.hour), m),
                child: Tr('Add', semanticsLabel: t('Add {0}', [m.name])),
              ),
            ]),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        child: FilledButton(
          onPressed: () => push(context, const MealEditor()),
          child: const Tr('New meal'),
        ),
      ),
    ]);
  }
}

class MealEditor extends StatefulWidget {
  const MealEditor({super.key, this.meal});
  final Food? meal;
  @override
  State<MealEditor> createState() => _MealEditorState();
}

class _MealEditorState extends State<MealEditor> {
  late final name = TextEditingController(text: t(widget.meal?.name ?? ''));
  late int servings = widget.meal?.servings ?? 1;
  late final items = [
    for (final p in widget.meal?.parts ?? <Part>[])
      Part(p.food, p.grams * widget.meal!.servings),
  ];
  String? nameError;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void save() {
    final n = typedName(name, widget.meal?.name);
    // Keeping its own name is fine, even if your partner has one like it.
    final renamed = widget.meal == null || !isNamed(widget.meal!.name, n);
    final taken = renamed &&
        [...app.meals, ...app.foods].any((f) => isNamed(f.name, n));
    if (n.isEmpty || taken) {
      setState(() => nameError =
          n.isEmpty
              ? t('Name this meal')
              : t('You already have {0} in your foods', [n]));
      return;
    }
    if (items.isEmpty) {
      toast(context, 'Add at least one item');
      return;
    }
    app.saveMeal(widget.meal, Food.meal(n, items, servings));
    Navigator.pop(context);
  }

  Future<void> add() async {
    final food = await showModalBottomSheet<Food>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const FoodPicker(withMeals: false),
    );
    if (food == null || !mounted) return;
    await showSheet(
      context,
      AmountSheet(
        food: food,
        grams: food.portion,
        action: 'Add to meal',
        onSave: (g, _) => setState(() => items.add(Part(food, g))),
      ),
    );
  }

  Future<void> delete() async {
    final ok = await confirm(
      context,
      title: t('Delete {0}?', [widget.meal!.name]),
      text: [
        t('Days where you logged or planned it stay as they are.'),
        if (app.household != null) t('It’s removed for your partner too.'),
      ].join(' '),
      action: 'Delete meal',
      cancel: 'Keep it',
    );
    if (!ok || !mounted) return;
    app.change(() => app.meals.removeWhere((m) => m.id == widget.meal!.id));
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final total = items.isEmpty ? null : Food.meal('', items, servings);
    return Scaffold(
      appBar: AppBar(
        title: Tr(widget.meal == null ? 'New meal' : 'Edit meal'),
        actions: [
          TextButton(onPressed: save, child: const Tr('Save')),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: TextField(
            controller: name,
            style: display(24),
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) {
              if (nameError != null) setState(() => nameError = null);
            },
            decoration:
                InputDecoration(labelText: t('Name'), errorText: nameError),
          ),
        ),
        for (final p in items)
          LineRow(
            title: p.food.name,
            subtitle: t('{0} kcal, {1} g protein', [
              whole(p.food.kcal * p.grams / 100),
              whole(p.food.protein * p.grams / 100),
            ]),
            trailing: Tr(amount(p.grams), style: display(20)),
            onTap: () => showSheet(
              context,
              AmountSheet(
                food: p.food,
                grams: p.grams,
                action: 'Save amount',
                onSave: (g, _) => setState(() => p.grams = g),
                onRemove: () => setState(() => items.remove(p)),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child:
              OutlinedButton(onPressed: add, child: const Tr('Add item')),
        ),
        const SectionTitle('How many servings does it make?'),
        Padding(
          padding: _gutter,
          child: _SmallStepper(
            value: servings,
            unit: 'serving',
            max: 20,
            onChanged: (v) => setState(() => servings = v),
          ),
        ),
        if (total != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Tr('One serving', style: _small),
                Text.rich(TextSpan(
                  text: whole(total.portionKcal),
                  style: display(44),
                  children: [
                    TextSpan(
                        text: ' kcal', style: display(22, color: C.muted)),
                  ],
                )),
                Tr(
                    t('{0} g protein, {1}',
                        [whole(total.portionProtein), amount(total.portion)]),
                    style: _body),
              ],
            ),
          ),
        if (widget.meal != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: TextButton(
              onPressed: delete,
              style: TextButton.styleFrom(foregroundColor: C.plateRed),
              child: const Tr('Delete meal'),
            ),
          ),
        const SizedBox(height: 32),
      ]),
    );
  }
}

class AmountSheet extends StatefulWidget {
  const AmountSheet({
    super.key,
    required this.food,
    required this.grams,
    required this.action,
    required this.onSave,
    this.onRemove,
    this.partnerGrams = 0,
    this.shared = false,
  });
  final Food food;
  final double grams;
  final double partnerGrams;

  /// Asks who it is for. Only for the plan, once a partner has joined.
  final bool shared;
  final String action;

  /// Your amount and your partner's. Zero means not for that person.
  final void Function(double grams, double partnerGrams) onSave;
  final VoidCallback? onRemove;
  @override
  State<AmountSheet> createState() => _AmountSheetState();
}

class _AmountSheetState extends State<AmountSheet> {
  static const _me = 0, _partner = 1, _both = 2;

  late double grams = widget.grams > 0 ? widget.grams : widget.food.portion;
  late double theirs =
      widget.partnerGrams > 0 ? widget.partnerGrams : grams;
  late int who = widget.partnerGrams <= 0
      ? _me
      : widget.grams > 0
          ? _both
          : _partner;

  Widget _stepper(double value, ValueChanged<double> onChanged) {
    final f = widget.food;
    return f.isMeal
        ? BigStepper(
            label: 'Servings',
            value: value / f.portion,
            unit: noun(value / f.portion, 'serving'),
            step: .5,
            min: .25,
            max: 20,
            onChanged: (v) => onChanged(v * f.portion),
          )
        : BigStepper(
            label: 'Amount',
            value: value,
            unit: 'g',
            step: 10,
            min: 1,
            max: 2000,
            onChanged: onChanged,
          );
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.food;
    final mine = !widget.shared || who != _partner;
    final shown = mine ? grams : theirs;
    // What has to be cooked.
    final total = !widget.shared
        ? grams
        : (who != _partner ? grams : 0) + (who != _me ? theirs : 0);
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Tr(f.name, style: display(28)),
          const SizedBox(height: 4),
          Tr(
              t('{0} kcal, {1} g protein', [
                whole(f.kcal * shown / 100),
                whole(f.protein * shown / 100),
              ]),
              style: _body),
          if (f.isMeal)
            Tr(
                [
                  for (final p in f.parts)
                    '${t(p.food.name)} ${amount(p.grams * total / f.portion)}',
                ].join(', '),
                style: _small),
          const SizedBox(height: 16),
          if (widget.shared) ...[
            const Tr('Who is it for?', style: _small),
            const SizedBox(height: 6),
            Segments(
              labels: ['Me', app.partnerName, 'Both'],
              selected: who,
              onChanged: (i) => setState(() => who = i),
            ),
            const SizedBox(height: 12),
          ],
          if (mine) ...[
            if (widget.shared && who == _both)
              Tr('You', style: _bodyBold),
            _stepper(grams, (v) => setState(() => grams = v)),
          ],
          if (widget.shared && who != _me) ...[
            if (who == _both) ...[
              const SizedBox(height: 8),
              Tr(app.partnerName, style: _bodyBold),
            ],
            _stepper(theirs, (v) => setState(() => theirs = v)),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              Navigator.pop(context);
              widget.onSave(
                !widget.shared || who != _partner ? grams : 0,
                !widget.shared
                    ? widget.partnerGrams
                    : who == _me
                        ? 0
                        : theirs,
              );
            },
            child: Tr(widget.action),
          ),
          if (widget.onRemove != null)
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                widget.onRemove!();
              },
              style: TextButton.styleFrom(foregroundColor: C.plateRed),
              child: const Tr('Remove'),
            ),
        ],
      ),
    );
  }
}

class FoodPicker extends StatefulWidget {
  const FoodPicker({super.key, this.withMeals = true});
  final bool withMeals;
  @override
  State<FoodPicker> createState() => _FoodPickerState();
}

class _FoodPickerState extends State<FoodPicker> {
  String query = '';

  Future<void> create() async {
    final food = await showModalBottomSheet<Food>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: NewFoodForm(name: query.trim()),
      ),
    );
    if (food == null || !mounted) return;
    app.change(() => app.foods.add(food));
    Navigator.pop(context, food);
  }

  @override
  Widget build(BuildContext context) {
    final q = query.trim();
    final found = app.foods.where((f) => nameHas(f.name, q)).toList()
      ..sort((a, b) => byName(a.name, b.name));
    final meals = [
      if (widget.withMeals)
        for (final m in app.meals)
          if (nameHas(m.name, q)) m,
    ];
    final exists = [...app.foods, ...app.meals]
        .any((f) => isNamed(f.name, q));
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .85,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: TextField(
              onChanged: (v) => setState(() => query = v),
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                  labelText: t('Search or name a new food'),
                  prefixIcon: const Icon(Icons.search)),
            ),
          ),
          Expanded(
            child: ListView(children: [
              if (meals.isNotEmpty) const SectionTitle('My meals'),
              for (final m in meals)
                LineRow(
                  title: m.name,
                  subtitle: t('{0} kcal and {1} g protein per serving',
                      [whole(m.portionKcal), whole(m.portionProtein)]),
                  onTap: () => Navigator.pop(context, m),
                ),
              if (meals.isNotEmpty && found.isNotEmpty)
                const SectionTitle('Foods'),
              for (final f in found)
                LineRow(
                  title: f.name,
                  subtitle: t('{0} kcal and {1} g protein per 100 g',
                      [whole(f.kcal), fmt(f.protein)]),
                  onTap: () => Navigator.pop(context, f),
                ),
              if (q.isNotEmpty && !exists)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: OutlinedButton(
                    onPressed: create,
                    child: Tr(t('Create “{0}”', [q])),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

class NewFoodForm extends StatefulWidget {
  const NewFoodForm({super.key, required this.name});
  final String name;
  @override
  State<NewFoodForm> createState() => _NewFoodFormState();
}

class _NewFoodFormState extends State<NewFoodForm> {
  final form = GlobalKey<FormState>();
  final kcal = TextEditingController();
  final protein = TextEditingController();

  @override
  void dispose() {
    kcal.dispose();
    protein.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tr(widget.name, style: display(28)),
            const SizedBox(height: 4),
            const Tr('Copy these from the label, per 100 g.', style: _body),
            const SizedBox(height: 16),
            NumberField(
                label: 'Calories',
                unit: 'kcal',
                controller: kcal,
                min: 0,
                max: 900,
                whose: 'the',
                autofocus: true),
            const SizedBox(height: 12),
            NumberField(
                label: 'Protein',
                unit: 'g',
                controller: protein,
                min: 0,
                max: 100,
                optional: true),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                Navigator.pop(
                    context,
                    Food(widget.name, parseNumber(kcal.text)!,
                        parseNumber(protein.text) ?? 0, 100));
              },
              child: const Tr('Create food'),
            ),
          ],
        ),
      );
}

class ShoppingScreen extends StatefulWidget {
  const ShoppingScreen({super.key});
  @override
  State<ShoppingScreen> createState() => _ShoppingScreenState();
}

class _ShoppingScreenState extends State<ShoppingScreen> {
  Future<void> copy(List<ShoppingItem> items) async {
    final text = [
      for (final i in items)
        if (!i.ticked) '${t(i.food.name)}, ${amount(i.open)}',
    ].join('\n');
    String result;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      result = 'List copied';
    } catch (_) {
      result = 'Allow clipboard access, then copy again';
    }
    if (mounted) toast(context, result);
  }

  void tick(ShoppingItem item, bool on) => app.change(() {
        for (final e in item.entries) {
          on ? e.bought.add(item.food.name) : e.bought.remove(item.food.name);
        }
      });

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final items = app.shoppingList();
    final days = [for (final e in app.toBuy) e.day]..sort();
    return Scaffold(
      appBar: AppBar(
        title: const Tr('Shopping list'),
        actions: [
          if (items.isNotEmpty)
            TextButton(
                onPressed: () => copy(items), child: const Tr('Copy list')),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
          child: Tr(
              items.isEmpty
                  ? 'Plan some meals and what you need for them shows up here.'
                  : daysBetween(DateTime.now(), days.last) == 0
                      ? 'Everything you’ve planned for today.'
                      : t('Everything you’ve planned up to {0}.', [
                          // Lithuanian would need the weekday in another case.
                          _inLt
                              ? longDate(days.last).split(',').first
                              : longDate(days.last),
                        ]),
              style: _body),
        ),
        for (final i in items)
          CheckboxListTile(
            contentPadding: _gutter,
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: C.blue,
            value: i.ticked,
            onChanged: (v) => tick(i, v!),
            title: Tr(i.food.name,
                style: i.ticked
                    ? _body.copyWith(
                        color: C.muted,
                        decoration: TextDecoration.lineThrough)
                    : _bodyBold),
            subtitle: app.household == null
                ? null
                : Tr(
                    t('Added by {0}',
                        [{for (final by in i.by) app.nameOf(by)}.join(', ')]),
                    style: _small),
            secondary: Tr(amount(i.shown), style: display(20)),
          ),
        const SectionTitle('Barbora'),
        const Padding(
          padding: _gutter,
          child: Tr(
              'Match this list to products on Barbora and see what it all costs.',
              style: _body),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: FilledButton(
              onPressed: null, child: Tr('Find prices on Barbora')),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 32),
          child: Tr('Prices aren’t built yet.', style: _small),
        ),
      ]),
    );
  }
}

/// The food part of Today.
class _FoodToday extends StatelessWidget {
  const _FoodToday();

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final entries = app.foodOn(app.eaten, DateTime.now());
    final kcal = sumKcal(entries);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle('Food',
          trailing: TextButton(
            onPressed: () => addFood(context, FoodList.eaten,
                dayOnly(DateTime.now()), Meal.forHour(DateTime.now().hour)),
            child: const Tr('Add'),
          )),
      Padding(
        padding: _gutter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BudgetBar(parts: [
              for (final m in Meal.values)
                sumKcal(entries.where((e) => e.meal == m)),
            ], target: app.kcalTarget),
            const SizedBox(height: 6),
            Tr(t('{0} of {1} kcal eaten', [whole(kcal), whole(app.kcalTarget)]),
                style: _small),
          ],
        ),
      ),
    ]);
  }
}

class CalorieSheet extends StatefulWidget {
  const CalorieSheet({super.key});
  @override
  State<CalorieSheet> createState() => _CalorieSheetState();
}

class _CalorieSheetState extends State<CalorieSheet> {
  final form = GlobalKey<FormState>();
  late final kcal =
      TextEditingController(text: app.kcalTarget.round().toString());

  @override
  void dispose() {
    kcal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tr('Daily calories', style: display(28)),
            const SizedBox(height: 4),
            Tr(
                t(
                    'You burn roughly {0} kcal a day. For your goal, start at {1} kcal and adjust it if your weight isn’t moving the way you want.',
                    [whole(app.kcalBurned), whole(app.kcalEstimate)]),
                style: _body),
            const SizedBox(height: 16),
            NumberField(
                label: 'Calories',
                unit: 'kcal',
                controller: kcal,
                min: 1200,
                max: 6000,
                whose: 'the'),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                final v = parseNumber(kcal.text)!.roundToDouble();
                app.change(() =>
                    app.kcalOverride = v == app.kcalEstimate ? null : v);
                Navigator.pop(context);
              },
              child: const Tr('Save daily calories'),
            ),
          ],
        ),
      );
}

// ---------------------------------------------------------------------------
// Progress
// ---------------------------------------------------------------------------

class ProgressScreen extends StatefulWidget {
  const ProgressScreen({super.key});
  @override
  State<ProgressScreen> createState() => _ProgressScreenState();
}

class _ProgressScreenState extends State<ProgressScreen> {
  bool showBody = app.goal.bodyFirst;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ListView(children: [
        const PageTitle('Progress'),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Segments(
            labels: const ['Lifts', 'Body'],
            selected: showBody ? 1 : 0,
            onChanged: (i) => setState(() => showBody = i == 1),
          ),
        ),
        if (showBody) const _BodySection() else const _LiftsSection(),
        const SizedBox(height: 32),
      ]),
    );
  }
}

class _BodySection extends StatelessWidget {
  const _BodySection();

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final weight = [for (final b in app.body) Point(b.date, b.weight)];
    final waist = [
      for (final b in app.body)
        if (b.waist != null) Point(b.date, b.waist!),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 12),
      HistoryChart(label: 'Weight', points: weight, unit: 'kg'),
      if (waist.isNotEmpty) ...[
        const SizedBox(height: 24),
        HistoryChart(label: 'Waist', points: waist, unit: 'cm'),
      ],
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
        child: OutlinedButton(
          onPressed: () => showSheet(context, const CheckInSheet()),
          child: const Tr('Log weight and waist'),
        ),
      ),
    ]);
  }
}

class _LiftsSection extends StatelessWidget {
  const _LiftsSection();

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final trained = app.trained;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (trained.isEmpty)
        const Padding(
          padding: _gutter,
          child: Tr(
              'Finish a workout and each exercise shows up here with its history.',
              style: _body),
        ),
      for (final e in trained)
        Builder(builder: (context) {
          final (:points, :unit) = seriesFor(e.name);
          final change = points.last.value - points.first.value;
          return LineRow(
            title: e.name,
            subtitle: points.length < 2
                ? 'Logged once'
                : change == 0
                    ? t('No change since {0}', [shortDate(points.first.date)])
                    : t('{0} {1} since {2}', [
                        signed(change),
                        unit,
                        shortDate(points.first.date),
                      ]),
            onTap: () => push(context, ExerciseScreen(e)),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              ExcludeSemantics(
                child: CustomPaint(
                    size: const Size(64, 28), painter: _SparkPainter(points)),
              ),
              const SizedBox(width: 14),
              SizedBox(
                width: 84,
                child: Tr('${fmt(points.last.value)} ${t(unit)}',
                    textAlign: TextAlign.right, style: display(20)),
              ),
            ]),
          );
        }),
    ]);
  }
}

class ExerciseScreen extends StatelessWidget {
  const ExerciseScreen(this.exercise, {super.key});
  final Exercise exercise;

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final history = app.historyOf(exercise.name);
    final (:points, :unit) = seriesFor(exercise.name);
    return Scaffold(
      appBar: AppBar(title: Tr(exercise.name)),
      body: ListView(children: [
        const SizedBox(height: 8),
        HistoryChart(
            label: unit == 'kg' ? 'Heaviest set' : 'Most reps in a set',
            points: points,
            unit: unit),
        const SectionTitle('Every session'),
        for (var i = history.length - 1; i >= 0; i--)
          LineRow(
            title: capital(shortDate(history[i].$1.date)),
            subtitle: history[i]
                .$2
                .sets
                .map((s) => setText(s, exercise.gear))
                .join(', '),
            trailing: i == 0
                ? null
                : Tr(
                    points[i].value == points[i - 1].value
                        ? 'Same'
                        : '${signed(points[i].value - points[i - 1].value)} ${t(unit)}',
                    style: display(20,
                        color: points[i].value == points[i - 1].value
                            ? C.muted
                            : C.ink),
                  ),
          ),
        const SizedBox(height: 32),
      ]),
    );
  }
}

/// Line chart with a readout. Tap or drag to read any entry.
class HistoryChart extends StatefulWidget {
  const HistoryChart({
    super.key,
    required this.label,
    required this.points,
    required this.unit,
  });
  final String label;
  final List<Point> points;
  final String unit;
  @override
  State<HistoryChart> createState() => _HistoryChartState();
}

class _HistoryChartState extends State<HistoryChart> {
  int? picked;

  @override
  void didUpdateWidget(HistoryChart old) {
    super.didUpdateWidget(old);
    if (old.points.length != widget.points.length) picked = null;
  }

  void _pick(double dx, double width) {
    final pts = widget.points;
    var best = 0;
    var gap = double.infinity;
    for (var i = 0; i < pts.length; i++) {
      final d = (_ChartPainter.xOf(pts, i, width) - dx).abs();
      if (d < gap) {
        gap = d;
        best = i;
      }
    }
    setState(() => picked = best);
  }

  @override
  Widget build(BuildContext context) {
    final pts = widget.points;
    final i = picked ?? pts.length - 1;
    final change = round1(pts.last.value - pts.first.value);
    return Padding(
      padding: _gutter,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(child: _Reading(widget.label, pts[i].value, widget.unit)),
          Tr(
              picked != null || pts.length < 2
                  ? capital(shortDate(pts[i].date))
                  : change == 0
                      ? t('No change since {0}', [shortDate(pts.first.date)])
                      : t('{0} {1} since {2}', [
                          signed(change),
                          widget.unit,
                          shortDate(pts.first.date),
                        ]),
              style: _small),
        ]),
        const SizedBox(height: 12),
        if (pts.length < 2)
          const Tr('The chart starts with your second entry.', style: _small)
        else
          LayoutBuilder(
            builder: (_, box) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _pick(d.localPosition.dx, box.maxWidth),
              onHorizontalDragUpdate: (d) =>
                  _pick(d.localPosition.dx, box.maxWidth),
              child: CustomPaint(
                size: Size(box.maxWidth, 170),
                painter: _ChartPainter(pts, i),
              ),
            ),
          ),
      ]),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.points, this.picked);
  final List<Point> points;
  final int picked;

  static const _axis = 40.0; // room for value labels on the right
  static const _pad = 8.0;

  static double xOf(List<Point> pts, int i, double width) {
    final start = pts.first.date;
    final span =
        math.max(1, pts.last.date.difference(start).inMinutes).toDouble();
    final t = pts[i].date.difference(start).inMinutes / span;
    return _pad + t * (width - _axis - _pad * 2);
  }

  void _text(Canvas canvas, String s, Offset at, {bool right = false}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: display(14, color: C.muted)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, right ? at.translate(-tp.width, 0) : at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final values = points.map((p) => p.value);
    var lo = values.reduce(math.min);
    var hi = values.reduce(math.max);
    if (hi - lo < 1) {
      lo -= 1;
      hi += 1;
    }
    final bottom = size.height - 26;
    double y(double v) => _pad + (hi - v) / (hi - lo) * (bottom - _pad * 2);

    final grid = Paint()
      ..color = C.line
      ..strokeWidth = 1;
    for (final v in [lo, (lo + hi) / 2, hi]) {
      canvas.drawLine(Offset(0, y(v)), Offset(size.width - _axis, y(v)), grid);
      _text(canvas, fmt(round1(v)), Offset(size.width, y(v) - 8), right: true);
    }
    _text(canvas, shortDate(points.first.date), Offset(0, bottom + 6));
    _text(canvas, shortDate(points.last.date),
        Offset(size.width - _axis, bottom + 6),
        right: true);

    final spots = [
      for (var i = 0; i < points.length; i++)
        Offset(xOf(points, i, size.width), y(points[i].value)),
    ];
    canvas.drawLine(
      Offset(spots[picked].dx, 0),
      Offset(spots[picked].dx, bottom),
      Paint()
        ..color = C.muted
        ..strokeWidth = 1,
    );
    canvas.drawPath(
      Path()..addPolygon(spots, false),
      Paint()
        ..color = C.blue
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeJoin = StrokeJoin.round,
    );
    for (final s in spots) {
      canvas.drawCircle(s, 3.5, Paint()..color = C.blue);
    }
    canvas.drawCircle(spots[picked], 7, Paint()..color = C.blue);
    canvas.drawCircle(spots[picked], 3, Paint()..color = C.white);
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.points != points || old.picked != picked;
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.points);
  final List<Point> points;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final values = points.map((p) => p.value);
    final lo = values.reduce(math.min);
    final span = math.max(0.001, values.reduce(math.max) - lo);
    final spots = [
      for (final (i, v) in values.indexed)
        Offset(i / (points.length - 1) * size.width,
            size.height - 2 - (v - lo) / span * (size.height - 4)),
    ];
    canvas.drawPath(
      Path()..addPolygon(spots, false),
      Paint()
        ..color = C.blue
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) => true;
}

// ---------------------------------------------------------------------------
// Profile, export and assistant access
// ---------------------------------------------------------------------------

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  Future<void> _clear(BuildContext context) async {
    final ok = await confirm(
      context,
      title: 'Clear sample data?',
      text: t(app.household == null
          ? 'This removes every workout, meal and all history, including anything you added. Your profile and latest check-in stay.'
          : 'This removes every workout and all history, including anything you added. Your profile, latest check-in, meals and the shared meal plan stay.'),
      action: 'Clear sample data',
      cancel: 'Keep it',
    );
    if (ok) app.clearSample();
  }

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final waist = app.latestWaist;
    const chevron = Icon(Icons.chevron_right, color: C.muted);
    return SafeArea(
      child: ListView(children: [
        const PageTitle('Profile'),
        LineRow(
          title: 'Your name',
          trailing: Tr(app.name.isEmpty ? 'Add' : app.name,
              style: display(20)),
          onTap: () => showSheet(context, const NameSheet()),
        ),
        LineRow(
          title: 'Account',
          subtitle: app.account == null
              ? 'Guest: your data stays on this device'
              : t('Signed in as {0}', [app.email!]),
          trailing: chevron,
          onTap: () => push(context, const AccountScreen()),
        ),
        LineRow(
          title: 'Link partner',
          subtitle: app.household == null
              ? 'Not linked'
              : app.partnerId == null
                  ? 'Waiting for your partner to join'
                  : t('Linked with {0}', [app.partnerName]),
          trailing: chevron,
          onTap: () => push(context, const PartnerScreen()),
        ),
        LineRow(
          title: 'Goal',
          subtitle: app.goal.detail,
          trailing: Tr(app.goal.label, style: display(20)),
          onTap: () => showSheet(
            context,
            ChoiceSheet(
              title: 'What are you training for?',
              options: Goal.values,
              label: (g) => g.label,
              value: app.goal,
              onChanged: (g) => app.goal = g,
            ),
          ),
        ),
        LineRow(
          title: 'Activity',
          subtitle: app.activity.detail,
          trailing: Tr(app.activity.label, style: display(20)),
          onTap: () => showSheet(
            context,
            ChoiceSheet(
              title: 'How active are you?',
              options: Activity.values,
              label: (a) => a.label,
              detail: (a) => a.detail,
              value: app.activity,
              onChanged: (a) => app.activity = a,
            ),
          ),
        ),
        LineRow(
          title: 'Sex',
          trailing: Tr(app.sex.label, style: display(20)),
          onTap: () => showSheet(
            context,
            ChoiceSheet(
              title: 'Sex',
              options: Sex.values,
              label: (x) => x.label,
              value: app.sex,
              onChanged: (x) => app.sex = x,
            ),
          ),
        ),
        LineRow(
          title: 'Age',
          trailing: Tr('${app.age}', style: display(20)),
          onTap: () => showSheet(
            context,
            NumberSheet(
              label: 'Age',
              unit: 'years',
              min: 18,
              max: 100,
              value: app.age.toDouble(),
              onSave: (v) => app.age = v.floor(),
            ),
          ),
        ),
        LineRow(
          title: 'Height',
          trailing: Tr('${fmt(app.height)} cm', style: display(20)),
          onTap: () => showSheet(
            context,
            NumberSheet(
              label: 'Height',
              unit: 'cm',
              min: 100,
              max: 250,
              value: app.height,
              onSave: (v) => app.height = v,
            ),
          ),
        ),
        LineRow(
          title: 'Weight',
          trailing:
              Tr('${fmt(app.body.last.weight)} kg', style: display(20)),
          onTap: () => showSheet(context, const CheckInSheet()),
        ),
        LineRow(
          title: 'Waist',
          trailing: Tr(waist == null ? 'Add' : '${fmt(waist)} cm',
              style: display(20)),
          onTap: () => showSheet(context, const CheckInSheet()),
        ),
        LineRow(
          title: 'Daily calories',
          subtitle: app.kcalOverride == null
              ? 'Estimated from your profile'
              : 'Set by you',
          trailing: Tr('${whole(app.kcalTarget)} kcal', style: display(20)),
          onTap: () => showSheet(context, const CalorieSheet()),
        ),
        const SectionTitle('Settings'),
        LineRow(
          title: 'Language',
          trailing: Tr(app.lang.label, style: display(20)),
          onTap: () => showSheet(
            context,
            ChoiceSheet(
              title: 'Language',
              options: Lang.values,
              label: (l) => l.label,
              value: app.lang,
              onChanged: (l) => app.lang = l,
            ),
          ),
        ),
        const SectionTitle('Your data'),
        LineRow(
          title: 'Export data',
          subtitle: 'Copy everything as JSON or CSV',
          trailing: chevron,
          onTap: () => showSheet(context, const ExportSheet()),
        ),
        LineRow(
          title: 'Assistant access',
          subtitle: 'Let Claude or ChatGPT work with your log',
          trailing: chevron,
          onTap: () => push(context, const AssistantScreen()),
        ),
        if (app.hasSample)
          LineRow(
            title: 'Clear sample data',
            subtitle: 'Start with an empty log',
            onTap: () => _clear(context),
          ),
        const SizedBox(height: 24),
        const ClearDataButton(),
        const SizedBox(height: 32),
      ]),
    );
  }
}

class ClearDataButton extends StatefulWidget {
  const ClearDataButton({super.key});
  @override
  State<ClearDataButton> createState() => _ClearDataButtonState();
}

class _ClearDataButtonState extends State<ClearDataButton> {
  bool busy = false;

  Future<void> clear() async {
    final ok = await confirm(
      context,
      title: 'Clear your data?',
      text: [
        t(app.account == null
            ? 'This removes your profile, workouts, weight, food log, meals, meal plan and shopping list from this phone. You can’t undo it.'
            : 'This removes your profile, workouts, weight, food log, meals, meal plan and shopping list from your account and every device signed in to it. You can’t undo it.'),
        if (app.household != null)
          t('You’ll be unlinked from your partner and your amounts leave the shared plan. Shared meals stay with your partner.'),
        if (app.account != null) t('Your email login is kept.'),
      ].join(' '),
      action: 'Clear my data',
      cancel: 'Keep it',
    );
    if (!ok || !mounted) return;
    setState(() => busy = true);
    try {
      await clearMyData();
    } catch (e) {
      debugPrint('Clearing: $e');
      if (!mounted) return;
      setState(() => busy = false);
      toast(context, '${t('Nothing was cleared.')} ${t(problemText(e))}');
    }
  }

  @override
  Widget build(BuildContext context) {
    watch(context);
    return Center(
      child: TextButton(
        onPressed: busy ? null : clear,
        style: TextButton.styleFrom(foregroundColor: C.plateRed),
        child: Tr(busy ? 'Clearing…' : 'Clear my data'),
      ),
    );
  }
}

class ChoiceSheet<T> extends StatelessWidget {
  const ChoiceSheet({
    super.key,
    required this.title,
    required this.options,
    required this.value,
    required this.onChanged,
    required this.label,
    this.detail,
  });
  final String title;
  final List<T> options;
  final T value;
  final ValueChanged<T> onChanged;
  final String Function(T) label;
  final String Function(T)? detail;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tr(title, style: display(28)),
            const SizedBox(height: 16),
            OptionPicker<T>(
              options: options,
              label: label,
              detail: detail,
              value: value,
              onChanged: (v) {
                app.change(() => onChanged(v));
                Navigator.pop(context);
              },
            ),
          ],
        ),
      );
}

class NumberSheet extends StatefulWidget {
  const NumberSheet({
    super.key,
    required this.label,
    required this.unit,
    required this.min,
    required this.max,
    required this.value,
    required this.onSave,
  });
  final String label;
  final String unit;
  final double min;
  final double max;
  final double value;
  final ValueChanged<double> onSave;
  @override
  State<NumberSheet> createState() => _NumberSheetState();
}

class _NumberSheetState extends State<NumberSheet> {
  final form = GlobalKey<FormState>();
  late final text = TextEditingController(text: fmt(widget.value));

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NumberField(
                label: widget.label,
                unit: widget.unit,
                controller: text,
                min: widget.min,
                max: widget.max,
                autofocus: true),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                app.change(() => widget.onSave(parseNumber(text.text)!));
                Navigator.pop(context);
              },
              child: Tr('Save ${widget.label.toLowerCase()}'),
            ),
          ],
        ),
      );
}

class NameField extends StatelessWidget {
  const NameField({super.key, required this.controller});
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    watch(context);
    return TextFormField(
      controller: controller,
      textCapitalization: TextCapitalization.words,
      maxLength: 30,
      decoration:
          InputDecoration(labelText: t('Your name'), counterText: ''),
      validator: (v) =>
          (v ?? '').trim().isEmpty ? t('Enter your name') : null,
    );
  }
}

class NameSheet extends StatefulWidget {
  const NameSheet({super.key});
  @override
  State<NameSheet> createState() => _NameSheetState();
}

class _NameSheetState extends State<NameSheet> {
  final form = GlobalKey<FormState>();
  final name = TextEditingController(text: app.name);

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NameField(controller: name),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                app.change(() => app.name = name.text.trim());
                Navigator.pop(context);
              },
              child: const Tr('Save name'),
            ),
          ],
        ),
      );
}

class PartnerScreen extends StatefulWidget {
  const PartnerScreen({super.key});
  @override
  State<PartnerScreen> createState() => _PartnerScreenState();
}

class _PartnerScreenState extends State<PartnerScreen> {
  final form = GlobalKey<FormState>();
  final name = TextEditingController(text: app.name);
  final code = TextEditingController();
  String? invite; // the code to give your partner
  String? error;
  bool busy = false;

  @override
  void dispose() {
    name.dispose();
    code.dispose();
    super.dispose();
  }

  /// Runs something that needs the internet, showing what went wrong.
  Future<void> run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    link.problem.value = null;
    try {
      await action();
    } catch (e) {
      debugPrint('Sharing: $e');
      error = problemText(e);
    }
    if (mounted) setState(() => busy = false);
  }

  /// Your partner sees your name, so there has to be one.
  bool saveName() {
    if (app.name.isNotEmpty) return true;
    if (!form.currentState!.validate()) return false;
    app.change(() => app.name = name.text.trim());
    return true;
  }

  Future<void> unlink() async {
    final ok = await confirm(
      context,
      title: 'Unlink from your partner?',
      text: 'You keep the meals and what you planned for yourself. Sharing stops.',
      action: 'Unlink',
      cancel: 'Keep it',
    );
    if (!ok || !mounted) return;
    await run(() async {
      await link.unlink();
      invite = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    final linked = app.household != null;
    final guest = app.account == null;
    Widget padded(Widget child) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8), child: child);
    return Scaffold(
      appBar: AppBar(title: const Tr('Partner')),
      body: ListView(children: [
        if (!kIsWeb)
          padded(const Tr('Linking works in the web version for now.',
              style: _body))
        else ...[
          padded(Tr(
              !linked
                  ? 'Plan meals and shop together. You share your meals, the meal plan and the shopping list. Workouts, weight and what you eat stay private.'
                  : app.partnerId == null
                      ? 'Waiting for your partner to join'
                      : t('Linked with {0}', [app.partnerName]),
              style: linked ? display(26) : _body)),
          ValueListenableBuilder<String?>(
            valueListenable: link.problem,
            builder: (context, problem, _) => (error ?? problem) == null
                ? const SizedBox.shrink()
                : padded(Tr(error ?? problem!,
                    style: _body.copyWith(color: C.plateRed))),
          ),
          if (guest)
            padded(Tr(
                linked
                    ? 'Create an account so you don’t lose this link.'
                    : 'Linking needs an account, so the link isn’t lost when you change devices.',
                style: _body)),
          if (guest)
            padded(OutlinedButton(
              onPressed: () => push(context, const AccountScreen()),
              child: const Tr('Create account or sign in'),
            )),
          if (app.name.isEmpty && (!guest || linked))
            padded(Form(key: form, child: NameField(controller: name))),
          if (app.partnerId == null && (!guest || linked)) ...[
            if (invite != null) ...[
              padded(const Tr(
                  'Send this code to your partner. It works once, for 24 hours.',
                  style: _body)),
              padded(SelectableText(
                  '${invite!.substring(0, 4)}-${invite!.substring(4)}',
                  style: display(44))),
              padded(OutlinedButton(
                onPressed: () async {
                  try {
                    await Clipboard.setData(ClipboardData(text: invite!));
                    if (context.mounted) toast(context, 'Code copied');
                  } catch (_) {
                    if (context.mounted) {
                      toast(context,
                          'Allow clipboard access, then copy again');
                    }
                  }
                },
                child: const Tr('Copy code'),
              )),
            ],
            padded(FilledButton(
              onPressed: busy
                  ? null
                  : () {
                      if (!saveName()) return;
                      run(() async => invite = await link.invite());
                    },
              child: Tr(linked ? 'New invite code' : 'Create invite code'),
            )),
          ],
          if (!linked && !guest) ...[
            const SectionTitle('Got a code from your partner?'),
            padded(TextField(
              controller: code,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              decoration: InputDecoration(labelText: t('Invite code')),
            )),
            padded(OutlinedButton(
              onPressed: busy
                  ? null
                  : () {
                      if (!saveName()) return;
                      run(() => link.join(code.text));
                    },
              child: const Tr('Join'),
            )),
          ],
          if (linked)
            padded(TextButton(
              onPressed: busy ? null : unlink,
              style: TextButton.styleFrom(foregroundColor: C.plateRed),
              child: const Tr('Unlink'),
            )),
          const SizedBox(height: 32),
        ],
      ]),
    );
  }
}

Future<void> showAccountSheet(BuildContext context,
    {required bool create}) async {
  final message = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: AccountSheet(saving: create),
    ),
  );
  if (message == null) return;
  // The screen underneath may have changed, so not through its context.
  _messenger.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Tr(message), backgroundColor: C.ink));
}

Future<void> confirmLogOut(BuildContext context) async {
  final navigator = Navigator.of(context);
  final ok = await confirm(
    context,
    title: 'Log out?',
    text: 'Your data stays in your account and is removed from the app on this device.',
    action: 'Log out',
    cancel: 'Keep it',
  );
  if (!ok) return;
  if (!await account.allSaved()) {
    if (!context.mounted) return;
    final anyway = await confirm(
      context,
      title: 'Not everything is saved',
      text: 'Some changes made here haven’t reached your account yet. If you log out now they are lost.',
      action: 'Log out anyway',
      cancel: 'Keep it',
    );
    if (!anyway) return;
  }
  try {
    navigator.popUntil((route) => route.isFirst);
    await account.logOut();
  } catch (e) {
    debugPrint('Account: $e');
    _messenger.currentState?.showSnackBar(SnackBar(
        content: Tr(problemText(e)), backgroundColor: C.ink));
  }
}

class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = watch(context);
    Widget padded(Widget child) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8), child: child);
    return Scaffold(
      appBar: AppBar(title: const Tr('Account')),
      body: ListView(children: [
        if (!kIsWeb)
          padded(const Tr('Accounts work in the web version for now.',
              style: _body))
        else if (app.account == null) ...[
          padded(const Tr(
              'You’re using the app as a guest. Your data is saved only on this device.',
              style: _body)),
          padded(const Tr(
              'With an account it’s saved online too, and follows you to other devices.',
              style: _body)),
          padded(FilledButton(
            onPressed: () => showAccountSheet(context, create: true),
            child: const Tr('Create account'),
          )),
          padded(OutlinedButton(
            onPressed: () => showAccountSheet(context, create: false),
            child: const Tr('Sign in'),
          )),
        ] else ...[
          padded(Tr(t('Signed in as {0}', [app.email!]), style: display(26))),
          padded(const Tr(
              'Your data is saved to your account and follows you to other devices.',
              style: _body)),
          ValueListenableBuilder<String?>(
            valueListenable: account.problem,
            builder: (context, problem, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (problem != null)
                  padded(Tr(problem,
                      style: _body.copyWith(color: C.plateRed))),
                if (account.signedOut)
                  padded(OutlinedButton(
                    onPressed: () =>
                        showAccountSheet(context, create: false),
                    child: const Tr('Sign in'),
                  )),
              ],
            ),
          ),
          padded(TextButton(
            onPressed: () => confirmLogOut(context),
            style: TextButton.styleFrom(foregroundColor: C.plateRed),
            child: const Tr('Log out'),
          )),
        ],
      ]),
    );
  }
}

/// Email and password, to create an account or sign in to one.
class AccountSheet extends StatefulWidget {
  const AccountSheet({super.key, required this.saving});
  final bool saving;
  @override
  State<AccountSheet> createState() => _AccountSheetState();
}

class _AccountSheetState extends State<AccountSheet> {
  final email = TextEditingController();
  final password = TextEditingController();
  String? message;
  bool busy = false;

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    super.dispose();
  }

  /// Closes the sheet with what it returns, or stays open with a message.
  Future<void> run(Future<String?> Function() action) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final done = await action();
      if (!mounted) return;
      if (done != null) return Navigator.pop(context, done);
      message = 'Check your email for a link to set a new password.';
    } catch (e) {
      debugPrint('Account: $e');
      message = problemText(e);
    }
    if (mounted) setState(() => busy = false);
  }

  Future<String> submit() async {
    final address = email.text.trim();
    if (widget.saving) {
      await account.create(address, password.text);
      return 'Account created';
    }
    await account.signIn(address, password.text);
    return t('Signed in as {0}', [address]);
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tr(widget.saving ? 'Create account' : 'Sign in',
                style: display(28)),
            const SizedBox(height: 4),
            Tr(
                widget.saving
                    ? 'What’s on this device moves into your account.'
                    : 'You’ll see your account’s data. Anything here as a guest stays for when you log out. An empty account takes it over.',
                style: _small),
            const SizedBox(height: 16),
            TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: InputDecoration(labelText: t('Email')),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: password,
              obscureText: true,
              decoration: InputDecoration(labelText: t('Password')),
            ),
            if (message != null) ...[
              const SizedBox(height: 12),
              Tr(message!, style: _body),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: busy ? null : () => run(submit),
              child: Tr(widget.saving ? 'Create account' : 'Sign in'),
            ),
            if (!widget.saving)
              TextButton(
                onPressed: busy
                    ? null
                    : () => run(() async {
                          await cloud.resetPassword(email.text.trim());
                          return null;
                        }),
                child: const Tr('Forgot password?'),
              ),
          ],
        ),
      );
}

class ExportSheet extends StatefulWidget {
  const ExportSheet({super.key});
  @override
  State<ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<ExportSheet> {
  bool json = true;
  String? status;

  Future<void> copy() async {
    final format = json ? 'JSON' : 'CSV';
    String result;
    try {
      await Clipboard.setData(
          ClipboardData(text: json ? app.exportJson() : app.exportCsv()));
      result = t('{0} copied. Paste it anywhere.', [format]);
    } catch (_) {
      result = 'The clipboard is blocked here. Allow clipboard access and copy again.';
    }
    if (mounted) setState(() => status = result);
  }

  @override
  Widget build(BuildContext context) {
    final format = json ? 'JSON' : 'CSV';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Tr('Export data', style: display(28)),
        const SizedBox(height: 4),
        Tr(
            t('{0}, {1} and {2}', [
              plural(app.sessions.length, 'workout'),
              plural(app.body.length, 'check-in'),
              plural(app.eaten.length, 'food log'),
            ]),
            style: _body),
        const SizedBox(height: 16),
        Segments(
          labels: const ['JSON', 'CSV'],
          selected: json ? 0 : 1,
          onChanged: (i) => setState(() {
            json = i == 0;
            status = null;
          }),
        ),
        const SizedBox(height: 8),
        Tr(
            json
                ? 'Best for assistants and other apps.'
                : 'Best for Excel and Google Sheets.',
            style: _small),
        const SizedBox(height: 16),
        FilledButton(onPressed: copy, child: Tr(t('Copy {0}', [format]))),
        if (status != null) ...[
          const SizedBox(height: 10),
          Semantics(liveRegion: true, child: Tr(status!, style: _small)),
        ],
      ],
    );
  }
}

class AssistantScreen extends StatefulWidget {
  const AssistantScreen({super.key});
  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  bool lifts = true;
  bool body = true;
  bool food = true;
  bool plan = false;

  Widget _toggle(String title, String subtitle, bool value,
          ValueChanged<bool> onChanged) =>
      SwitchListTile(
        contentPadding: _gutter,
        title: Tr(title, style: _bodyBold),
        subtitle: Tr(subtitle, style: _small),
        value: value,
        activeTrackColor: C.blue,
        onChanged: (v) => setState(() => onChanged(v)),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Tr('Assistant access')),
      body: ListView(children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: Tr(
              'Connect an assistant over MCP and ask it things like “why has my bench stalled?”',
              style: _body),
        ),
        const SectionTitle('It can read'),
        _toggle('Workouts and lifts', 'Every set, with weight and reps', lifts,
            (v) => lifts = v),
        _toggle('Body', 'Your profile, weight and waist', body,
            (v) => body = v),
        _toggle('Food', 'What you ate and your meal plan', food,
            (v) => food = v),
        const SectionTitle('It can change'),
        _toggle('Workouts', 'Create and edit workouts for you', plan,
            (v) => plan = v),
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 28, 20, 8),
          child: FilledButton(
              onPressed: null, child: Tr('Connect an assistant')),
        ),
        const Padding(
          padding: _gutter,
          child: Tr(
              'Connecting isn’t built yet. Until then, export your data and paste it into a chat.',
              style: _small),
        ),
      ]),
    );
  }
}
