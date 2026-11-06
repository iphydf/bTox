import 'dart:convert';

import 'package:btox/db/database.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/pages/chat_details_page.dart';
import 'package:btox/providers/database.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/setting.dart';
import 'package:btox/widgets/circle_identicon.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toxcore/tox.dart' hide Connection, UserStatus;

import 'mocks/settle.dart';
import 'mocks/test_app.dart';

final _self = PublicKey(Uint8List(32)..fillRange(0, 32, 1));
final _bob = PublicKey(Uint8List(32)..fillRange(0, 32, 2));
final _carol = PublicKey(Uint8List(32)..fillRange(0, 32, 3));
final _ann = PublicKey(Uint8List(32)..fillRange(0, 32, 7));
final _abe = PublicKey(Uint8List(32)..fillRange(0, 32, 8));
final _selfInGroup = PublicKey(Uint8List(32)..fillRange(0, 32, 5));
final _homeDevice = PublicKey(Uint8List(32)..fillRange(0, 32, 6));
final _group = GroupChat(GroupChatId(Uint8List(32)..fillRange(0, 32, 4)));

/// Build chained events in [graph] from [contents] at the given timestamps.
List<(EventId, SyncEvent, Uint8List)> _events(
  GraphId graph,
  List<(int, EventContent)> contents,
) {
  final events = <(EventId, SyncEvent, Uint8List)>[];
  for (final (time, content) in contents) {
    final event = SyncEvent(
      graph: graph,
      author: _self,
      parents: [?events.lastOrNull?.$1],
      rank: events.length,
      time: time,
      content: content,
    );
    final bytes = event.encode();
    events.add((EventId.of(bytes), event, bytes));
  }
  return events;
}

Future<Id<Profiles>> _account(
  Database db,
  List<EventContent> contents, {
  ToxAddress? home,
}) async {
  final id = await db.addProfile(
    ProfilesCompanion.insert(
      signedIn: const Value(true),
      home: Value(home),
      settings: ProfileSettings(nickname: 'iphy', statusMessage: ''),
      secretKey: SecretKey(Uint8List(32)),
      publicKey: _self,
      nospam: ToxAddressNospam(0),
    ),
  );
  await db.addSyncEvents(
    id,
    _events(GraphId.account(home?.publicKey ?? _self), [
      for (final (i, content) in contents.indexed) (1700000000000 + i, content),
    ]),
  );
  return id;
}

Future<void> _show(WidgetTester tester, Database db, ChatRef chat) =>
    tester.pumpWidget(
      testApp(
        ChatDetailsPage(chat: chat),
        overrides: [databaseProvider.overrideWith((ref) => db)],
      ),
    );

Finder _menuOf(String member) => find.descendant(
  of: find.widgetWithText(ListTile, member),
  matching: find.byTooltip('Show menu'),
);

Future<void> _close(WidgetTester tester, Database db) async {
  await tester.pumpWidget(const SizedBox());
  await settle(tester);
  await tester.runAsync(db.close);
}

