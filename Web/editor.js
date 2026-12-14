import { Compartment, EditorState, StateEffect, Text } from '@codemirror/state';
import { EditorView, drawSelection, highlightSpecialChars, keymap } from '@codemirror/view';
import { defaultKeymap, history, historyKeymap, indentWithTab, isolateHistory, redo, undo } from '@codemirror/commands';
import { deleteMarkupBackward, insertNewlineContinueMarkupCommand } from '@codemirror/lang-markdown';
import { HighlightStyle, defaultHighlightStyle, syntaxHighlighting } from '@codemirror/language';
import { closeSearchPanel, openSearchPanel, search, searchKeymap } from '@codemirror/search';
import { tags as t } from '@lezer/highlight';
import { markdownLanguage } from './markdown.js';
import { minimap } from './minimap.js';
import { preview, sourceLinks } from './preview.js';
import './editor.css';
import './preview.css';

const host = document.querySelector('#editor');
const banner = document.querySelector('#large-notice');
const statusBar = document.querySelector('#status');
const send = message => window.webkit?.messageHandlers.aluminum.postMessage(message);
const tabs = new Map();
const mode = new Compartment(), map = new Compartment(), wrapping = new Compartment();
const historyExtension = history();
let view, active, scrollFrame;
const settings = {font:'LINE Seed JP_TTF', size:18, minimap:true, limitWidth:false, wrap:true, status:true, statusHover:false};
let statusTimer;
const colors = HighlightStyle.define([
  {tag:t.heading, color:'var(--heading)', fontWeight:'bold'},
  {tag:t.strong, fontWeight:'bold'}, {tag:t.emphasis, fontStyle:'italic'},
  {tag:t.strikethrough, textDecoration:'line-through'},
  {tag:[t.link,t.url,t.processingInstruction,t.meta],color:'var(--muted)'},
  {tag:t.monospace, fontFamily:'var(--mono)'},
  {tag:t.keyword,color:'var(--keyword)'}, {tag:[t.atom,t.bool,t.number,t.literal],color:'var(--literal)'},
  {tag:[t.string,t.regexp,t.special(t.string)],color:'var(--string)'},
  {tag:[t.comment,t.quote],color:'var(--muted)'},
  {tag:[t.typeName,t.className,t.tagName],color:'var(--type)'},
  {tag:[t.function(t.variableName),t.function(t.propertyName)],color:'var(--function)'},
]);

function markup(prefix, suffix=prefix, fill='') {
  return view => {
    const spec = view.state.changeByRange(range => {
      const content = view.state.sliceDoc(range.from, range.to) || fill;
      return {
        changes:{from:range.from, to:range.to, insert:prefix+content+suffix},
        range:EditorSelection.range(range.from+prefix.length, range.from+prefix.length+content.length),
      };
    });
    view.dispatch({...spec, annotations:isolateHistory.of('full'), scrollIntoView:true, userEvent:'input'});
    view.focus();
    return true;
  };
}
import { EditorSelection } from '@codemirror/state';
// Enter on an empty item ends the list (as in Obsidian) instead of loosening it.
const continueList = insertNewlineContinueMarkupCommand({nonTightLists:false});
const bold = markup('**'), italic = markup('*'), link = markup('[', '](https://)');
function replacePanel(v) {
  if (!openSearchPanel(v)) return false;
  const field = v.dom.querySelector('.cm-search input[name="replace"]');
  field?.focus(); field?.select();
  return true;
}
const base = [
  historyExtension, markdownLanguage, drawSelection(), highlightSpecialChars(),
  syntaxHighlighting(colors), syntaxHighlighting(defaultHighlightStyle, {fallback:true}),
  search({top:true}), keymap.of([
    {key:'Mod-b',run:bold}, {key:'Mod-i',run:italic}, {key:'Mod-k',run:link},
    {key:'Alt-Mod-f',run:replacePanel}, {key:'Mod-Shift-z',run:redo},
    {key:'Enter',run:continueList}, {key:'Backspace',run:deleteMarkupBackward}, indentWithTab, ...defaultKeymap, ...historyKeymap, ...searchKeymap,
  ]),
  EditorView.contentAttributes.of({'aria-label':'Markdown',spellcheck:'false',autocorrect:'off',autocapitalize:'off'}),
  EditorView.updateListener.of(update => {
    if(update.docChanged && active) reportDirty(active, update.state.doc);
    if(update.docChanged || update.selectionSet) scheduleStatus();
  }),
];

// Characters exclude line breaks; a surrogate pair counts once.
function countChars(doc, from = 0, to = doc.length) {
  let n = 0;
  for (const iter = doc.iterRange(from, to); !iter.next().done;) {
    if (iter.lineBreak) continue;
    const s = iter.value;
    n += s.length;
    for (let i = 0; i < s.length; i++) { const c = s.charCodeAt(i); if (c >= 0xdc00 && c < 0xe000) n--; }
  }
  return n;
}
function updateStatus() {
  statusTimer = null;
  statusBar.hidden = !settings.status || !view;
  if (statusBar.hidden) return;
  const {doc, selection} = view.state;
  const total = countChars(doc).toLocaleString('ja-JP');
  const picked = selection.ranges.reduce((n, r) => n + (r.empty ? 0 : countChars(doc, r.from, r.to)), 0);
  statusBar.textContent = picked ? `${picked.toLocaleString('ja-JP')} / ${total} 文字` : `${total} 文字`;
}
// Coalesce keystrokes so a large file is counted at most a few times a second.
function scheduleStatus() { if (!statusTimer) statusTimer = setTimeout(updateStatus, 120); }

