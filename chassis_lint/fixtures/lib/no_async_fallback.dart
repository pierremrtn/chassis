// Fixtures for `chassis_no_async_fallback`.
//
// `valueOrNull ?? fallback` erases the loading and error states Async<T>
// exists to keep apart — switch on the sealed cases instead.

import 'package:chassis/chassis.dart';

class CartState {
  const CartState(this.items);

  final Async<List<String>> items;
}

// BAD: property-access form.
// expect_lint: chassis_no_async_fallback
List<String> badItems(CartState state) => state.items.valueOrNull ?? const [];

// BAD: prefixed-identifier form.
// expect_lint: chassis_no_async_fallback
int badCount(Async<int> count) => count.valueOrNull ?? 0;

// GOOD: valueOrNull without a fallback keeps the null visible.
int? maybeCount(Async<int> count) => count.valueOrNull;

// GOOD: ?? on a plain nullable is fine.
String title(String? maybe) => maybe ?? 'untitled';
