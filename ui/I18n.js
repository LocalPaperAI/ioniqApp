.pragma library
.import "lang_it.js" as It
.import "lang_fr.js" as Fr
.import "lang_de.js" as De
.import "lang_sv.js" as Sv
.import "lang_tr.js" as Tr
.import "lang_pl.js" as Pl
.import "lang_es.js" as Es
.import "lang_sk.js" as Sk
.import "lang_da.js" as Da
.import "lang_zh.js" as Zh

// To add a language: create ui/lang_<code>.js and backend/lang_<code>.txt, then
// add an .import above, an entry in `languages` and one in `catalogs`.
// `make check-i18n` reports missing, unused or malformed entries.

// Shown in Settings, in this order
var languages = [
    { code: "en", name: "English",  hint: "English" },
    { code: "it", name: "Italiano", hint: "Italian" },
    { code: "fr", name: "Français", hint: "French" },
    { code: "de", name: "Deutsch",  hint: "German" },
    { code: "sv", name: "Svenska",  hint: "Swedish" },
    { code: "tr", name: "Türkçe",   hint: "Turkish" },
    { code: "pl", name: "Polski",   hint: "Polish" },
    { code: "es", name: "Español",  hint: "Spanish" },
    { code: "sk", name: "Slovenčina", hint: "Slovak" },
    { code: "da", name: "Dansk",    hint: "Danish" },
    { code: "zh", name: "繁體中文", hint: "Traditional Chinese" }
];

// English has no catalog: the text passed to tr() is the English text
var catalogs = { it: It.strings, fr: Fr.strings, de: De.strings, sv: Sv.strings, tr: Tr.strings, pl: Pl.strings, es: Es.strings, sk: Sk.strings, da: Da.strings, zh: Zh.strings };

function isSupported(code) {
    for (var i = 0; i < languages.length; i++) {
        if (languages[i].code === code) return true;
    }
    return false;
}

function translate(lang, text, args) {
    var catalog = catalogs[lang];
    var out = (catalog && catalog[text]) || text.split("|")[0];
    return out.replace(/%([1-9])/g, function(match, n) {
        return n <= args.length ? args[n - 1] : match;
    });
}
