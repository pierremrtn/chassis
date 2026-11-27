import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// E1 — `run()`/`read()`/`watch()` on a ViewModel must make failures
/// visible.
///
/// The callback contract is additive: `onState` fires for every transition
/// (loading, data, error) and `onSuccess`/`onData`/`onError` are
/// conveniences on top. A dispatch whose named arguments include neither
/// `onState` nor `onError` covers the success path only — its failures land
/// nowhere. For `watch()` that is every error of the stream: the runtime
/// assert only checks that *some* callback was given, so
/// `watch(query, onData: ...)` passes it and drops them silently.
class ChassisVisibleErrorPath extends AnalysisRule {
  ChassisVisibleErrorPath()
    : super(
        name: 'chassis_visible_error_path',
        description:
            'run()/read()/watch() on a ViewModel must cover the '
            'error path with onState or onError.',
      );

  static const LintCode code = LintCode(
    'chassis_visible_error_path',
    '{0}() without onState or onError: failures are invisible.',
    correctionMessage:
        'Add onError (or onState) — see docs/error_management.md.',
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

class _Visitor(final ChassisVisibleErrorPath rule)
    extends SimpleAstVisitor<void> {
  static const _dispatchMethods = {'run', 'read', 'watch'};
  static const _errorVisibleArguments = {'onState', 'onError'};

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    if (!isViewModelDispatch(node, _dispatchMethods)) return;

    final namedArguments = node.argumentList.arguments
        .whereType<NamedArgument>()
        .map((argument) => argument.name.lexeme);
    if (namedArguments.any(_errorVisibleArguments.contains)) return;

    rule.reportAtNode(node, arguments: [name]);
  }
}
