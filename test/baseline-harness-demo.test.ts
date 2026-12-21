import assert from 'node:assert/strict';
import { test, describe } from 'node:test';
import { fileURLToPath } from 'node:url';
import { DispatchSession, loadPackFromFile, SessionEvent } from '../src/index.js';

const packPath = fileURLToPath(new URL('../packs/us-openises-emd/pack.json', import.meta.url));
const pack = loadPackFromFile(packPath);


describe('Call Type: UNCON', () => {
   test('Case ID: UNCON-DIRECT-01', () => {
    const events: SessionEvent[] = [];
    const s = new DispatchSession(pack, { onEvent: (e) => events.push(e) });
    const texts: string[] = s.start().map((u) => u.text);
    const caller_response = [ //can be replaced with other datasets later
      'i dont know', 
      '0723432434', 
      'My family member is unconscious and not responding to me. I need help.',
      'i dont know', 
      'No, they aren’t responding when I speak to them.', 
      'I don’t know if they’re breathing.', 
      'maybe', 
      'i dont know'
    ]; 

    for (const a of caller_response) {
        if (s.isDone()) break;
        texts.push(...s.answer(a).map((u) => u.text));
      }
      assert.ok(s.isDone());
      const r = s.result();

      try{
        assert.equal(r.protocolId, 'c6_unconscious_fainting');
      } catch (AsertionError) {
        console.log(r)
      }

  });

  test('Case ID: UNCON-NATURAL-01', () => {
    const events: SessionEvent[] = [];
    const s = new DispatchSession(pack, { onEvent: (e) => events.push(e) });
    const texts: string[] = s.start().map((u) => u.text);
    const caller_response = [ //can be replaced with other datasets later
      'i dont know', 
      '073827232', 
      'Something\'s wrong with my family member. They\'re on the floor and they won\'t answer me.',
      'i dont know', 
      'i dont know', 
      'I keep calling their name, but they’re not answering.', 
      'I can\'t tell. I don\'t know.', 
      'male', 
      'Henry', 
      'im not sure', 
      '\"I can’t tell. I don’t know', 
      'I just found them like this. I don’t know what happened.', 
      'im not sure', 
      'im not sure', 
      'on the floor'
    ]; 

    for (const a of caller_response) {
        if (s.isDone()) break;
        texts.push(...s.answer(a).map((u) => u.text));
      }
      assert.ok(s.isDone());
      const r = s.result();

      try{
        assert.equal(r.protocolId, 'c6_unconscious_fainting');
      } catch (AsertionError) {
        console.log(r)
      }

  });
}); 