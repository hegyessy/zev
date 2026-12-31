// Holds the process open so harness_test.ts can check the stdin lifeline.
import '../harness.ts';

console.log('READY');
await new Promise((resolve) => setTimeout(resolve, Number(Deno.env.get('ZEV_TEST_HOLD_MS') ?? '30000')));
