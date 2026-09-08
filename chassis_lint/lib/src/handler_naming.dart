import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Handlers are named after their message, plus `Handler`.
///
/// On every `@chassisHandler` class implementing exactly one handler
/// interface: the class name must be `<MessageName>Handler`. Renaming a
/// handler must never ripple anywhere — the name is derived, not chosen.
/// Classes implementing several handler interfaces are left to
/// chassis_builder's own diagnostics.
class ChassisHandlerNaming extends AnalysisRule {
  ChassisHandlerNaming()
    : super(
        name: 'chassis_handler_naming',
        description:
            'Handlers are named <MessageName>Handler — derived from the '
            'message, never chosen.',
      );

  static const LintCode code = LintCode(
    'chassis_handler_naming',
    '{0} handles {1} and must be named {2}.',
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

class _Visitor(final ChassisHandlerNaming rule) extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (!hasChassisHandlerAnnotation(node)) return;
    final element = classElementOf(node);
    final name = element?.name;
    if (element == null || name == null) return;

    final interfaces = handlerInterfacesOf(element);
    if (interfaces.length != 1) return;
    final messageType = interfaces.single.typeArguments.firstOrNull;
    if (messageType is! InterfaceType) return;
    final messageName = messageType.element.name;
    if (messageName == null) return;

    final expected = '${messageName}Handler';
    if (name == expected) return;
    rule.reportAtNode(node.namePart, arguments: [name, messageName, expected]);
  }
}
