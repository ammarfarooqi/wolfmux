import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { answerProblem, characterRules, requestItem } from './questions.mjs';

const refused = JSON.parse(execFileSync('python3', ['-B', '-c',
  'import json, sys; sys.path.insert(0, sys.argv[1]); from request_card import REFUSED_IN_TEXT; print(json.dumps(REFUSED_IN_TEXT))',
  fileURLToPath(new URL('../../', import.meta.url))], { encoding: 'utf8' }));

test('an answer is refused for exactly the characters of the server, by name', () => {
  for (const [first, last] of refused) {
    for (const code of [first, last]) {
      const name = 'U+' + code.toString(16).toUpperCase().padStart(4, '0');
      for (const answer of [String.fromCodePoint(code) + 'Yes', 'Yes' + String.fromCodePoint(code)]) {
        assert.equal(answerProblem(answer, refused), 'The answer has a character that cannot be shown (' + name + ').');
      }
    }
  }
  for (const answer of ['  Yes\nand no  ', 'Yes \u2764\ufe0f', '🪵'.repeat(2000)]) {
    assert.equal(answerProblem(answer, refused), '');
  }
  assert.equal(answerProblem('Yes\u0378', [[0x378, 0x378]]), 'The answer has a character that cannot be shown (U+0378).');
  assert.equal(answerProblem('Yes\u034f', [[0, 9]]), '', 'only the set of the server decides');
  for (const answer of [' \n ', '🪵'.repeat(2001)]) {
    assert.equal(answerProblem(answer, refused), 'Enter an answer of up to 2,000 characters.');
  }
});

test('a table of characters is used whole or not at all', () => {
  const unloaded = 'The page could not load its character rules. Reload the page.';
  assert.deepEqual(characterRules(refused), refused);
  assert.deepEqual(characterRules([[0, 0], [0x10FFFF, 0x10FFFF]]), [[0, 0], [0x10FFFF, 0x10FFFF]]);
  const malformed = {
    'a missing table': undefined, null: null, 'an empty table': [], 'text': '[[0,8]]', 'an object': { 0: [0, 8] },
    'a null row': [null], 'pairs of text': [['0', '1114111']], 'a reversed pair': [[9, 0]],
    'a pair past Unicode': [[0, 0x110000]], 'a negative pair': [[-1, 8]], 'a fraction': [[0, 8.5]],
    'one number': [[8]], 'three numbers': [[0, 8, 9]], 'a flat row': [0, 8], 'one bad row after good ones': [...refused, null],
  };
  for (const [name, table] of Object.entries(malformed)) {
    const rules = characterRules(table);
    assert.equal(rules, null, name);
    for (const answer of ['Yes', '\uFEFFYes', 'Yes\uFEFF', '\tYes', 'Yes\t']) {
      assert.equal(answerProblem(answer, rules), unloaded, name);
    }
  }
});

test('the draft is judged as it was written, before any trimming', () => {
  const rules = characterRules(refused);
  for (const [hidden, name] of [['\uFEFF', 'U+FEFF'], ['\t', 'U+0009']]) {
    for (const draft of [hidden + 'Yes', 'Yes' + hidden, ' ' + hidden + ' Yes', 'Yes \n' + hidden]) {
      assert.equal(answerProblem(draft, rules), 'The answer has a character that cannot be shown (' + name + ').');
    }
  }
});

test('the request holds the draft as it was written, and the server judges and then trims it', () => {
  const drafts = ['\uFEFFYes', 'Yes\uFEFF', '\tYes', 'Yes\t', '  Yes\nplease \n'];
  const items = drafts.map((answer) => requestItem({
    row: { project: 'lantern-yard-123abc', id: 'm101', digest: '2'.repeat(64), subject: 'Ship it?' }, answer,
  }));
  assert.deepEqual(items.map(({ answer }) => answer), drafts);
  for (const code of [0xFEFF, 0x9]) {
    const lacking = refused.flatMap(([first, last]) => first <= code && code <= last ?
      [[first, code - 1], [code + 1, last]].filter(([from, to]) => from <= to) : [[first, last]]);
    const hidden = String.fromCodePoint(code);
    for (const draft of [hidden + 'Yes', 'Yes' + hidden]) {
      assert.equal(answerProblem(draft, characterRules(lacking)), '', 'the page alone would let it pass');
    }
  }
  const outcomes = JSON.parse(execFileSync('python3', ['-B', '-c', `
import json, sys
sys.path.insert(0, sys.argv[1])
from commands import CommandRefused, parse_body
def outcome(item):
    try:
        return parse_body(json.dumps(dict(id='0' * 22, kind='answer', items=[item])).encode())['items'][0]['answer']
    except CommandRefused as refusal:
        return refusal.body['error']['items'][0]['text']
print(json.dumps([outcome(item) for item in json.loads(sys.argv[2])]))
`, fileURLToPath(new URL('../../', import.meta.url)), JSON.stringify(items)], { encoding: 'utf8' }));
  const refusal = (name) => 'The answer has a character that cannot be shown (' + name + ').';
  assert.deepEqual(outcomes, [refusal('U+FEFF'), refusal('U+FEFF'), refusal('U+0009'), refusal('U+0009'), 'Yes\nplease']);
});