void main() {
  testWidgets("a group's details say who is in it", (tester) async {
    final db = Database(NativeDatabase.memory());
    Fact member(PublicKey pk, FactValue value) =>
        (Subject.peer(_group, pk), value);
    final profile = (await tester.runAsync(() async {
      final id = await _account(db, [
        for (final value in [
          const FactValue.name('Tox'),
          const FactValue.joined(true),
          const FactValue.topic('Talk about Tox'),
          const FactValue.role(Role.moderator),
          const FactValue.selfName('iphy'),
          FactValue.selfKey(_selfInGroup),
        ])
          FactContent(subject: Subject.chat(_group), value: value),
      ], home: ToxAddress.of(_homeDevice, ToxAddressNospam(0)));
      await db.updateLiveFacts(id, [
        (const Subject.account(), const FactValue.connection(Connection.udp)),
        member(_bob, const FactValue.name('Bob')),
        member(_bob, const FactValue.role(Role.user)),
        member(_bob, const FactValue.status(UserStatus.away)),
        member(_carol, const FactValue.name('Carol')),
        member(_carol, const FactValue.role(Role.founder)),
        // Omit Ann's role to simulate a peer with an unknown role.
        member(_ann, const FactValue.name('Ann')),
        member(_abe, const FactValue.name('Abe')),
        member(_abe, const FactValue.role(Role.observer)),
      ], all: true);
      return id;
    }))!;

    await _show(tester, db, ChatRef(profile, _group.graph));
    await settle(
      tester,
      until: () => find.text('5 people').evaluate().isNotEmpty,
    );
    expect(find.text('Tox'), findsOneWidget);
    expect(find.text('Talk about Tox'), findsOneWidget);
    expect(find.text('You, Moderator'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is CircleIdenticon && w.bytes == _selfInGroup,
      ),
      findsOneWidget,
    );
    // Moderators can change an unlocked topic and moderate users or observers,
    // but cannot edit group settings.
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Abe'), 100);
    // By role, then name.
    final order = [
      for (final name in ['Carol', 'Ann', 'Bob', 'Abe'])
        tester.getTopLeft(find.text(name)).dy,
    ];
    expect(order, [...order]..sort());
    expect(find.text('Founder'), findsOneWidget);
    expect(find.text('Away'), findsOneWidget);
    await tester.tap(_menuOf('Carol'));
    await tester.pumpAndSettle();
    expect(find.text('Message privately'), findsOneWidget);
    expect(find.text('Remove from group'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await tester.tap(_menuOf('Bob'));
    await tester.pumpAndSettle();
    expect(find.text('Make observer (can only read)'), findsOneWidget);
    expect(find.text('Make moderator'), findsNothing);
    expect(find.text('Remove from group'), findsOneWidget);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Mute notifications'), 100);
    expect(find.text('Group settings'), findsNothing);
    await tester.scrollUntilVisible(find.text('Leave chat'), 100);
    expect(find.text('Leave chat'), findsOneWidget);

    // Tox only knows the current members when running.
    await tester.runAsync(() => db.clearLiveFacts(profile));
    await settle(tester, until: () => find.text('Bob').evaluate().isEmpty);
    expect(
      find.text("Who is here shows while the account's home device is online"),
      findsOneWidget,
    );

    await _close(tester, db);
  });

  testWidgets("a group's founder changes its settings and members", (
    tester,
  ) async {
    final db = Database(NativeDatabase.memory());
    final profile = (await tester.runAsync(() async {
      final id = await _account(db, [
        for (final value in [
          const FactValue.name('Tox'),
          const FactValue.joined(true),
          const FactValue.role(Role.founder),
          const FactValue.privacy(Privacy.public),
        ])
          FactContent(subject: Subject.chat(_group), value: value),
      ]);
      await db.updateLiveFacts(id, [
        (Subject.peer(_group, _bob), const FactValue.name('Bob')),
        (Subject.peer(_group, _bob), const FactValue.role(Role.moderator)),
      ]);
      return id;
    }))!;
    Future<List<EventContent>> wanted() async => [
      for (final intent in (await tester.runAsync(
        () => db.select(db.intents).get(),
      ))!)
        intent.content,
    ];

    await _show(tester, db, ChatRef(profile, _group.graph));
    await settle(tester, until: () => find.text('Bob').evaluate().isNotEmpty);
    await tester.tap(_menuOf('Bob'));
    await tester.pumpAndSettle();
    expect(find.text('Make moderator'), findsNothing);
    await tester.tap(find.text('Remove from group'));
    await settle(tester);
    await tester.tap(find.text('Remove'));
    await settle(tester);
    expect(await wanted(), [
      Wish(
        subject: Subject.peer(_group, _bob),
        value: const FactValue.present(false),
      ),
    ]);

    await tester.pumpAndSettle();
    await tester.tap(find.text('Topic'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), ' All about Tox ');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(
      (await wanted()).last,
      Wish(
        subject: Subject.chat(_group),
        value: const FactValue.topic('All about Tox'),
      ),
    );

    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Private group'), 100);
    await tester.pumpAndSettle();
    expect(find.text('Anyone with its chat ID can join'), findsOneWidget);
    await tester.tap(find.text('Private group'));
    await settle(tester);
    expect(
      (await wanted()).last,
      Wish(
        subject: Subject.chat(_group),
        value: const FactValue.privacy(Privacy.private),
      ),
    );

    await _close(tester, db);
  });

  testWidgets('a group on this Tox says who is in it', (tester) async {
    final db = Database(NativeDatabase.memory());
    final profile = (await tester.runAsync(() async {
      final id = await _account(db, [
        for (final value in [
          const FactValue.name('Tox'),
          const FactValue.joined(true),
        ])
          FactContent(subject: Subject.chat(_group), value: value),
      ]);
      await db.updateLiveFacts(id, [
        (Subject.peer(_group, _bob), const FactValue.name('Bob')),
      ]);
      return id;
    }))!;

    await _show(tester, db, ChatRef(profile, _group.graph));
    await settle(tester, until: () => find.text('Bob').evaluate().isNotEmpty);
    expect(
      find.text("Who is here shows while the account's home device is online"),
      findsNothing,
    );
    // Public groups should display the chat ID so others can join.
    await tester.scrollUntilVisible(find.text('Chat ID'), 100);
    expect(find.text(_group.id.toJson()), findsOneWidget);

    await _close(tester, db);
  });

  testWidgets('a group page shows a few people first, and leaves for good', (
    tester,
  ) async {
    final db = Database(NativeDatabase.memory());
    final profile = (await tester.runAsync(() async {
      final id = await _account(db, [
        for (final value in const [
          FactValue.name('Tox'),
          FactValue.joined(true),
          FactValue.privacy(Privacy.private),
        ])
          FactContent(subject: Subject.chat(_group), value: value),
        SettingContent(
          scope: Scope.conversation(_group.graph),
          setting: const Kept(Setting.mute(mentions: true)),
        ),
      ]);
      await db.updateLiveFacts(id, [
        for (var i = 1; i <= 6; i++)
          (
            Subject.peer(_group, PublicKey(Uint8List(32)..[0] = i)),
            FactValue.name('Peer $i'),
          ),
      ]);
      return id;
    }))!;
    Future<List<EventContent>> wanted() async => [
      for (final intent in await db.select(db.intents).get()) intent.content,
    ];

    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                ChatDetailsPage.route(ChatRef(profile, _group.graph)),
              ),
              child: const Text('Chats'),
            ),
          ),
        ),
        overrides: [databaseProvider.overrideWith((ref) => db)],
      ),
    );
    await tester.tap(find.text('Chats'));
    await settle(
      tester,
      until: () => find.text('7 people').evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('See all 7'), 100);
    await tester.pumpAndSettle();
    expect(find.text('Peer 6'), findsNothing);
    await tester.tap(find.text('See all 7'));
    await tester.pumpAndSettle();
    expect(find.text('Peer 6'), findsOneWidget);

    final mentions = find.text('Still notify me of mentions');
    await tester.scrollUntilVisible(mentions, 100);
    await tester.pumpAndSettle();
    await tester.tap(mentions);
    await settle(tester, until: () async => (await wanted()).isNotEmpty);
    expect(await tester.runAsync(wanted), [
      SettingContent(
        scope: Scope.conversation(_group.graph),
        setting: const Kept(Setting.mute(mentions: false)),
      ),
    ]);

    await tester.scrollUntilVisible(find.text('Leave chat'), 100);
    await tester.pumpAndSettle();
    // Private groups without a relay bot don't need these.
    expect(find.text('Chat ID'), findsNothing);
    expect(find.text('Names from a relay bot'), findsNothing);
    await tester.tap(find.text('Leave chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Leave'));
    await settle(
      tester,
      until: () => find.byType(ChatDetailsPage).evaluate().isEmpty,
    );
    expect(find.text('Left "Tox"'), findsOneWidget);

    await _close(tester, db);
  });

  testWidgets('the names a relay bot relayed show with it, recent first', (
    tester,
  ) async {
    final db = Database(NativeDatabase.memory());
    final profile = (await tester.runAsync(() async {
      final id = await _account(db, [
        FactContent(
          subject: Subject.chat(_group),
          value: const FactValue.joined(true),
        ),
        RelayBot(chat: _group, bot: _bob, relays: true),
      ]);
      await db.addSyncEvents(
        id,
        _events(_group.graph, [
          for (final (time, text) in [
            (1700000000000, '<Eve> hi'),
            (DateTime.now().millisecondsSinceEpoch, '<Dan> yo'),
          ])
            (
              time,
              Received(
                from: _bob,
                sender: 'relay',
                message: utf8.encode(text),
                kind: MessageType.normal,
              ),
            ),
        ]),
      );
      await db.updateLiveFacts(id, [
        (const Subject.account(), const FactValue.connection(Connection.udp)),
        (Subject.peer(_group, _bob), const FactValue.name('relay')),
      ], all: true);
      return id;
    }))!;

    await _show(tester, db, ChatRef(profile, _group.graph));
    await settle(
      tester,
      until: () => find.text('Seen through relay').evaluate().isNotEmpty,
    );
    expect(find.text('Dan'), findsOneWidget);
    expect(find.text('Eve'), findsNothing);
    await tester.scrollUntilVisible(find.text('Show 1 more'), 100);
    await tester.ensureVisible(find.text('Show 1 more'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show 1 more'));
    await tester.pump();
    expect(find.text('Eve'), findsOneWidget);

    // From history, when the bot is gone.
    await tester.runAsync(() => db.clearLiveFacts(profile));
    await settle(tester, until: () => find.text('relay').evaluate().isEmpty);
    expect(find.text('Seen through relay'), findsOneWidget);
    expect(find.text('Dan'), findsOneWidget);

    await _close(tester, db);
  });

  testWidgets("a friend's details say how they are", (tester) async {
    final db = Database(NativeDatabase.memory());
    final profile = (await tester.runAsync(() async {
      final id = await _account(db, [
        WantFriend(pk: _bob),
        FactContent(
          subject: Subject.friend(_bob),
          value: const FactValue.name('Bob'),
        ),
        FactContent(
          subject: Subject.friend(_bob),
          value: const FactValue.statusMessage('Out for lunch'),
        ),
      ]);
      await db.updateLiveFacts(id, [
        (Subject.friend(_bob), const FactValue.connection(Connection.udp)),
        (Subject.friend(_bob), const FactValue.status(UserStatus.busy)),
      ]);
      return id;
    }))!;

    await _show(tester, db, ChatRef(profile, GraphId.friend(_self, _bob)));
    await settle(tester, until: () => find.text('Bob').evaluate().isNotEmpty);
    expect(find.text('Out for lunch'), findsOneWidget);
    expect(find.text('Busy'), findsOneWidget);

    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text']);
        }
        return null;
      },
    );
    await tester.tap(find.byTooltip('Copy'));
    await tester.pump();
    expect(copied, [_bob.toJson()]);
    expect(find.text('Public key copied'), findsOneWidget);
    expect(find.text('Remove friend'), findsOneWidget);
    expect(find.text('Leave chat'), findsNothing);

    await _close(tester, db);
  });
}
