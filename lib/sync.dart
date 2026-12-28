// The Firebase side of partner linking: signing in, invite codes, and the shared
// meal plan and meals. Nothing is stored there until someone links a partner.
//
// Who may read and change what is decided by firestore.rules.

import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

// Not secrets: every web app ships these. The rules are what protect the data.
const _options = FirebaseOptions(
  apiKey: 'AIzaSyDq9fNEqCaAQdmLDEFDdlHB_7WWolKzeO4',
  authDomain: 'workout-1b581.firebaseapp.com',
  projectId: 'workout-1b581',
  storageBucket: 'workout-1b581.firebasestorage.app',
  messagingSenderId: '1072763408455',
  appId: '1:1072763408455:web:1f239718f3b070a62ee162',
);

/// No 0, O, 1, I or L, so a code can be read out loud.
const _codeLetters = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

String cleanCode(String typed) =>
    typed.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');

/// Something that went wrong, in words to show on screen.
class CloudProblem implements Exception {
  const CloudProblem(this.message);
  final String message;
}

/// The English text for an error. The app translates it.
String problemText(Object error) {
  if (error is CloudProblem) return error.message;
  final code = error is FirebaseException ? error.code : '';
  return switch (code) {
    'permission-denied' =>
      'The database refused this. Check that its rules are published.',
    'operation-not-allowed' || 'admin-restricted-operation' =>
      'This way of signing in isn’t turned on in Firebase.',
    'email-already-in-use' => 'That email already has an account. Sign in.',
    'invalid-email' => 'That doesn’t look like an email address.',
    'weak-password' => 'Use a password of at least 6 characters.',
    'invalid-credential' ||
    'wrong-password' ||
    'user-not-found' =>
      'The email or password is wrong.',
    'too-many-requests' => 'Too many tries. Wait a while and try again.',
    _ => 'Couldn’t connect. Check your internet and try again.',
  };
}

typedef Household = ({List<String> members, Map<String, String> names});

class Cloud {
  Future<void>? _starting;
  FirebaseApp? _firebase;
  FirebaseAuth? _signIn;
  FirebaseAuth get _auth => _signIn!;
  late FirebaseFirestore _db;

  Future<void> ready() async {
    try {
      await (_starting ??= _start());
    } catch (_) {
      _starting = null; // so the next try starts over
      rethrow;
    }
  }

  Future<void> _start() async {
    _firebase ??= await Firebase.initializeApp(options: _options)
        .timeout(const Duration(seconds: 20));
    _signIn = FirebaseAuth.instanceFor(app: _firebase!);
    _db = FirebaseFirestore.instanceFor(app: _firebase!);
    // Changes made offline are kept and sent later.
    _db.settings = const Settings(persistenceEnabled: true);
    await _auth.authStateChanges().first;
  }

  // Signing in. These need [ready] first.

  String? get uid => _signIn?.currentUser?.uid;
  String? get email => _signIn?.currentUser?.email;

  /// Signs in without an account, unless already signed in.
  Future<String> signIn() async {
    await ready();
    final user =
        _auth.currentUser ?? (await _auth.signInAnonymously()).user!;
    return user.uid;
  }

  /// Gives the account an email and password, so it can be got back later.
  Future<void> saveAccount(String email, String password) async {
    await signIn();
    await _auth.currentUser!.linkWithCredential(
        EmailAuthProvider.credential(email: email, password: password));
    await _auth.currentUser!.reload();
  }

  Future<String> signInWithEmail(String email, String password) async {
    await ready();
    final result = await _auth.signInWithEmailAndPassword(
        email: email, password: password);
    return result.user!.uid;
  }

  Future<void> resetPassword(String email) async {
    await ready();
    await _auth.sendPasswordResetEmail(email: email);
  }

  // Households

  DocumentReference<Map<String, dynamic>> _home(String id) =>
      _db.collection('households').doc(id);
  CollectionReference<Map<String, dynamic>> _plan(String id) =>
      _home(id).collection('plan');
  CollectionReference<Map<String, dynamic>> _meals(String id) =>
      _home(id).collection('meals');

  static const _server = GetOptions(source: Source.server);
  static const _wait = Duration(seconds: 20);

  Future<String?> findHousehold() async {
    final found = await _db
        .collection('households')
        .where('members', arrayContains: uid)
        .limit(1)
        .get(_server);
    return found.docs.isEmpty ? null : found.docs.first.id;
  }

