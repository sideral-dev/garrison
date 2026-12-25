// Load test of the API. `make load-test` runs it with k6 on the compose network,
// against the API container of the e2e stack; scripts/load-test.sh passes the settings.
//
// Every scenario sends requests at a constant arrival rate: a request starts when it is
// due, whether or not the earlier ones were answered, so a slow server shows up as
// latency or as dropped iterations and cannot hide behind fewer requests.
//
// The rates stay below the rate limits of the e2e stack (compose.yaml: RATE_LIMIT_API
// 10000/1m per user or per address when signed out; RATE_LIMIT_LOGIN 200/1m per
// address and per username). k6 is one address and one user:
//   signed out  methods 30/s + login 2/s                                = 1920 a minute, of 10000
//   signed in   me 100/s + updateMe 5/s + traces 5/s                    = 6600 a minute, of 10000
//   sign-in     login 2/s                                               =  120 a minute, of 200
// Probes (/healthz) are not limited. Raise a rate only with these sums in mind.
//
// A new endpoint that users call often gets a scenario here, with its p95 and p99
// budgets in the root Makefile (LOAD_*).
import { check } from 'k6';
import exec from 'k6/execution';
import http from 'k6/http';

// setting returns a required setting; the Makefile is the one place that holds them.
function setting(name) {
  const value = __ENV[name];
  if (value === undefined || value === '') {
    throw new Error(`${name} is not set: run this script with \`make load-test\``);
  }
  return value;
}

// budget returns a setting that must be a number, such as a latency in milliseconds.
function budget(name) {
  const value = Number(setting(name));
  if (!(value >= 0)) {
    throw new Error(`${name}=${setting(name)} is not a number`);
  }
  return value;
}

const api = setting('API_URL');
const username = setting('LOAD_USERNAME');
const password = setting('LOAD_PASSWORD');
const duration = setting('LOAD_DURATION');
const maxFailedRate = budget('LOAD_MAX_FAILED_RATE');
const sessions = 5;

// arrival is one scenario: `rate` iterations of `name` start every second. The virtual
// users are all allocated up front; when every one is still waiting for an answer, the
// iteration that is due is dropped and counted. Each scenario has the virtual users of
// half a second of its rate, so one stall of the machine is not counted as a drop, and
// an API that stops answering for longer is.
function arrival(name, rate, virtualUsers) {
  return {
    executor: 'constant-arrival-rate',
    exec: name,
    rate,
    timeUnit: '1s',
    duration,
    preAllocatedVUs: virtualUsers,
    maxVUs: virtualUsers,
  };
}

// latency is the budget of one scenario: its 95th and 99th percentile, in milliseconds.
function latency(prefix) {
  return [`p(95)<${budget(`${prefix}_P95_MS`)}`, `p(99)<${budget(`${prefix}_P99_MS`)}`];
}

export const options = {
  scenarios: {
    // The liveness probe: the middleware chain and a handler that does nothing.
    health: arrival('health', 100, 50),
    // A public operation: the sign-in screen is built from it. One Valkey round trip
    // (the rate limit).
    methods: arrival('methods', 30, 15),
    // The path of every signed-in request: session look-up and rate limit in Valkey,
    // then the user's row in Postgres.
    me: arrival('me', 100, 50),
    // Password sign-in. argon2 is slow on purpose, so the rate is low.
    login: arrival('login', 2, 4),
    // Authenticated write path (Postgres UPDATE + JSON validation).
    updateMe: arrival('updateMe', 5, 5),
    // Diagnostics trace relay (JSON validation + OTLP relay to otel-lgtm).
    traces: arrival('traces', 5, 5),
  },
  thresholds: {
    http_req_failed: [`rate<=${maxFailedRate}`],
    checks: [`rate>=${1 - maxFailedRate}`],
    dropped_iterations: [`count<=${budget('LOAD_MAX_DROPPED_ITERATIONS')}`],
    'http_req_duration{scenario:health}': latency('LOAD_HEALTH'),
    'http_req_duration{scenario:methods}': latency('LOAD_METHODS'),
    'http_req_duration{scenario:me}': latency('LOAD_ME'),
    'http_req_duration{scenario:login}': latency('LOAD_LOGIN'),
    'http_req_duration{scenario:updateMe}': latency('LOAD_UPDATE_ME'),
    'http_req_duration{scenario:traces}': latency('LOAD_TRACES'),
  },
  summaryTrendStats: ['med', 'p(95)', 'p(99)', 'max'],
};

function signIn() {
  return http.post(
    `${api}/v1/auth/login`,
    JSON.stringify({ username, password, sessionMode: 'token' }),
    { headers: { 'Content-Type': 'application/json' } },
  );
}

// setup signs in once per session the authenticated scenarios use and enables diagnostics opt-in.
export function setup() {
  const tokens = [];
  for (let i = 0; i < sessions; i++) {
    const response = signIn();
    if (response.status !== 200) {
      throw new Error(`setup: sign-in answered ${response.status}`);
    }
    tokens.push(response.json('token'));
  }
  const optIn = http.patch(
    `${api}/v1/me`,
    JSON.stringify({ diagnosticsOptIn: true }),
    { headers: { Authorization: `Bearer ${tokens[0]}`, 'Content-Type': 'application/json' } },
  );
  if (optIn.status !== 200) {
    throw new Error(`setup: PATCH /v1/me answered ${optIn.status}`);
  }
  return { tokens };
}

export function health() {
  const response = http.get(`${api}/healthz`);
  check(response, {
    'health: 200 and ok': (r) => r.status === 200 && r.json('status') === 'ok',
  });
}

export function methods() {
  const response = http.get(`${api}/v1/auth/methods`);
  check(response, {
    'methods: 200 and password sign-in on': (r) => r.status === 200 && r.json('password.enabled') === true,
  });
}

export function me(data) {
  const token = data.tokens[exec.scenario.iterationInTest % data.tokens.length];
  const response = http.get(`${api}/v1/me`, { headers: { Authorization: `Bearer ${token}` } });
  check(response, {
    'me: 200 and the signed-in user': (r) => r.status === 200 && r.json('username') === username,
  });
}

export function login() {
  check(signIn(), {
    'login: 200 and a session token': (r) => r.status === 200 && typeof r.json('token') === 'string',
  });
}

export function updateMe(data) {
  const token = data.tokens[exec.scenario.iterationInTest % data.tokens.length];
  const response = http.patch(
    `${api}/v1/me`,
    JSON.stringify({ diagnosticsOptIn: true }),
    { headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' } },
  );
  check(response, {
    'updateMe: 200 and opted in': (r) => r.status === 200 && r.json('diagnostics.optIn') === true,
  });
}

const tracePayload = JSON.stringify({
  resourceSpans: [{
    resource: { attributes: [{ key: 'service.name', value: { stringValue: 'garrison-web' } }] },
    scopeSpans: [{
      scope: { name: 'garrison' },
      spans: [{
        traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
        spanId: '00f067aa0ba902b7',
        name: 'GET /v1/me',
        kind: 3,
        startTimeUnixNano: '1767225600000000000',
        endTimeUnixNano: '1767225600050000000',
      }],
    }],
  }],
});

export function traces(data) {
  const token = data.tokens[exec.scenario.iterationInTest % data.tokens.length];
  const response = http.post(
    `${api}/v1/diagnostics/traces`,
    tracePayload,
    { headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' } },
  );
  check(response, {
    'traces: 204': (r) => r.status === 204,
  });
}
