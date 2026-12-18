import QtQuick

// Stand-in for the Omarchy shell's Translations: the vault service holds one
// for its views, and the e2e shell runs in English.
QtObject {
  property var directory: ""
  function t(key, fallback) { return fallback !== undefined ? fallback : key }
  function tn(key, count, fallback) { return fallback !== undefined ? fallback : key }
}
