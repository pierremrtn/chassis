// Fixtures for `chassis_no_manual_subscription_in_view_model`.
//
// ViewModels never call Stream.listen: watch() owns the subscription
// lifecycle (keyed replacement, epoch invalidation, disposal).

import 'package:chassis_flutter/chassis_flutter.dart';

import 'messages.dart';

class TickerViewModel extends ViewModel<int, Object> {
  TickerViewModel({super.mediator}) : super(0);

  void start() {
    // expect_lint: chassis_no_manual_subscription_in_view_model
    Stream<int>.periodic(const Duration(seconds: 1), (i) => i).listen((_) {});
  }

  // GOOD: the sanctioned path.
  void watchAll() =>
      watch(WatchTodosQuery(), onState: (_) => setState(state + 1));
}

// GOOD: repositories manage their own subscriptions.
class TickRepository {
  void bind(Stream<int> source) {
    source.listen((_) {});
  }
}
