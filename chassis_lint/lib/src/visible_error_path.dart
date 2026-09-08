import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// E1 — `run()`/`read()` on a ViewModel must make failures visible.
///
/// The callback contract is additive: `onState` fires for every transition
/// (loading, data, error) and `onSuccess`/`onError` are conveniences on top.
/// A dispatch whose named arguments include neither `onState` nor `onError`
/// covers the success path only — its failures land nowhere.
///
/// `watch()` is not checked here: it has its own runtime assert.
class ChassisVisibleErrorPath extends AnalysisRule {
  ChassisVisibleErrorPath()
    : super(
        name: 'chassis_visible_error_path',
        description:
            'run()/read() on a ViewModel must cover the error '
            'path with onState or onError.',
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
  static const _dispatchMethods = {'run', 'read'};
  static const _errorVisibleArguments = {'onState', 'onError'};

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    if (!_dispatchMethods.contains(name)) return;

    // The resolved method must be ViewModel.run/read (or an override in a
    // ViewModel subclass) — this covers both the implicit-this dispatch
    // inside a ViewModel and an explicit `someViewModel.run(...)`, while
    // ignoring unrelated `run`/`read` methods (e.g. Mediator.run).
    final element = node.methodName.element;
    if (element is! ExecutableElement) return;
    final enclosing = element.enclosingElement;
    if (enclosing is! InterfaceElement) return;
    if (!isViewModelClass(enclosing)) return;

    final namedArguments = node.argumentList.arguments
        .whereType<NamedArgument>()
        .map((argument) => argument.name.lexeme);
    if (namedArguments.any(_errorVisibleArguments.contains)) return;

    rule.reportAtNode(node, arguments: [name]);
  }
}
