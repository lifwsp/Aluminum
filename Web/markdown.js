import { Language, LanguageDescription, ParseContext, languageDataProp } from '@codemirror/language';
import { languages } from '@codemirror/language-data';
import { markdownLanguage as upstreamMarkdown } from '@codemirror/lang-markdown';
import { GFM, parseCode, parser } from '@lezer/markdown';
import { previewMarkdown } from './preview.js';

// Share lang-markdown's language facet so its list commands (Enter/Backspace in editor.js) recognize this parser.
const data = upstreamMarkdown.data;
export const markdownLanguage = new Language(data, parser.configure([
  ...GFM, previewMarkdown,
  { props: [languageDataProp.add({Document: data})] },
  parseCode({codeParser: fencedParser}),
]), [], 'markdown');

export function fencedParser(info) {
  const name = info.trim().split(/\s/,1)[0];
  if (!name || name === 'markdown' || name === 'md') return null;
  const language = LanguageDescription.matchLanguageName(languages, name, true);
  if (!language || language.name === 'Markdown') return null;
  return language.support?.language.parser ?? ParseContext.getSkippingParser(language.load());
}
