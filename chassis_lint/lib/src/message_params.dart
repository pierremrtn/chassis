import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// A message's `params` cover its fields, with values that compare by
/// value.
///
/// `params` is a message's identity (`==`/`hashCode` are derived from the
/// runtime type plus `params`), its `toString`, and what logging and
/// telemetry record. It defaults to an empty map, so a message that carries
/// fields and never overrides it compares equal to every other instance of
/// its class — `GetUserQuery('1') == GetUserQuery('2')` — and a test
/// asserting on `TestMediator.dispatchedCommands` passes for the wrong
/// message.
///
/// On every concrete `Command`/`Query` subclass:
///
/// - a message with input fields — its own, or inherited from a
///   user-written intermediate — must override `params` somewhere between
///   itself and the chassis base classes;
/// - a `params` getter declared in the class must name every input field
///   the class declares. A field counts as covered as soon as its name
///   appears in the getter (`'tags': tags.join(',')` covers `tags`);
/// - the values of a `params` map literal must have value equality. A value
///   whose type inherits `==` from `Object` (a class without `==`), or a
///   function, is compared by identity: two messages carrying equal data
///   would not be equal. `List`, `Set`, and `Map` are compared element by
///   element and judged through their type arguments, records through
///   their fields; `bool`, enums, `Object`, and `dynamic` are left alone.
///
/// Input fields are the non-static stored fields set through a constructor:
/// declared in the class body, or by a primary-constructor declaring
/// parameter. A field initialized at its declaration is a derived value,
/// not an input, and is left alone.
///
/// A `params` inherited from an intermediate is trusted for the fields that
/// intermediate declares, and is not re-checked on the subclass.
class ChassisMessageParams extends AnalysisRule {
  ChassisMessageParams()
    : super(
        name: 'chassis_message_params',
        description:
            'A message with fields overrides params, and params names '
            'every field with a value that has value equality.',
      );

  static const LintCode code = LintCode(
    'chassis_message_params',
    'A message {0}.',
    correctionMessage:
        'Return every field from `params`, as values with value equality — '
        'see docs/02_business_logic.md. A deliberate omission (a secret '
        'that must not be logged) is silenced with '
        '`// ignore: chassis_lint/chassis_message_params`.',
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

class _Visitor(final ChassisMessageParams rule) extends SimpleAstVisitor<void> {
  static const _params = 'params';

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (node.abstractKeyword != null || node.sealedKeyword != null) return;
    final element = classElementOf(node);
    if (element == null || !isMessageClass(element)) return;

    final declared = _declaredParamsGetter(node);
    if (declared != null) {
      final referenced = _IdentifierNames();
      declared.body.accept(referenced);
      final omitted = [
        for (final name in _inputFieldNames(element))
          if (!referenced.names.contains(name)) '`$name`',
      ];
      if (omitted.isNotEmpty) {
        rule.reportAtToken(
          declared.name,
          arguments: [
            'leaves ${omitted.join(', ')} out of `params`: instances that '
                'differ only there compare equal',
          ],
        );
      }
      for (final value in _mapLiteralValues(declared)) {
        final byIdentity = identityComparedTypeIn(value.staticType);
        if (byIdentity == null) continue;
        rule.reportAtNode(
          value,
          arguments: [
            'puts a `${byIdentity.getDisplayString()}` in `params`, which '
                '`==` compares by identity: two messages carrying equal '
                'values would not be equal. Give the type `==`/`hashCode`, '
                'or expose its identifying fields instead',
          ],
        );
      }
      return;
    }

    if (_overridesParams(element) || !_hasInputFields(element)) return;
    rule.reportAtToken(
      node.namePart.typeName,
      arguments: [
        'with fields must override `params`: until it does, every instance '
            'compares equal and logs as a bare type name',
      ],
    );
  }

  /// The `params` getter written in [node]'s own body, if any.
  static MethodDeclaration? _declaredParamsGetter(ClassDeclaration node) {
    for (final member in membersOf(node)) {
      if (member is MethodDeclaration &&
          member.isGetter &&
          !member.isStatic &&
          member.name.lexeme == _params) {
        return member;
      }
    }
    return null;
  }

  /// The value expressions of the map literal [getter] returns — from an
  /// expression body or a lone `return` — including the ones nested in
  /// collection `if`/`for`. Empty when the getter builds its map otherwise.
  static List<Expression> _mapLiteralValues(MethodDeclaration getter) {
    final body = getter.body;
    final returned = switch (body) {
      ExpressionFunctionBody() => body.expression,
      BlockFunctionBody(
        block: Block(statements: [final ReturnStatement only]),
      ) =>
        only.expression,
      _ => null,
    };
    final literal = returned?.unParenthesized;
    if (literal is! SetOrMapLiteral) return const [];

    final values = <Expression>[];
    void collect(CollectionElement element) {
      switch (element) {
        case MapLiteralEntry():
          values.add(element.value);
        case IfElement():
          collect(element.thenElement);
          if (element.elseElement case final orElse?) collect(orElse);
        case ForElement():
          collect(element.body);
        default:
          break; // spreads and bare expressions say nothing per entry.
      }
    }

    literal.elements.forEach(collect);
    return values;
  }

  /// Whether the `params` [element] resolves to is declared by user code —
  /// in [element] itself (possibly as a field) or in an intermediate —
  /// rather than inherited from chassis's base classes.
  static bool _overridesParams(InterfaceElement element) {
    final getter = element.lookUpGetter(
      name: _params,
      library: element.library,
    );
    return getter != null && !isDeclaredInChassis(getter.enclosingElement);
  }

  /// Whether [element], or a user-written class or mixin it inherits storage
  /// from, declares an input field.
  static bool _hasInputFields(InterfaceElement element) {
    InterfaceElement? current = element;
    while (current != null && !isDeclaredInChassis(current)) {
      if (_inputFieldNames(current).isNotEmpty) return true;
      for (final mixin in current.mixins) {
        if (_inputFieldNames(mixin.element).isNotEmpty) return true;
      }
      current = current.supertype?.element;
    }
    return false;
  }

  /// The names of the input fields [element] declares: non-static stored
  /// fields — from the class body or a primary-constructor declaring
  /// parameter — that are not initialized at their declaration.
  ///
  /// The synthetic fields the analyzer induces from getters (`params`
  /// itself) are not storage and are skipped, as is a `params` overridden
  /// with a field.
  static List<String> _inputFieldNames(InterfaceElement element) => [
    for (final field in element.fields)
      if (!field.isStatic &&
          !field.isAbstract &&
          !field.isExternal &&
          (field.isOriginDeclaration ||
              field.isOriginDeclaringFormalParameter) &&
          !field.hasInitializer &&
          field.name != _params)
        ?field.name,
  ];
}

/// Collects the name of every identifier under the visited node.
class _IdentifierNames extends RecursiveAstVisitor<void> {
  final Set<String> names = {};

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    names.add(node.name);
  }
}