  Future<String> create(String name) async {
    final me = await signIn();
    final home = _db.collection('households').doc();
    await home.set({
      'members': [me],
      'names': {me: name},
      'createdAt': FieldValue.serverTimestamp(),
    }).timeout(_wait);
    return home.id;
  }

  /// A code that lets one person join, for a day.
  Future<String> invite(String household) async {
    final me = await signIn();
    final random = Random.secure();
    final code = List.generate(
        8, (_) => _codeLetters[random.nextInt(_codeLetters.length)]).join();
    await _db.collection('invites').doc(code).set({
      'household': household,
      'createdBy': me,
      'expiresAt': Timestamp.fromDate(
          DateTime.now().add(const Duration(hours: 24))),
    }).timeout(_wait);
    return code;
  }

  Future<String> join(String typed, String name) async {
    const refused = CloudProblem(
        'That code doesn’t work. It may be mistyped, used or expired.');
    final me = await signIn();
    final code = cleanCode(typed);
    if (code.length != 8) throw refused;
    final invite = _db.collection('invites').doc(code);
    final found = await invite.get(_server).timeout(_wait);
    final household = found.data()?['household'] as String?;
    if (household == null) throw refused;
    final batch = _db.batch()
      ..update(_home(household), {
        'members': FieldValue.arrayUnion([me]),
        'names.$me': name,
        'invite': code,
      })
      ..delete(invite);
    try {
      await batch.commit().timeout(_wait);
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') throw refused;
      rethrow;
    }
    return household;
  }

  /// Takes your amounts out of the shared plan and leaves. The last one out
  /// deletes everything.
  Future<void> leave(String household) async {
    final me = uid!;
    final home = await _home(household).get(_server).timeout(_wait);
    final members = List<String>.from(home.data()?['members'] ?? const []);
    if (!members.contains(me)) return;
    final last = members.length <= 1;
    final entries = await _plan(household).get(_server).timeout(_wait);
    for (var i = 0; i < entries.docs.length; i += 400) {
      final batch = _db.batch();
      for (final doc in entries.docs.skip(i).take(400)) {
        final portions = Map<String, dynamic>.from(doc.data()['portions'] ?? {});
        if (last || portions.keys.every((k) => k == me)) {
          batch.delete(doc.reference);
        } else if (portions.containsKey(me)) {
          batch.update(doc.reference, {'portions.$me': FieldValue.delete()});
        }
      }
      await batch.commit().timeout(_wait);
    }
    if (last) {
      final meals = await _meals(household).get(_server).timeout(_wait);
      for (final doc in meals.docs) {
        await doc.reference.delete().timeout(_wait);
      }
      await _home(household).delete().timeout(_wait);
    } else {
      await _home(household).update({
        'members': FieldValue.arrayRemove([me]),
        'names.$me': FieldValue.delete(),
      }).timeout(_wait);
    }
  }

  Future<void> setName(String household, String name) =>
      _home(household).update({'names.$uid': name});

  // Listening. Only what the server has confirmed comes through: offline, the
  // copy saved on the phone is the one to trust.

  Stream<Household> household(String id) => _home(id)
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.isFromCache)
      .map((s) => (
            members: List<String>.from(s.data()?['members'] ?? const []),
            names: Map<String, String>.from(s.data()?['names'] ?? const {}),
          ));

  Stream<Map<String, Map<String, dynamic>>> plan(String id) => _plan(id)
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.isFromCache)
      .map((s) => {for (final d in s.docs) d.id: d.data()});

  Stream<Map<String, Map<String, dynamic>>> meals(String id) => _meals(id)
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.isFromCache)
      .map((s) => {for (final d in s.docs) d.id: d.data()});

  // Changing the plan and meals. Offline, these finish only once back online.

  Future<void> saveMeal(
          String household, String id, Map<String, Object?> data) =>
      _meals(household).doc(id).set(data);

  Future<void> removeMeal(String household, String id) =>
      _meals(household).doc(id).delete();

  // Merged: after linking again this phone may re-send a meal you both had, and
  // that mustn't wipe your partner's amount.
  Future<void> addEntry(
          String household, String id, Map<String, Object?> data) =>
      _plan(household).doc(id).set(data, SetOptions(merge: true));

  Future<void> changeEntry(
          String household, String id, Map<String, Object?> changes) =>
      _plan(household).doc(id).update(changes);

  Future<void> removeEntry(String household, String id) =>
      _plan(household).doc(id).delete();
}
