// Run rebar3 eunit in the checkout before this manual HTTPS suite.
import { run } from './fixtures/session_https.ts';

Deno.test('HTTPS sessions', run);
