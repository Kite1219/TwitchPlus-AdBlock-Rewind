// Replay the redacted TwitchAdSolutions fixtures at 93d5c2ba1f1a1ae07373693746cb8da65987aba0.
// Usage: node tests/replay.cjs path/to/tests/fixtures path/to/PlaylistEngine.js
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const dir = process.argv[2];
const {engine} = require(path.resolve(process.argv[3]));
let polls = 0, leaks = 0, held = 0, recovered = 0;
for (const file of fs.readdirSync(dir).filter(f => f.endsWith('.json'))) {
    const {master,mediaPolls} = JSON.parse(fs.readFileSync(path.join(dir,file),'utf8'));
    const attrs = master ? master.split('\n').find(l=>l.startsWith('#EXT-X-STREAM-INF:') && l.includes('RESOLUTION=')) : '#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,CODECS="avc1.64002A,mp4a.40.2",FRAME-RATE=60';
    const creatives = new Set();
    for (const text of mediaPolls) {
        for (const match of text.matchAll(/^#EXTINF:[^,\n]+,(?:Amazon|DCM)\|.*\r?\n(?:#.*\r?\n)*([^#\r\n]+)/gm))
            creatives.add(match[1].trim());
    }
    let waiting = false;
    for (const text of mediaPolls) {
        polls++;
        const result = engine.process(file,'video',attrs,text,text,'','','');
        if (result.body.split(/\r?\n/).some(l=>creatives.has(l.trim())) || /,(Amazon|DCM)\|/.test(result.body)) leaks++;
        if (result.held) held++;
        if (!result.body.includes('#EXTINF:')) waiting = true;
        else if (waiting) { recovered++; waiting = false; }
    }
}
console.log({polls, leaks, held, recovered});
assert.ok(polls>0);
assert.equal(leaks,0);
