import {EditorView, Decoration, WidgetType} from '@codemirror/view';
import {EditorState, StateField} from '@codemirror/state';
import {markdown} from '@codemirror/lang-markdown';
import {GFM} from '@lezer/markdown';
import {showMinimap} from '@replit/codemirror-minimap';
import {parseDocument} from 'yaml';
const report = data => webkit.messageHandlers.result.postMessage(JSON.stringify(data));
const config = window.probeConfig;
const frame = () => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
class Block extends WidgetType {
  constructor(height) { super(); this.height = height; }
  get estimatedHeight() { return this.height; }
  toDOM(){const el=document.createElement('div');el.style.height=`${this.height}px`;el.style.background='lightgray'; return el;}
}
(async () => {
  const paragraph='## 日本語の見出し\n\n**太字** [リンク](./test.md) と `code`、普通の段落。\n\n- [ ] チェック\n';
  const sample='---\ntitle: example\ntags: [one, two]\n---\n\n# test\n\n![sample](./cover.png)\n\n| key | value |\n| --- | --- |\n| a | b |\n\nTARGET\n';
  const doc=config.kind==='empty'?'': config.kind==='large'?paragraph.repeat(14500):sample+(paragraph+'\n').repeat(50);
  const blocks=StateField.define({create(state){
    if(config.kind!=='normal')return Decoration.none;
    return Decoration.set([[1,4,170],[8,8,510],[10,12,290]].map(([a,b,h])=>Decoration.replace({block:true,widget:new Block(h)}).range(state.doc.line(a).from,state.doc.line(b).to)));
  }, update:(d,tr)=>d.map(tr.changes),provide:f=>EditorView.decorations.from(f)});
  const opts={create:()=>({dom:document.createElement('div')}),displayText:'characters', showOverlay:'always'};
  const start=performance.now();
  const view=new EditorView({parent:document.querySelector('#editor'),state:EditorState.create({doc,extensions:[markdown({extensions:GFM}), EditorView.lineWrapping,blocks,config.mini?showMinimap.of(opts):[]]})});
  await frame();
  const first=performance.now()-start;
  const deltas=[];
  for(let i=0;i<7;i++){
    const t=performance.now();view.dispatch({changes:{from:view.state.doc.length, insert:'x'}});deltas.push(performance.now()-t);
  }
  const geometry={};
  if(config.kind==='normal' && config.mini){
    view.scrollDOM.scrollTop=0; await frame();
    const canvas=document.querySelector('canvas'); const g=canvas.getBoundingClientRect();
    geometry.sourceRow=14; geometry.realY=view.lineBlockAt(view.state.doc.line(14).from).top;
    geometry.firstRowHeight=view.lineBlockAt(0).height;
    geometry.canvasHeight=g.height;
    const c=canvas.getContext('2d'); const rgba=c.getImageData(0,0,canvas.width,Math.min(70,canvas.height)).data;
    geometry.inkPixelsInWidgetRows=[...rgba].filter((x,i)=>i%4===3&&x>0).length;
    const panel=canvas.parentElement;
    const overlay=document.querySelector('.cm-minimap-overlay-container');
    const click=new MouseEvent('mousedown',{bubbles:true,clientX:g.left+8,clientY:g.top+180,buttons:1});
    overlay.dispatchEvent(click); await frame();
    geometry.scrollAfterClick=view.scrollDOM.scrollTop;
    geometry.panel=panel.className;
  }
  report({config,first:Math.round(first),editMedian:+deltas.sort((a,b)=>a-b)[3].toFixed(2), bytes:new TextEncoder().encode(doc).length,geometry,yaml:parseDocument('value: [one, two]').errors.length});
})().catch(e=>report({error:String(e),stack:e.stack}));
