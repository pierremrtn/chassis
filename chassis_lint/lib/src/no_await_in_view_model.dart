import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// E2 — ViewModels are await-free.
///
/// Flags every `await` expression, and every `async`/`async*` modifier on a
/// method, inside instance members of a class whose supertype chain includes
/// chassis_flutter's `ViewModel`. Platform async belongs in the widget;
/// multi-step logic belongs in a handler.
class ChassisNoAwaitInViewModel extends AnalysisRule {
  ChassisNoAwaitInViewModel()
    : super(
        name: 'chassis_no_await_in_view_model',
        description:
            'ViewModels are await-free: they dispatch messages '
            'and hold UI state, nothing else.',
      );

  static const LintCode code = LintCode(
    'chassis_no_await_in_view_model',
    'ViewModels dispatch messages; move platform interactions to the widget '
        'and multi-step logic into a handler.',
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
    registry.addAwaitExpression(this, visitor);
    registry.addMethodDeclaration(this, visitor);
  }
}

class _Visitor(final ChassisNoAwaitInViewModel rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitAwaitExpression(AwaitExpression node) {
    if (!_isInInstanceMemberOfViewModel(node)) return;
    rule.reportAtToken(node.awaitKeyword);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.isStatic) return;
    final keyword = node.body.keyword;
    if (keyword == null || !node.body.isAsynchronous) return;
    final classDeclaration = node.thisOrAncestorOfType<ClassDeclaration>();
    if (classDeclaration == null) return;
    if (!_isViewModelDeclaration(classDeclaration)) return;
    rule.reportAtToken(keyword);
  }

  /// Whether [node] sits inside an instance member (method, getter, setter,
  /// or field initializer — including closures nested in them) of a class
  /// extending `ViewModel`.
  static bool _isInInstanceMemberOfViewModel(AstNode node) {
    // Walk up to the class member that contains the node. (Members hang off
    // the class's `ClassBody`, not the `ClassDeclaration` itself.)
    AstNode? member = node;
    while (member != null && member is! ClassMember) {
      member = member.parent;
    }
    if (member == null) return false;

    final isStatic = switch (member) {
      MethodDeclaration(:final isStatic) => isStatic,
      FieldDeclaration(:final isStatic) => isStatic,
      _ => false,
    };
    if (isStatic) return false;

    final classDeclaration = member.thisOrAncestorOfType<ClassDeclaration>();
    if (classDeclaration == null) return false;
    return _isViewModelDeclaration(classDeclaration);
  }

  static bool _isViewModelDeclaration(ClassDeclaration node) {
    final element = node.declaredFragment?.element;
    if (element == null) return false;
    return isViewModelClass(element);
  }
}
