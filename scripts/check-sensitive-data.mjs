import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';

const publicMailbox = 'hello@accessos.io';

function isReservedSyntheticPhone(value) {
  const digits = value.replace(/\D/gu, '').replace(/^1(?=\d{10}$)/u, '');
  if (digits.length === 7) {
    return digits.startsWith('555') && /^01\d{2}$/u.test(digits.slice(3));
  }
  return digits.length === 10 && digits.slice(3, 6) === '555' && /^01\d{2}$/u.test(digits.slice(6));
}

const rules = [
  {
    name: 'email address',
    pattern: /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/giu,
    isAllowed: (value) => value.toLowerCase() === publicMailbox,
  },
  {
    name: 'formatted phone number',
    pattern: /(?<!\d)(?:\+?1[\s.-]?)?(?:\(\d{3}\)|\d{3})[\s.-]\d{3}[\s.-]\d{4}(?!\d)|(?<!\d)\d{3}[\s.-]\d{4}(?!\d)/gu,
    isAllowed: isReservedSyntheticPhone,
  },
  {
    name: 'US Social Security number',
    pattern: /(?<!\d)\d{3}[- ]\d{2}[- ]\d{4}(?!\d)/gu,
  },
  {
    name: 'payment-card number',
    pattern: /(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)/gu,
    isAllowed: (value) => !passesLuhn(value.replace(/[ -]/g, '')),
  },
];

function passesLuhn(number) {
  let sum = 0;
  let doubleDigit = false;
  for (let i = number.length - 1; i >= 0; i--) {
    let digit = Number(number[i]);
    if (doubleDigit) {
      digit *= 2;
      if (digit > 9) digit -= 9;
    }
    sum += digit;
    doubleDigit = !doubleDigit;
  }
  return number.length >= 13 && number.length <= 19 && sum % 10 === 0;
}

function scanText(text) {
  const findings = [];
  for (const [index, line] of text.split(/\r?\n/u).entries()) {
    for (const rule of rules) {
      rule.pattern.lastIndex = 0;
      for (const match of line.matchAll(rule.pattern)) {
        if (!rule.isAllowed?.(match[0])) {
          findings.push({ line: index + 1, rule: rule.name });
        }
      }
    }
  }
  return findings;
}

function trackedFiles() {
  return execFileSync('git', ['ls-files', '-co', '--exclude-standard', '-z'], { encoding: 'utf8' })
    .split('\0')
    .filter(Boolean);
}

function stagedFiles() {
  return execFileSync('git', ['diff', '--cached', '--name-only', '--diff-filter=ACMR', '-z'], {
    encoding: 'utf8',
  })
    .split('\0')
    .filter(Boolean);
}

function readStagedFile(path) {
  return execFileSync('git', ['show', `:${path}`], { maxBuffer: 20 * 1024 * 1024 });
}

function binaryFile(bytes) {
  if (!bytes.length) return false;
  let nulBytes = 0;
  for (const byte of bytes) if (byte === 0) nulBytes++;
  return nulBytes >= 4 && nulBytes / bytes.length > 0.01;
}

const args = process.argv.slice(2);
const staged = args.includes('--staged');
const explicitFiles = [];
for (let i = 0; i < args.length; i++) {
  if (args[i] === '--file') {
    const path = args[++i];
    if (!path) throw new Error('--file requires a path');
    explicitFiles.push(path);
  }
}
const files = explicitFiles.length
  ? explicitFiles
  : staged
    ? stagedFiles()
    : trackedFiles().filter((path) => existsSync(resolve(path)));
const allFindings = [];
const skippedFiles = [];

for (const path of files) {
  const bytes = staged ? readStagedFile(path) : readFileSync(resolve(path));
  if (binaryFile(bytes)) {
    skippedFiles.push(path);
    continue;
  }
  const content = bytes.toString('utf8');
  for (const finding of scanText(content)) {
    allFindings.push({ path, ...finding });
  }
}

console.log(`Scanned ${files.length - skippedFiles.length} text files.`);
for (const path of skippedFiles) console.log(`Skipped binary file: ${path}`);

if (allFindings.length) {
  for (const finding of allFindings) {
    console.error(`${finding.path}:${finding.line}: possible ${finding.rule} (value not shown)`);
  }
  console.error('Remove or replace personal data with synthetic values before committing.');
  process.exitCode = 1;
} else {
  console.log('Sensitive-data scan passed.');
}
