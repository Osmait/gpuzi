const color = (scope: string[], foreground: string) => ({ scope, settings: { foreground } });

/** The colors of the code, which are the ones of `global.css`. */
export const night = {
  name: 'before-the-light',
  type: 'dark' as const,
  colors: { 'editor.background': '#0d1330', 'editor.foreground': '#dfe5f7' },
  settings: [
    color(['keyword', 'storage', 'constant.language'], '#ff9d8c'),
    color(['string', 'constant.numeric', 'constant.character'], '#ffd9c2'),
    color(['comment', 'punctuation.definition.comment'], '#98a3c7'),
    color(['keyword.operator'], '#dfe5f7'),
  ],
};
