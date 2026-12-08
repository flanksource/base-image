import { expect, test } from 'vitest';

test('runs on the Linux builder', () => {
  expect(process.platform).toBe('linux');
});
