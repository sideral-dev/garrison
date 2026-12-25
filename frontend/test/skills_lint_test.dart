import 'package:flutter_test/flutter_test.dart';
import 'package:skills_lint/skills_lint.dart';

/// Every agent skill of the repo is valid: the repo's own skills in `/.agents/skills`
/// and the official Flutter, Dart and package skills in `frontend/.agents/skills`.
/// `skills_lint.yaml` lists the directories and the rules.
void main() {
  test('skills pass skills_lint', () async {
    final config = await ConfigParser.loadConfig();
    expect(
      config.parsingErrors,
      isEmpty,
      reason: 'Fix the skills_lint.yaml errors listed in this failure.',
    );
    expect(
      config.directoryConfigs,
      isNotEmpty,
      reason: 'skills_lint.yaml must list at least one skills directory.',
    );

    // Quiet: only errors and warnings are printed.
    final passed = await validateSkills(config: config, quiet: true);

    expect(
      passed,
      isTrue,
      reason:
          'skills_lint found errors. Run `dart run skills_lint` in frontend/ '
          'to see them.',
    );
  });
}
