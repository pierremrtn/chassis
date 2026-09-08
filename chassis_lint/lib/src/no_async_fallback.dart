import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Never collapse an `Async<T>` into a default value.
///
/// Flags `x.valueOrNull ?? fallback` where `x` is an `Async<T>`: the
/// fallback erases the distinction between "loading", "error", and "the
/// value happens to equal the fallback" — the exact states `Async` exists
/// to keep apart. Render by switching on the sealed cases instead
/// (`previous:` carries the last data through loading and error).
class ChassisNoAsyncFallback extends AnalysisRule {
  ChassisNoAsyncFallback()
    : super(
        name: 'chassis_no_async_fallback',
        description:
            'Render Async<T> by switching on its cases, never with '
            'valueOrNull ?? fallback.',
      );

  static const LintCode code = LintCode(
    'chassis_no_async_fallback',
    'valueOrNull ?? fallback erases the loading and error states.',
    correctionMessage:
        'Switch on the sealed Async cases (previous: carries the last '
        'data) — see docs/04_ui_integration.md.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addBinaryExpression(this, _Visitor(this));
  }
}

class _Visitor(final ChassisNoAsyncFallback rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (node.operator.lexeme != '??') return;

    final left = node.leftOperand.unParenthesized;
    final (String? property, Expression? target) = switch (left) {
      PropertyAccess(:final propertyName, :final realTarget) => (
        propertyName.name,
        realTarget,
      ),
      PrefixedIdentifier(:final identifier, :final prefix) => (
        identifier.name,
        prefix,
      ),
      _ => (null, null),
    };
    if (property != 'valueOrNull') return;
    if (!isAsyncType(target?.staticType)) return;

    rule.reportAtNode(node);
  }
}
