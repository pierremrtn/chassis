// Fixtures for `chassis_no_repository_in_view_model`.
//
// ViewModels never hold repositories (detected by the `*Repository` naming
// convention): data access belongs to handlers.

import 'package:chassis_flutter/chassis_flutter.dart';

import 'messages.dart';

class TodoRepository {
  Future<List<String>> fetchAll() async => const [];
}

// BAD: a repository field in a ViewModel.
class RepoFieldViewModel extends ViewModel<int, Object> {
  RepoFieldViewModel(this._repository, {super.mediator}) : super(0);

  // expect_lint: chassis_no_repository_in_view_model
  final TodoRepository _repository;

  void warm() => _repository.fetchAll();

  void load() => read(LoadTodosQuery(), onState: (_) => setState(state + 1));
}

// BAD: a plain repository constructor parameter.
class RepoParamViewModel extends ViewModel<int, Object> {
  RepoParamViewModel(
    // expect_lint: chassis_no_repository_in_view_model
    TodoRepository repository, {
    super.mediator,
  }) : super(0);
}

// GOOD: services and handlers hold repositories.
class TodoWarmupService {
  TodoWarmupService(this._repository);

  final TodoRepository _repository;

  Future<List<String>> reload() => _repository.fetchAll();
}
