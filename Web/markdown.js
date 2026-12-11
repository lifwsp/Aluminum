import { Language, LanguageDescription, ParseContext, defineLanguageFacet, languageDataProp } from '@codemirror/language';
import { languages } from '@codemirror/language-data';
import { GFM, parseCode, parser } from '@lezer/markdown';
import { previewMarkdown } from './preview.js';

const data = defineLanguageFacet({ commentTokens: {block: {open: '<!--', close: '-->'}} });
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
