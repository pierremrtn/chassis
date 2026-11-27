import 'package:chassis/chassis.dart';
import 'package:test/test.dart';

// --- Fixtures ---

final class GetGreetingQuery(final String name) extends ReadQuery<String> {
  @override
  Map<String, Object?> get params => {'name': name};
}

class GetGreetingHandler implements ReadHandler<GetGreetingQuery, String> {
  @override
  Future<String> read(GetGreetingQuery query) async => 'Hello ${query.name}';
}

final class WatchCounterQuery() extends WatchQuery<int>;

class WatchCounterQueryHandler implements WatchHandler<WatchCounterQuery, int> {
  @override
  Stream<int> watch(WatchCounterQuery query) => Stream.fromIterable([1, 2, 3]);
}

final class IncrementCommand(final int by) extends Command<int> {
  @override
  Map<String, Object?> get params => {'by': by};
}

class IncrementHandler implements CommandHandler<IncrementCommand, int> {
  int total = 0;

  @override
  Future<int> run(IncrementCommand command) async => total += command.by;
}

sealed class UserQuery extends ReadQuery<String> {}

final class UserQueryA() extends UserQuery;

final class UserQueryB() extends UserQuery;

class UserQueryAHandler implements ReadHandler<UserQueryA, String> {
  @override
  Future<String> read(UserQueryA query) async => 'Hello A';
}

class UserQueryBHandler implements ReadHandler<UserQueryB, String> {
  @override
  Future<String> read(UserQueryB query) async => 'Hello B';
}

