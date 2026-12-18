# Translating the panel

The plugin's text lives in `i18n/<code>.json`, one file per Omarchy language
code (`locales.json` in Omarchy's `default/i18n/` lists them). The vault
service reads them through Omarchy's `Commons.Translations`, so the panel
follows Setup > Region > Language and switches live.

## The catalogs

Each key is the English text exactly as the code passes it to `t()`, and the
value is its translation:

```json
"Unlock Vault": "Разблокировать хранилище"
```

- A key the catalog lacks shows in English, so a partial catalog is fine.
  `pt-BR` falls back to `pt` first.
- `%1`, `%2`… are filled in by the code. Keep every one; move them where your
  grammar needs them.
- A value that is an object is a plural entry, keyed by CLDR category
  (`one`, `few`, `many`, `other`…). Give the categories your language uses;
  Omarchy's `shell/Commons/Plural.js` says which. `i18n/en.json` holds the
  English forms and nothing else.
- Keep product names, commands, paths and key names (Bitwarden, bw, SSH,
  TOTP, FIDO2, PIN, Esc, Ctrl+C) as they are.
- Use the terms and the formal or informal "you" of Omarchy's own catalog
  for your language (`default/i18n/<code>/shell.json`), so the plugin reads
  like the rest of the shell.
- Security wording is exact on purpose: translate every clause of a
  setting's description, and never soften or drop a caveat.

Apart from Russian, the catalogs began as machine drafts. Corrections from
native speakers are welcome as pull requests touching only `i18n/`.

## In the code

Views call `vault.t("English text")` inside a binding, so a language switch
re-renders them; the vault's own messages call `t(...)` when built. Write
whole sentences with placeholders, `t("Copied %1").arg(name)`, never pieces
glued together, and put vault data in the highest-numbered placeholder.
Counts use `tn("%1 items", n)` with the English forms added to
`i18n/en.json`. `tests/localization.test.js` checks that every translation
keeps its key's placeholders.

`node tests/i18n-check.js` finds every key in the code and lists, per
catalog, the keys it lacks, keys no code uses any more, lost placeholders and
plural categories that differ from Omarchy's. Give it language codes to check
only those, or `--keys` to print the full key set for a translator. It is not
part of the test suite, because a missing key falls back to English.
