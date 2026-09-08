// Fixtures for `chassis_provider_value_with_view_model`.
//
// A ViewModel is a Listenable: provider's debugCheckInvalidValueType throws
// on Provider<VM>.value at the first pump. ViewModelProvider<VM>.value is
// the sanctioned form (widget tests included).

import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:flutter/widgets.dart';

class CounterViewModel extends ViewModel<int, Object> {
  CounterViewModel({super.mediator}) : super(0);
}

// BAD: throws at runtime.
Widget bad(CounterViewModel viewModel, Widget child) =>
    // expect_lint: chassis_provider_value_with_view_model
    Provider<CounterViewModel>.value(value: viewModel, child: child);

// GOOD: the chassis provider.
Widget good(CounterViewModel viewModel, Widget child) =>
    ViewModelProvider<CounterViewModel>.value(value: viewModel, child: child);

// GOOD: Provider.value with a plain (non-Listenable) service.
Widget alsoGood(String title, Widget child) =>
    Provider<String>.value(value: title, child: child);
