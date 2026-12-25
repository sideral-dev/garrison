import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/generate_api.dart';

/// A small contract with every construct the generator supports.
String _spec({String schemas = '', String paths = ''}) =>
    '''
openapi: 3.1.0
security:
  - session: []
paths:
  /v1/things:
    get:
      operationId: listThings
      summary: List things
    post:
      operationId: createThing
      security: []
$paths
components:
  schemas:
    Color:
      type: string
      description: A colour.
      enum: [red, dark_blue]
    Name:
      type: string
    Thing:
      type: object
      description: |
        A thing.
        With two lines.
      additionalProperties: false
      required: [id, color, tags, createdAt]
      properties:
        id:
          type: string
          description: The identifier.
        color:
          \$ref: "#/components/schemas/Color"
        name:
          \$ref: "#/components/schemas/Name"
        count:
          type: integer
        ratio:
          type: number
        done:
          type: boolean
        tags:
          type: array
          items:
            type: string
        parts:
          type: array
          items:
            \$ref: "#/components/schemas/Thing"
        createdAt:
          type: string
          format: date-time
$schemas
''';

void main() {
  test('the committed file is what the generator makes from the spec', () {
    expect(
      File(outputPath).readAsStringSync(),
      generate(File(specPath).readAsStringSync()),
      reason: 'run `make generate`',
    );
  });

  group('generated code', () {
    final code = generate(_spec());

    test('operations carry method, path and whether they need a session', () {
      expect(
        code,
        contains("listThings('GET', '/v1/things', needsSession: true)"),
      );
      expect(
        code,
        contains("createThing('POST', '/v1/things', needsSession: false)"),
      );
      expect(code, contains('/// List things.'));
    });

    test('a string enum keeps its wire values under Dart names', () {
      expect(code, contains('/// A colour.\nenum const Color('));
      expect(code, contains("red('red'),\n  darkBlue('dark_blue')"));
      expect(code, contains('static Color? tryParse(Object? value)'));
    });

    test('an object becomes a class with typed, documented fields', () {
      expect(
        code,
        contains(
          '/// A thing.\n/// With two lines.\nfinal class const Thing({',
        ),
      );
      expect(
        code,
        contains('  /// The identifier.\n  required final String id,'),
      );
      expect(code, contains('  required final Color color,'));
      // A named string is a plain string with a name for readers.
      expect(code, contains('  final String? name,'));
      expect(code, contains('  final int? count,'));
      expect(code, contains('  final double? ratio,'));
      expect(code, contains('  final bool? done,'));
      expect(code, contains('  required final List<String> tags,'));
      expect(code, contains('  final List<Thing>? parts,'));
      expect(code, contains('  required final DateTime createdAt,'));
      expect(code, contains('typedef Name = String;'));
    });

    test('optional properties are left out of the JSON when absent', () {
      expect(code, contains("'count': ?count,"));
      expect(code, contains("'tags': tags,"));
      expect(
        code,
        contains(
          "if (parts case final value?) 'parts': "
          '[for (final item in value) item.toJson()],',
        ),
      );
    });

    test('lists of objects are read with a tear-off', () {
      expect(code, contains("_list(value, 'Thing.parts', Thing.fromJson)"));
    });
  });

  group('the generator stops on what it does not support', () {
    for (final (name, spec) in [
      (
        'oneOf',
        _spec(
          schemas: '''
    Either:
      oneOf:
        - type: string
''',
        ),
      ),
      (
        'a nullable type list',
        _spec(
          schemas: '''
    Maybe:
      type: object
      additionalProperties: false
      properties:
        value:
          type: [string, "null"]
''',
        ),
      ),
      (
        'an open object',
        _spec(
          schemas: '''
    Open:
      type: object
      properties:
        value:
          type: string
''',
        ),
      ),
      (
        'a reference outside the schemas',
        _spec(
          schemas: '''
    Far:
      type: object
      additionalProperties: false
      properties:
        value:
          \$ref: "other.yaml#/Thing"
''',
        ),
      ),
      (
        'a reference to nothing',
        _spec(
          schemas: '''
    Lost:
      type: object
      additionalProperties: false
      properties:
        value:
          \$ref: "#/components/schemas/Missing"
''',
        ),
      ),
      (
        'a required property that is not declared',
        _spec(
          schemas: '''
    Bad:
      type: object
      additionalProperties: false
      required: [ghost]
      properties:
        value:
          type: string
''',
        ),
      ),
      (
        'a path parameter',
        _spec(
          paths: '''
  /v1/things/{id}:
    get:
      operationId: getThing
''',
        ),
      ),
      (
        'an operation without an ID',
        _spec(
          paths: '''
  /v1/other:
    get:
      summary: Nameless
''',
        ),
      ),
      ('a spec that is not a map', '- a\n- b\n'),
    ]) {
      test(name, () => expect(() => generate(spec), throwsFormatException));
    }
  });
}
