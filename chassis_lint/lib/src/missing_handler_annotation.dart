import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Handler-shaped classes must carry `@chassisHandler`.
///
/// Flags every concrete class implementing `CommandHandler`, `ReadHandler`
/// or `WatchHandler` without the annotation: the generator silently skips
/// it, and the failure surfaces later as the message-side "no handler"
/// build error (or a runtime `HandlerNotRegisteredError` under manual
/// wiring). This rule names the cause at the right declaration.
class ChassisMissingHandlerAnnotation extends AnalysisRule {
  ChassisMissingHandlerAnnotation()
    : super(
        name: 'chassis_missing_handler_annotation',
        description:
            'Classes implementing a handler interface carry '
            '@chassisHandler so the generator registers them.',
      );

  static const LintCode code = LintCode(
    'chassis_missing_handler_annotation',
    '{0} implements {1} but is not annotated @chassisHandler: the generator '
        'will not register it.',
    correctionMessage: 'Add @chassisHandler and rerun build_runner.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addClassDeclaration(this, _Visitor(this));
  }
}

class _Visitor(final ChassisMissingHandlerAnnotation rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (node.abstractKeyword != null || node.sealedKeyword != null) return;
    if (hasChassisHandlerAnnotation(node)) return;
    final element = classElementOf(node);
    final name = element?.name;
    if (element == null || name == null) return;

    final interfaces = handlerInterfacesOf(element);
    if (interfaces.isEmpty) return;
    rule.reportAtNode(
      node.namePart,
      arguments: [name, interfaces.first.element.name ?? 'a handler interface'],
    );
  }
}
