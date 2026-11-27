import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Only ViewModels dispatch: nothing else holds the mediator.
///
/// Handlers and middlewares never dispatch — handler-to-handler dispatch
/// hides the dependency graph from constructor signatures and re-enters the
/// middleware chain. `chassis_builder` rejects a mediator in a handler's
/// own constructor, and that is all it can see: a middleware holding one,
/// or a service that holds the mediator and is injected into a handler,
/// dispatches just the same.
///
/// Outside `test/`:
///
/// - flags an instance field or a constructor parameter typed as a mediator
///   (a `Mediator` subtype, or a type from a generated `.chassis.dart`
///   library) in any class that is neither a ViewModel — whose own rule,
///   `chassis_no_raw_dispatch_in_view_model`, and `{super.mediator}` seam
///   apply — nor a mediator itself;
/// - flags a method call on a mediator inside a handler or a
///   `MediatorMiddleware`, however the mediator got there.
class ChassisNoMediatorDependency extends AnalysisRule {
  ChassisNoMediatorDependency()
    : super(
        name: 'chassis_no_mediator_dependency',
        description:
            'Only ViewModels dispatch: no other class holds the mediator, '
            'and handlers and middlewares never call it.',
      );

  static const LintCode code = LintCode(
    'chassis_no_mediator_dependency',
    '{0}: only ViewModels dispatch.',
    correctionMessage:
        'Handlers and middlewares never dispatch, directly or through a '
        'service. Model the flow as one command whose handler composes the '
        'repositories it needs, and share logic through a service that does '
        'not hold the mediator.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    final visitor = _Visitor(this, context);
    registry.addClassDeclaration(this, visitor);
    registry.addMethodInvocation(this, visitor);
  }
}

class _Visitor(
  final ChassisNoMediatorDependency rule,
  final RuleContext context,
) extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (context.isInTestDirectory) return;
    final fragment = node.declaredFragment;
    if (fragment == null) return;
    final element = fragment.element;
    if (isViewModelClass(element) || isMediatorType(element.thisType)) return;

    // Each dependency is reported once, where it is written: a field
    // declared in the body at the field (the `this.` parameter filling it is
    // skipped), anything else at the constructor parameter — including a
    // primary-constructor declaring parameter, which is its own field.
    for (final field in fragment.fields) {
      final declared = field.element;
      if (declared.isStatic || !declared.isOriginDeclaration) continue;
      if (!isMediatorType(declared.type)) continue;
      _reportHeld(field.nameOffset, field.name);
    }
    for (final constructor in fragment.constructors) {
      for (final parameter in constructor.formalParameters) {
        final declared = parameter.element;
        if (declared is FieldFormalParameterElement && !declared.isDeclaring) {
          continue;
        }
        if (!isMediatorType(declared.type)) continue;
        _reportHeld(parameter.nameOffset, parameter.name);
      }
    }
  }

  void _reportHeld(int? offset, String? name) {
    if (offset == null || name == null) return;
    rule.reportAtOffset(
      offset,
      name.length,
      arguments: ['`$name` hands this class a mediator'],
    );
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (context.isInTestDirectory) return;
    if (!isMediatorType(node.realTarget?.staticType)) return;

    final element = node
        .thisOrAncestorOfType<ClassDeclaration>()
        ?.declaredFragment
        ?.element;
    if (element == null) return;
    // ViewModels and widgets have their own rules for this very node.
    if (isViewModelClass(element) || isWidgetOrStateClass(element)) return;

    final String role;
    if (handlerInterfacesOf(element).isNotEmpty) {
      role = 'A handler';
    } else if (isMiddlewareClass(element)) {
      role = 'A middleware';
    } else {
      return;
    }
    rule.reportAtNode(node, arguments: ['$role calls the mediator']);
  }
}
