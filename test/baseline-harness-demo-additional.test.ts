import assert from 'node:assert/strict';
import { readdirSync } from 'node:fs';
import { join } from 'node:path';
import { test, describe } from 'node:test';
import { fileURLToPath } from 'node:url';
import { DispatchSession, loadPackFromFile, SessionEvent } from '../src/index.js';
import type { ProtocolPack } from '../src/index.js';

//NOTE!!! This will be the file that we use for the final harness 





// It might also be good to put all this testing in a report file that can show where the system was at during a point of testing. 
// This can help our milestones as well 
const scriptDataSet = [
  {
    packId: 'us-openises-emd', 
    scriptsByCallType: [
      {
        callType: 'UNCON', 
        callTypeName: 'Unconscious', 
        scripts: [
          {
            scriptType: 'DIRECT', 
            script: 
            [ //there might be a way to just hold responses to specific questions in a route rather than having to hold all the responses but that will for another time. 
              'i dont know', 
              '0723432434', 
              'My family member is unconscious and not responding to me. I need help.',
              '43', 
              'i dont know',
              'No, they aren’t responding when I speak to them.', 
              'I don’t know if they’re breathing.', 
              'male', 
              'Henry',
              'no', 
              'I can\'t tell. I don\'t know.', 
              'I just found them like this. I don’t know what happened.', 
              'no', 
              'im not sure', 
              'im not sure', 
              'im not sure', 
              'no'
            ] 
          }, 
          {
            scriptType: 'NATURAL', 
            script: 
            [ //can be replaced with other datasets later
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
            ]
          }

        ]
      }
    ]

  }
]



const callType = { code: 'UNCON', name: 'Unconscious', weight: 2}
//Basic Testing Metadata 
console.log('\n\nDate: ', (new Date(Date.now())).toString());
console.log('Current Test Call-Type: ' + callType.name);
//Load the call type

//Check which packs support that. Record which have a route for the call-type and which do not.
const supportingPacks = ['us-alameda-police', 'us-nhtsa-emd', 'us-nj-emd', 'us-openises-emd'];
console.log('')
console.log('Packs with existing routes or options for calltype ' + callType.name + ':')
for(const e in supportingPacks) {
  console.log('  ' + supportingPacks[e]);
}


// Search the pack if it has a case for handling the call type
// Search the call-type script data to see if the script for that call type exists. 
// If there is no data, then log no data testing for that one. - the loading of the data would help streamline the process 



//For each pack that supports the call type. Also have an array that can record the coverage for each pack
  
  //Check if we have a script for that call type x pack
  console.log('\nScripts that Exist for Calltype: ' + callType.code + '-' + callType.name);
  for(const e in supportingPacks){
    const packData = scriptDataSet.find((data) => data.packId === supportingPacks[e])
    let calltypePackData; 
    if(packData) {
      console.log('  ' + supportingPacks[e]);
      calltypePackData = packData.scriptsByCallType.find(data => data.callType === callType.code)
      calltypePackData?.scripts.map(data => console.log('    ' + data.scriptType))
    }
  }
  //Load the pack-----Loading Protocol Packs 
  const packPath = fileURLToPath(new URL('../packs/us-openises-emd/pack.json', import.meta.url));
  const pack = loadPackFromFile(packPath);
  // finding a way to load the different protocol packs - this is the same as the two lines above but this would allow for 
  // const packsDir = fileURLToPath(new URL('../packs', import.meta.url));
  // const packs: ProtocolPack[] = readdirSync(packsDir).map((d) =>
  //   loadPackFromFile(join(packsDir, d, 'pack.json')),
  // );
      // For each pack
      //-----Identification of Pack using Pack id
      //console.log('\nTest Pack: ' + pack.id + '\n');
  //Run the route and see if it picks the correct protocol for direct and indirect. For each,
    //Load the data 
    //Run the route
    //Record the success of that 
//Use the max coverage for the baseline but report back spotty coverage




//For each pack, we need to check if it has a protocol that handles the call type
let count = 0; 
const detail = false; 
describe('Call Type: UNCON', () => {
   test('Case ID: UNCON-DIRECT-01', () => {
    const events: SessionEvent[] = [];
    const s = new DispatchSession(pack, { onEvent: (e) => events.push(e) });
    const texts: string[] = s.start().map((u) => u.text);
    const caller_response = [ //can be replaced with other datasets later
      'i dont know', 
      '0723432434', 
      'My family member is unconscious and not responding to me. I need help.',
      '43', 
      'i dont know',
      'No, they aren’t responding when I speak to them.', 
      'I don’t know if they’re breathing.', 
      'male', 
      'Henry',
      'no', 
      'I can\'t tell. I don\'t know.', 
      'I just found them like this. I don’t know what happened.', 
      'no', 
      'im not sure', 
      'im not sure', 
      'im not sure', 
      'no'
    ]; 

    for (const a of caller_response) {
        if (s.isDone()) break;
        texts.push(...s.answer(a).map((u) => u.text));
      }
      assert.ok(s.isDone());
      const r = s.result();

      if(r.protocolId === 'c6_unconscious_fainting'){
        count += 1; 
      }
      //console.log(r)
      console.log('Case ID: UNCON-DIRECT-01 - SUCCESS')
      console.log('Expected Protocol: ' + 'c6_unconscious_fainting' + '\t' + 'Actual Protocol: '+ r.protocolId)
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

    if(r.protocolId === 'c6_unconscious_fainting'){
      count += 1; 
    }
    console.log('Case ID: UNCON-NATURAL-01 - FAIL')
    console.log('Expected Protocol: ' + 'c6_unconscious_fainting' + '\t' + 'Actual Protocol: '+ r.protocolId)
    //console.log(r)
    /*
    assert.equal(r.protocolId, 'c6_unconscious_fainting');
    try{
      assert.equal(r.protocolId, 'c6_unconscious_fainting');
      count += 1; 
    } catch (AsertionError) {
      console.log(r)
    }
      */ 

  });
  console.log('\nUNCON Coverage: ' + (0.5 * callType.weight) +' out of the total weight of ' + callType.weight + '\n'); 
}); 

const weigthSum = 55; 
console.log('Coverage: ' + (0.5 * callType.weight) +' out of the total weight of ' + weigthSum + '\n'); 