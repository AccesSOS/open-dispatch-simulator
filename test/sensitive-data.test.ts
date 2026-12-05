import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { scanText } from '../scripts/check-sensitive-data.mjs';

test('allows the existing synthetic replay fixture and public project mailbox', () => {
  const fixture = readFileSync(new URL('./fixtures/replay/fixture-1.json', import.meta.url), 'utf8');
  const syntheticMailbox = 'hello' + '@' + 'accessos.io';
  assert.deepEqual(scanText(fixture, 'test/fixtures/replay/fixture-1.json'), []);
  assert.deepEqual(scanText(`Contact: ${syntheticMailbox}`, 'fixture.txt'), []);
  assert.deepEqual(scanText(`Fixture callback: ${['415', '555', '0100'].join('-')}`, 'fixture.txt'), []);
});

test('detects common personal identifiers without printing their values', () => {
  const phone = ['415', '867', '5309'].join('-');
  const ssn = ['123', '45', '6789'].join('-');
  const card = ['4111', '1111', '1111', '1111'].join(' ');
  const email = ['person', 'example'].join('') + '@' + 'example.test';

  assert.deepEqual(
    scanText(`phone ${phone}\nssn ${ssn}\ncard ${card}\nemail ${email}`, 'sample.txt').map((x) => x.rule),
    ['formatted phone number', 'US Social Security number', 'payment-card number', 'email address'],
  );
});
