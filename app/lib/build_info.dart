/// What this build is: release builds pass
/// `--dart-define=MONTERREY_VERSION=1.2.3 --dart-define=MONTERREY_COMMIT=abc1234`
/// (tools/release/version.sh decides the version). A local build says `dev`.
library;

const appVersion = String.fromEnvironment(
  'MONTERREY_VERSION',
  defaultValue: 'dev',
);
const appCommit = String.fromEnvironment('MONTERREY_COMMIT');

/// The version and commit, as the About box and problem reports show them.
const appVersionLabel = appCommit == ''
    ? appVersion
    : '$appVersion ($appCommit)';
