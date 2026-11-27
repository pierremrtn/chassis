import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// An optimistic run that can overlap another names what it writes.
///
/// Runs pending on one key share one rollback record, and the default key
/// is the message class. Two optimistic runs of the same command for
/// different arguments — a favorite toggled on two articles — then roll
/// back to each other's data when one fails.
///
/// Flags a ViewModel `run()`/`read()` with an `optimistic:` argument, no
/// `key:`, a message built with arguments, and a policy that lets runs
/// overlap: none given (concurrent by default), or `RunPolicy.concurrent`,
/// `.restartable`, or `.sequential`. `RunPolicy.droppable` is fine — a
/// second call never dispatches while the first is pending — and a policy
/// the rule cannot read (a variable) is left alone.
class ChassisOptimisticKey extends AnalysisRule {
  ChassisOptimisticKey()
    : super(
        name: 'chassis_optimistic_key',
        description:
            'An optimistic run that can overlap another on its key must '
            'name what it writes.',
      );

  static const LintCode code = LintCode(
    'chassis_optimistic_key',
    'This optimistic {0}() shares the default key of its message class: '
        'overlapping runs for different arguments roll back to each '
        "other's data.",
    correctionMessage:
        'Pass a key that identifies what the run writes '
        '(`key: (ToggleTodoCommand, id)`), or use `RunPolicy.droppable()`.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodInvocation(this, _Visitor(this));
  }
}

class _Visitor(final ChassisOptimisticKey rule) extends SimpleAstVisitor<void> {
  static const _dispatchMethods = {'run', 'read'};

  /// The `RunPolicy` constructors under which two runs can be pending on
  /// one key at the same time.
  static const _overlappingPolicies = {
    'concurrent',
    'restartable',
    'sequential',
  };

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!isViewModelDispatch(node, _dispatchMethods)) return;

    final optimistic = namedArgumentOf(node, 'optimistic');
    if (optimistic == null || optimistic.argumentExpression is NullLiteral) {
      return;
    }
    if (namedArgumentOf(node, 'key') != null) return;

    // A message built without arguments has one instance: every run of it
    // writes the same data, which is what sharing a key means.
    final message = firstPositionalArgumentOf(node);
    if (message is! InstanceCreationExpression ||
        message.argumentList.arguments.isEmpty) {
      return;
    }

    final policy = namedArgumentOf(node, 'policy');
    if (policy != null &&
        !_overlappingPolicies.contains(
          _runPolicyConstructor(policy.argumentExpression),
        )) {
      return;
    }

    rule.reportAtNode(node.methodName, arguments: [node.methodName.name]);
  }

  /// The name of the `RunPolicy` constructor [policy] invokes, or `null`
  /// when [policy] is anything else (a variable, a conditional, ...).
  static String? _runPolicyConstructor(Expression policy) {
    final expression = policy.unParenthesized;
    final constructor = switch (expression) {
      InstanceCreationExpression() => expression.constructorName.element,
      DotShorthandConstructorInvocation() => expression.element,
      _ => null,
    };
    if (constructor == null) return null;
    final enclosing = constructor.enclosingElement;
    if (!isRunPolicyClass(enclosing)) return null;
    return constructor.name;
  }
}