void main() {
  group('Mediator dispatch', () {
    test('read dispatches to the registered ReadHandler', () async {
      final mediator = Mediator()..registerQueryHandler(GetGreetingHandler());

      expect(await mediator.read(GetGreetingQuery('World')), 'Hello World');
    });

    test('watch dispatches to the registered WatchHandler', () async {
      final mediator = Mediator()
        ..registerQueryHandler(WatchCounterQueryHandler());

      expect(await mediator.watch(WatchCounterQuery()).toList(), [1, 2, 3]);
    });

    test('run dispatches to the registered CommandHandler', () async {
      final handler = IncrementHandler();
      final mediator = Mediator()..registerCommandHandler(handler);

      expect(await mediator.run(IncrementCommand(2)), 2);
      expect(await mediator.run(IncrementCommand(3)), 5);
      expect(handler.total, 5);
    });

    test('sibling query types dispatch to their own handlers', () async {
      final mediator = Mediator()
        ..registerQueryHandler(UserQueryAHandler())
        ..registerQueryHandler(UserQueryBHandler());

      expect(await mediator.read(UserQueryA()), 'Hello A');
      expect(await mediator.read(UserQueryB()), 'Hello B');
    });
  });

  group('Mediator unregistered handlers', () {
    test('read throws HandlerNotRegisteredError', () {
      final mediator = Mediator();

      expect(
        () => mediator.read(GetGreetingQuery('x')),
        throwsA(
          isA<HandlerNotRegisteredError>().having(
            (e) => e.toString(),
            'message',
            allOf(
              contains('GetGreetingQuery'),
              contains('read'),
              contains('registerQueryHandler'),
              contains('@chassisHandler'),
            ),
          ),
        ),
      );
    });

    test('watch throws HandlerNotRegisteredError', () {
      final mediator = Mediator();

      expect(
        () => mediator.watch(WatchCounterQuery()),
        throwsA(isA<HandlerNotRegisteredError>()),
      );
    });

    test('run throws HandlerNotRegisteredError', () {
      final mediator = Mediator();

      expect(
        () => mediator.run(IncrementCommand(1)),
        throwsA(
          isA<HandlerNotRegisteredError>().having(
            (e) => e.toString(),
            'message',
            contains('registerCommandHandler'),
          ),
        ),
      );
    });
  });

  group('Mediator failures arrive through the future', () {
    test('an unregistered run or read returns a failed future, with or '
        'without middlewares', () async {
      for (final mediator in [
        Mediator(),
        Mediator()..addMiddleware(_PassThroughMiddleware()),
      ]) {
        final run = mediator.run(IncrementCommand(1));
        final read = mediator.read(GetGreetingQuery('x'));

        await expectLater(run, throwsA(isA<HandlerNotRegisteredError>()));
        await expectLater(read, throwsA(isA<HandlerNotRegisteredError>()));
      }
    });

    test(
      'a handler throwing before it returns a future fails the future',
      () async {
        final mediator = Mediator()
          ..registerCommandHandler(_SyncThrowingHandler());

        final future = mediator.run(_SyncThrowingCommand());

        await expectLater(future, throwsA(isA<StateError>()));
      },
    );
  });

  group('Mediator duplicate registration', () {
    test('duplicate ReadHandler throws DuplicateHandlerError', () {
      final mediator = Mediator()..registerQueryHandler(GetGreetingHandler());

      expect(
        () => mediator.registerQueryHandler(GetGreetingHandler()),
        throwsA(
          isA<DuplicateHandlerError>().having(
            (e) => e.toString(),
            'message',
            allOf(contains('GetGreetingQuery'), contains('GetGreetingHandler')),
          ),
        ),
      );
    });

    test('duplicate WatchHandler throws DuplicateHandlerError', () {
      final mediator = Mediator()
        ..registerQueryHandler(WatchCounterQueryHandler());

      expect(
        () => mediator.registerQueryHandler(WatchCounterQueryHandler()),
        throwsA(isA<DuplicateHandlerError>()),
      );
    });

    test('duplicate CommandHandler throws DuplicateHandlerError', () {
      final mediator = Mediator()..registerCommandHandler(IncrementHandler());

      expect(
        () => mediator.registerCommandHandler(IncrementHandler()),
        throwsA(isA<DuplicateHandlerError>()),
      );
    });
  });

  group('hasHandlerAvailableFor', () {
    test('reports registered and unregistered types', () {
      final mediator = Mediator()
        ..registerQueryHandler(GetGreetingHandler())
        ..registerCommandHandler(IncrementHandler());

      expect(mediator.hasHandlerAvailableFor<GetGreetingQuery>(), isTrue);
      expect(mediator.hasHandlerAvailableFor<IncrementCommand>(), isTrue);
      expect(mediator.hasHandlerAvailableFor<WatchCounterQuery>(), isFalse);
    });
  });

  group('registrations', () {
    test('snapshots every registered message with its handler and kind', () {
      final mediator = Mediator()
        ..registerQueryHandler(GetGreetingHandler())
        ..registerQueryHandler(WatchCounterQueryHandler())
        ..registerCommandHandler(IncrementHandler());

      expect(mediator.registrations.map((r) => r.toString()), [
        'HandlerRegistration(IncrementCommand → IncrementHandler, command)',
        'HandlerRegistration(GetGreetingQuery → GetGreetingHandler, read)',
        'HandlerRegistration(WatchCounterQuery → WatchCounterQueryHandler, '
            'watch)',
      ]);
    });

    test('is empty on a bare mediator and is a copy', () {
      final mediator = Mediator();
      expect(mediator.registrations, isEmpty);
      mediator.registrations.add(
        const HandlerRegistration(
          messageType: IncrementCommand,
          handlerType: IncrementHandler,
          kind: HandlerKind.command,
        ),
      );
      expect(mediator.registrations, isEmpty);
    });
  });

  group('Mediator abstract registration keys', () {
    test('registering under an abstract query type throws '
        'AbstractMessageTypeError', () {
      final mediator = Mediator();

      expect(
        () => mediator.registerQueryHandler<ReadQuery<String>, String>(
          GetGreetingHandler(),
        ),
        throwsA(
          isA<AbstractMessageTypeError>()
              .having((e) => e.requestType, 'requestType', ReadQuery<String>)
              .having(
                (e) => e.toString(),
                'toString',
                allOf(contains('concrete'), contains('ReadQuery<String>')),
              ),
        ),
      );
      expect(
        () => mediator.registerQueryHandler<WatchQuery<int>, int>(
          WatchCounterQueryHandler(),
        ),
        throwsA(isA<AbstractMessageTypeError>()),
      );
      expect(
        () => mediator.registerQueryHandler<Query<String>, String>(
          GetGreetingHandler(),
        ),
        throwsA(isA<AbstractMessageTypeError>()),
      );
    });

    test('registering under the abstract Command type throws '
        'AbstractMessageTypeError', () {
      final mediator = Mediator();

      expect(
        () => mediator.registerCommandHandler<Command<int>, int>(
          IncrementHandler(),
        ),
        throwsA(
          isA<AbstractMessageTypeError>().having(
            (e) => e.toString(),
            'toString',
            contains('Command<int>'),
          ),
        ),
      );
    });

    test('an upcast handler variable is rejected at registration', () {
      // The realistic trigger: inference falls back to the variable's static
      // type, so the handler would be keyed by the abstract type and every
      // dispatch would throw HandlerNotRegisteredError.
      final QueryHandler<ReadQuery<String>, String> upcast =
          GetGreetingHandler();
      final mediator = Mediator();

      expect(
        () => mediator.registerQueryHandler(upcast),
        throwsA(isA<AbstractMessageTypeError>()),
      );
    });
  });

  group('message equality', () {
    test('same type and equal params are the same operation', () {
      expect(IncrementCommand(2), IncrementCommand(2));
      expect(IncrementCommand(2).hashCode, IncrementCommand(2).hashCode);
      expect(GetGreetingQuery('Ada'), GetGreetingQuery('Ada'));
      expect(
        GetGreetingQuery('Ada').hashCode,
        GetGreetingQuery('Ada').hashCode,
      );
    });

    test('collection params are compared element by element', () {
      _TagCommand build() => _TagCommand(
        tags: ['a', 'b'],
        owners: {'x', 'y'},
        weights: {
          'a': [1, 2],
        },
      );

      expect(build(), build());
      expect(build().hashCode, build().hashCode);
      // Same elements, another order: a list differs, a set does not.
      expect(
        build(),
        isNot(
          _TagCommand(
            tags: ['b', 'a'],
            owners: {'x', 'y'},
            weights: {
              'a': [1, 2],
            },
          ),
        ),
      );
      expect(
        build(),
        _TagCommand(
          tags: ['a', 'b'],
          owners: {'y', 'x'},
          weights: {
            'a': [1, 2],
          },
        ),
      );
      // A difference nested in a map's list value is seen.
      expect(
        build(),
        isNot(
          _TagCommand(
            tags: ['a', 'b'],
            owners: {'x', 'y'},
            weights: {
              'a': [1, 3],
            },
          ),
        ),
      );
    });

    test('a set of collections is compared by content', () {
      expect(
        _NestedSetQuery({
          [1, 2],
          [3],
        }),
        _NestedSetQuery({
          [3],
          [1, 2],
        }),
      );
      expect(
        _NestedSetQuery({
          [1, 2],
        }),
        isNot(
          _NestedSetQuery({
            [1, 4],
          }),
        ),
      );
    });

    test('different params are different operations', () {
      expect(IncrementCommand(2), isNot(IncrementCommand(3)));
      expect(GetGreetingQuery('Ada'), isNot(GetGreetingQuery('Bob')));
    });

    test('different types with identical params are different operations', () {
      expect(UserQueryA(), isNot(UserQueryB()));
    });

    test('messages without params are equal by type alone', () {
      expect(WatchCounterQuery(), WatchCounterQuery());
      expect(WatchCounterQuery().hashCode, WatchCounterQuery().hashCode);
    });
  });

  group('params and toString', () {
    test('command toString includes params', () {
      expect(IncrementCommand(4).toString(), 'IncrementCommand{by: 4}');
    });

    test('query toString includes params', () {
      expect(GetGreetingQuery('Ada').toString(), 'GetGreetingQuery{name: Ada}');
    });

    test('params default to empty', () {
      expect(WatchCounterQuery().params, isEmpty);
      expect(WatchCounterQuery().toString(), 'WatchCounterQuery');
    });
  });
}

class _PassThroughMiddleware extends MediatorMiddleware {}

final class _SyncThrowingCommand() extends Command<int>;

/// Not `async`: the throw happens before any future exists.
class _SyncThrowingHandler
    implements CommandHandler<_SyncThrowingCommand, int> {
  @override
  Future<int> run(_SyncThrowingCommand command) => throw StateError('sync');
}

final class _TagCommand({
  required final List<String> tags,
  required final Set<String> owners,
  required final Map<String, List<int>> weights,
}) extends Command<void> {
  @override
  Map<String, Object?> get params => {
    'tags': tags,
    'owners': owners,
    'weights': weights,
  };
}

final class _NestedSetQuery(final Set<List<int>> groups)
    extends ReadQuery<int> {
  @override
  Map<String, Object?> get params => {'groups': groups};
}
