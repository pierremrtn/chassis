import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// ViewModels never talk to a mediator directly.
///
/// Flags mediator-typed instance fields declared in a `ViewModel` subclass,
/// and any method invocation on a mediator-typed target inside one. Raw
/// dispatch bypasses `RunPolicy`, the `Async` lifecycle, and the event
/// buffer — the inherited `run()`/`read()`/`watch()` are the only sanctioned
/// paths. (The widget-side twin is `chassis_no_dispatch_in_widget`.)
class ChassisNoRawDispatchInViewModel extends AnalysisRule {
  ChassisNoRawDispatchInViewModel()
    : super(
        name: 'chassis_no_raw_dispatch_in_view_model',
        description:
            'ViewModels dispatch with the inherited '
            'run()/read()/watch(), never through a mediator they hold.',
      );

  static const LintCode code = LintCode(
    'chassis_no_raw_dispatch_in_view_model',
    'Raw mediator use in a ViewModel bypasses RunPolicy and the Async '
        'lifecycle.',
    correctionMessage:
        'Dispatch the message with the inherited run()/read()/watch() and '
        'drop the mediator field.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    final visitor = _Visitor(this);
    registry.addMethodInvocation(this, visitor);
    registry.addFieldDeclaration(this, visitor);
  }
}

class _Visitor(final ChassisNoRawDispatchInViewModel rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!isMediatorType(node.realTarget?.staticType)) return;
    if (!isInViewModelClass(node)) return;
    rule.reportAtNode(node);
  }

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (node.isStatic) return;
    if (!isInViewModelClass(node)) return;
    for (final variable in node.fields.variables) {
      final element = variable.declaredFragment?.element;
      if (element == null || !isMediatorType(element.type)) continue;
      rule.reportAtNode(variable);
    }
  }
}