function text(s) { return Text.of(s.split(/\r\n?|\n/)); }
function reportDirty(tab, doc = tab.state.doc) {
  send({type:'changed', id:tab.id, dirty:!doc.eq(tab.saved)});
}
function oneMode(tab) {
  const conf = {send, id:tab.id, inVault:tab.inVault};
  return tab.source ? sourceLinks(conf) : preview(conf);
}
function updateBanner() {
  banner.hidden = !active?.notice;
  host.classList.toggle('source', !!active?.source);
}
function storeActive() {
  if (!active || !view) return;
  if (scrollFrame) { cancelAnimationFrame(scrollFrame); scrollFrame = null; }
  active.scroll = [view.scrollDOM.scrollLeft, view.scrollDOM.scrollTop];
  // Reconfigure down to just the history state. The off-screen tab keeps no parser, widgets, or map.
  active.state = view.state.update({effects:StateEffect.reconfigure.of(historyExtension)}).state;
}
function activate(tab) {
  if (tab === active) { view?.focus(); return; }
  storeActive();
  active = tab;
  updateBanner();
  if (!tab) { view?.destroy(); view = null; updateStatus(); return; }
  const state = tab.state.update({effects:StateEffect.reconfigure.of([
    base, mode.of(oneMode(tab)), map.of(settings.minimap ? minimap : []),
    wrapping.of(settings.wrap ? EditorView.lineWrapping : []),
  ])}).state;
  if (view) view.setState(state);
  else view = new EditorView({state,parent:host});
  const restore = () => { if (active === tab && view) [view.scrollDOM.scrollLeft, view.scrollDOM.scrollTop] = tab.scroll; };
  restore();
  view.focus();
  scrollFrame = requestAnimationFrame(() => { scrollFrame = null; restore(); });
  updateStatus();
}
function createTab(message) {
  const doc = text(message.text);
  tabs.set(message.id, {id:message.id, inVault:message.inVault, source:message.source,
    notice:message.large, saved:doc, state:EditorState.create({doc,extensions:historyExtension}), scroll:[0,0]});
}
function setSettings(message) {
  const hadMap = settings.minimap, hadWrap = settings.wrap;
  for (const key of Object.keys(settings)) if (message[key] !== undefined) settings[key] = message[key];
  // CSSOM quoting prevents a family name from appending declarations.
  host.style.setProperty('--body-font', JSON.stringify(settings.font));
  host.style.setProperty('--body-size', `${settings.size}px`);
  host.classList.toggle('full-width', !settings.limitWidth || !settings.wrap);
  document.body.classList.toggle('minimap', settings.minimap);
  statusBar.classList.toggle('hover', settings.statusHover);
  updateStatus();
  if (view && hadMap !== settings.minimap) view.dispatch({effects:map.reconfigure(settings.minimap ? minimap : [])});
  if (view && hadWrap !== settings.wrap) view.dispatch({effects:wrapping.reconfigure(settings.wrap ? EditorView.lineWrapping : [])});
  view?.requestMeasure();
}
function execute(name) {
  if (!view || !active) return;
  if (name === 'source') {
    active.source = !active.source;
    active.notice = false;
    updateBanner();
    view.dispatch({effects:mode.reconfigure(oneMode(active))});
    view.focus();
    send({type:'mode',id:active.id,source:active.source});
  } else ({undo,redo,find:openSearchPanel,replace:replacePanel,bold,italic,link,closeSearch:closeSearchPanel})[name]?.(view);
}
function replace(tab, value) {
  const current = tab === active ? view.state : tab.state;
  const doc = text(value), ranges = current.selection.ranges.map(r => EditorSelection.range(Math.min(r.anchor,doc.length),Math.min(r.head,doc.length)));
  tab.saved = doc;
  tab.state = EditorState.create({doc,selection:EditorSelection.create(ranges,current.selection.mainIndex),extensions:historyExtension});
  if (tab === active) {
    tab.scroll = [view.scrollDOM.scrollLeft,view.scrollDOM.scrollTop];
    active = null;
    activate(tab);
  }
  reportDirty(tab);
}
function receive(message) {
  const tab = tabs.get(message.id);
  switch(message.type) {
    case 'open': createTab(message); break;
    case 'activate': if (tab) activate(tab); break;
    case 'close': if (tab === active) activate(null); tabs.delete(message.id); break;
    case 'settings': setSettings(message); break;
    case 'command': execute(message.name); break;
    case 'saved': if (tab) { tab.saved = text(message.text); reportDirty(tab, tab === active ? view.state.doc : tab.state.doc); } break;
    case 'replace': if (tab) replace(tab,message.text); break;
    case 'requestText': if (tab) send({type:'text',id:tab.id,token:message.token,text:(tab === active ? view.state : tab.state).doc.toString()}); break;
  }
}
window.Aluminum = {receive};
window.addEventListener('error', event => send({type:'error',text:String(event.message)}));
window.addEventListener('unhandledrejection', event => send({type:'error',text:String(event.reason)}));
send({type:'ready'});
