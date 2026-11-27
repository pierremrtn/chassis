// Fixtures for `chassis_no_mediator_dependency`.
//
// Only ViewModels dispatch. Outside test/, no other class holds a mediator
// (a field or a constructor parameter), and a handler or a middleware never
// calls one — however it got there. chassis_builder only sees a mediator in
// a handler's own constructor.

import 'package:chassis/chassis.dart';

import 'app.chassis.dart';
import 'messages.dart';

// BAD: a service holding the mediator — injected into a handler, it lets
// the handler dispatch without the builder noticing.
// expect_lint: chassis_no_mediator_dependency
class SyncService(final Mediator _mediator) {
  Future<String> synchronize() => _mediator.run(SaveTodoCommand('sync'));
}

// BAD: the classic form — the field is reported once, the `this.` parameter
// that fills it is not reported again.
class LegacySyncService {
  LegacySyncService(this.mediator);

  // expect_lint: chassis_no_mediator_dependency
  final Mediator mediator;
}

// BAD: a constructor parameter that is not stored still makes the class
// depend on the mediator; generated mediator types count too.
class Warmup {
  // expect_lint: chassis_no_mediator_dependency
  Warmup(GeneratedAppMediator mediator) : ready = mediator.run('warmup');

  final Future<Object?> ready;
}

// BAD: a middleware holding the mediator, and dispatching through it.
class RefreshAfterSaveMiddleware(
  // expect_lint: chassis_no_mediator_dependency
  final Mediator _mediator,
) extends MediatorMiddleware {
  @override
  Future<R> onRun<R>(
    Command<R> command,
    NextRun<R> next, {
    DispatchContext? context,
  }) async {
    final result = await next(command);
    // expect_lint: chassis_no_mediator_dependency
    await _mediator.read(LoadTodosQuery());
    return result;
  }
}

// BAD: a handler reaching the mediator through a service it was given.
@chassisHandler
class LoadTodosQueryHandler(final MediatorLocator _locator)
    implements ReadHandler<LoadTodosQuery, List<String>> {
  @override
  Future<List<String>> read(LoadTodosQuery query) async {
    // expect_lint: chassis_no_mediator_dependency
    await _locator.current.run(SaveTodoCommand('audit'));
    return const [];
  }
}

// GOOD in itself: exposing a mediator is not holding one — the call above
// is what gets reported.
abstract interface class MediatorLocator {
  Mediator get current;
}

// GOOD: a mediator is a mediator — subclasses may take one to wrap.
class ScopedMediator(final Mediator parent) extends Mediator;

// GOOD: a middleware that observes and forwards.
class TimingMiddleware extends MediatorMiddleware {
  @override
  Future<R> onRun<R>(
    Command<R> command,
    NextRun<R> next, {
    DispatchContext? context,
  }) => next(command);
}

// GOOD: a function taking the mediator is the composition root's business
// (see also bootstrap.dart).
void addMiddlewares(Mediator mediator) =>
    mediator.addMiddleware(TimingMiddleware());
