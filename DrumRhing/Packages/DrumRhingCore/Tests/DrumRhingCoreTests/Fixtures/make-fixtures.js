// Runs Drum Rhing's own JS analysis functions on a synthetic take and dumps results for the Swift port to match.
const fs=require('fs');
const html=fs.readFileSync(process.argv[2],'utf8');
function grab(name){
  const re=new RegExp('(?:^|\\n)(function '+name+'\\([\\s\\S]*?\\n\\})','m');
  const m=html.match(re); if(!m) throw new Error('missing '+name); return m[1];
}
class FakeBuf{constructor(nc,len,sr){this.numberOfChannels=nc;this.length=len;this.sampleRate=sr;this._d=Array.from({length:nc},()=>new Float32Array(len));this.duration=len/sr;}getChannelData(c){return this._d[c];}}
global.CTX={createBuffer:(nc,len,sr)=>new FakeBuf(nc,len,sr)};
global.starterFactory=CTX;
const names=['detectOnsets','autocorrelationBPM','findDownbeat','autoDetectBest','autoDetectBars','snapZX','declick','createLoop','pwlMap','computeWarpTargets','warpBuffer','bandRatio','kmeans1D','classify','quantT','extractNatural','extractAround','makeStarterVoice'];
const src=names.map(grab).join('\n');
eval(src+';global.F={'+names.join(',')+'};');
// deterministic synthetic beatbox take: 104 BPM, kick/snare/hat, jittered, stereo, 44.1k
let seed=12345;function rnd(){seed=(Math.imul(seed,1103515245)+12345)>>>0;return seed/4294967296;}
const sr=44100,bpm=104,beat=60/bpm,dur=8.2,len=Math.round(dur*sr);
const raw=new FakeBuf(2,len,sr);const L=raw.getChannelData(0),R=raw.getChannelData(1);
const kick=F.makeStarterVoice(CTX,0).getChannelData(0),snare=F.makeStarterVoice(CTX,1).getChannelData(0),hat=F.makeStarterVoice(CTX,2).getChannelData(0);
const lead=0.37;
for(let s=0;s*beat/2+lead<dur-0.3;s++){
  const t=lead+s*beat/2+(rnd()-0.5)*0.018;
  const pos=s%8;let w=null,g=1;
  if(pos===0||pos===5)w=kick;else if(pos===2||pos===6)w=snare;else {w=hat;g=0.6+0.3*rnd();}
  const at=Math.round(t*sr);
  for(let i=0;i<w.length&&at+i<len;i++){L[at+i]+=w[i]*g*0.9;R[at+i]+=w[i]*g*0.8;}
}
for(let i=0;i<len;i++){const n=(rnd()-0.5)*0.002;L[i]+=n;R[i]+=n*0.7;}
// float32 WAV
function wav32(buf){const nc=buf.numberOfChannels,nf=buf.length,ba=nc*4,ds=nf*ba;const b=Buffer.alloc(44+ds);
 b.write('RIFF',0);b.writeUInt32LE(36+ds,4);b.write('WAVE',8);b.write('fmt ',12);b.writeUInt32LE(16,16);b.writeUInt16LE(3,20);b.writeUInt16LE(nc,22);b.writeUInt32LE(buf.sampleRate,24);b.writeUInt32LE(buf.sampleRate*ba,28);b.writeUInt16LE(ba,32);b.writeUInt16LE(32,34);b.write('data',36);b.writeUInt32LE(ds,40);
 let o=44;for(let i=0;i<nf;i++)for(let c=0;c<nc;c++){b.writeFloatLE(buf.getChannelData(c)[i],o);o+=4;}return b;}
fs.writeFileSync('take.wav',wav32(raw));
const out={};
out.onsets15=F.detectOnsets(raw,1.5).map(o=>[o.frame,o.time,o.energy]);
const best=F.autoDetectBest(raw);
out.bestK=best.k;out.bestOnsets=best.onsets.map(o=>[o.frame,o.time,o.energy]);out.bpm=best.res.bpm;out.conf=best.res.confidence;out.phase=best.res.phase;
const bpmUse=best.res.bpm;
out.downbeat=F.findDownbeat(best.onsets,bpmUse,best.res.phase);
out.bars=F.autoDetectBars(raw,best.onsets,bpmUse,out.downbeat,4);
const lr=F.createLoop(raw,best.onsets,bpmUse,out.bars,4,out.downbeat);
out.loopLen=lr.buffer.length;out.loopDur=lr.loopDuration;out.loopOnsets=lr.onsets.map(o=>o.time);
const probe=i=>[lr.buffer.getChannelData(0)[i],lr.buffer.getChannelData(1)[i]];
out.loopProbe=[0,10,1000,5000,20000,lr.buffer.length-5].map(probe);
const steps=out.bars*4*4,dur2=lr.loopDuration;
let inner=lr.onsets.map(o=>o.time).filter(t=>t>0.012&&t<dur2-0.012).sort((a,b)=>a-b);inner=inner.filter((t,i)=>i===0||t-inner[i-1]>0.006);
const targets=F.computeWarpTargets(inner,dur2,steps,0.9,58);out.targets=targets;
const warped=F.warpBuffer(lr.buffer,inner,targets,dur2);
out.warpProbe=[3,777,4321,12345,30000,warped.length-10].map(i=>[warped.getChannelData(0)[i],warped.getChannelData(1)[i]]);
const xs=[0,...inner,dur2],ys=[0,...targets,dur2];
const wOns=lr.onsets.map(o=>({...o,time:Math.max(0,Math.min(dur2-0.001,F.pwlMap(o.time,xs,ys)))}));
out.warpedOnsets=wOns.map(o=>o.time);
out.labels3=F.classify(warped,wOns,3).map(o=>o.voice);
out.labels2=F.classify(warped,wOns,2).map(o=>o.voice);
out.quant=[0.01,0.13,0.29,0.47,1.11].map(t=>F.quantT(t,0.8,steps,dur2,0.4));
const vo=F.classify(warped,wOns,2).filter(o=>o.voice===1);
const ex=F.extractNatural(warped,vo,[...wOns].sort((a,b)=>a.time-b.time));
out.natural={startSec:ex.startSec,baseLen:ex.baseLen,maxLen:ex.maxLen,len:ex.buffer.length,probe:[5,100,1000].map(i=>ex.buffer.getChannelData(0)[i])};
fs.writeFileSync('expected.json',JSON.stringify(out));
console.log('bpm',out.bpm,'conf',out.conf.toFixed(3),'k',out.bestK,'onsets',out.bestOnsets.length,'bars',out.bars,'downbeat',out.downbeat,'loopLen',out.loopLen,'labels3',out.labels3.join(''));
