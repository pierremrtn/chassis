import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Message names follow the house patterns.
///
/// Concrete `Command` subclasses end in `Command`
/// (`[Verb][Resource]Command`), concrete `ReadQuery` subclasses end in
/// `Query` (`[Get/Find][Resource]Query`), and concrete `WatchQuery`
/// subclasses match `Watch[Resource]Query`. Abstract and sealed
/// intermediates are exempt.
class ChassisMessageNaming extends AnalysisRule {
  ChassisMessageNaming()
    : super(
        name: 'chassis_message_naming',
        description:
            'Message names follow the [Verb][Resource]Command / '
            '[Get/Find][Resource]Query / Watch[Resource]Query patterns.',
      );

  static const LintCode code = LintCode(
    'chassis_message_naming',
    '{0} must follow the {1} naming pattern.',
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

class _Visitor(final ChassisMessageNaming rule) extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (node.abstractKeyword != null || node.sealedKeyword != null) return;
    final element = classElementOf(node);
    final name = element?.name;
    if (element == null || name == null) return;

    final String? pattern;
    if (isCommandClass(element)) {
      pattern = name.endsWith('Command') ? null : '[Verb][Resource]Command';
    } else if (isWatchQueryClass(element)) {
      pattern = name.startsWith('Watch') && name.endsWith('Query')
          ? null
          : 'Watch[Resource]Query';
    } else if (isReadQueryClass(element)) {
      pattern = name.endsWith('Query') ? null : '[Get/Find][Resource]Query';
    } else {
      pattern = null;
    }
    if (pattern == null) return;

    rule.reportAtNode(node.namePart, arguments: [name, pattern]);
  }
}
