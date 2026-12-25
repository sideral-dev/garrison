# Loaded by Schemathesis in `make api-fuzz` (scripts/api-fuzz.sh, SCHEMATHESIS_HOOKS).
#
# The contract describes a Sentry envelope (POST /v1/diagnostics/errors) as a string.
# Schemathesis knows no way to put a string on the wire under that media type, and
# would leave the operation out of the fuzzing. It is sent like plain text.
import schemathesis

schemathesis.serializer.alias("application/x-sentry-envelope", "text/plain")
