import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Failure events carry the error object, never a string.
///
/// Inside the `onError:` callback of a ViewModel dispatch, flags
/// `error.toString()` and `'$error'` on the callback's error parameter:
/// stringifying destroys the pattern-matching that error rendering relies
/// on. Send the domain error object (or a dedicated event type) instead.
class ChassisNoStringifiedError extends AnalysisRule {
  ChassisNoStringifiedError()
    : super(
        name: 'chassis_no_stringified_error',
        description:
            'onError callbacks propagate the error object — '
            'stringifying kills pattern-matching.',
      );

  static const LintCode code = LintCode(
    'chassis_no_stringified_error',
    'Stringifying the error kills the pattern-matching error rendering '
        'relies on.',
    correctionMessage:
        'Carry the error object (or a dedicated event type) in the event.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const _dispatchMethods = {'run', 'read', 'watch'};

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodInvocation(this, _Visitor(this));
  }

  /// Whether [node] resolves to a `ViewModel` dispatch method.
  static bool isViewModelDispatch(MethodInvocation node) {
    if (!_dispatchMethods.contains(node.methodName.name)) return false;
    final element = node.methodName.element;
    if (element is! ExecutableElement) return false;
    final enclosing = element.enclosingElement;
    return enclosing is InterfaceElement && isViewModelClass(enclosing);
  }
}

class _Visitor(final ChassisNoStringifiedError rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!ChassisNoStringifiedError.isViewModelDispatch(node)) return;

    for (final argument in node.argumentList.arguments) {
      if (argument is! NamedArgument) continue;
      if (argument.name.lexeme != 'onError') continue;
      final callback = argument.argumentExpression.unParenthesized;
      if (callback is! FunctionExpression) continue;
      final parameters = callback.parameters?.parameters;
      final errorName = parameters == null || parameters.isEmpty
          ? null
          : parameters.first.name?.lexeme;
      if (errorName == null) continue;
      callback.body.accept(_ErrorUseWalker(rule, errorName));
    }
  }
}

/// Reports `toString()` calls and string interpolations on the identifier
/// named [errorName] anywhere below the visited node.
class _ErrorUseWalker(
  final ChassisNoStringifiedError rule,
  final String errorName,
) extends RecursiveAstVisitor<void> {
  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.realTarget;
    if (node.methodName.name == 'toString' &&
        target is SimpleIdentifier &&
        target.name == errorName) {
      rule.reportAtNode(node);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInterpolationExpression(InterpolationExpression node) {
    final expression = node.expression.unParenthesized;
    if (expression is SimpleIdentifier && expression.name == errorName) {
      rule.reportAtNode(node);
    }
    super.visitInterpolationExpression(node);
  }
}
