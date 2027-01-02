.pragma library
// Home owns the current brand, language and add-on list. The separate editor uses the
// same library instance, including after the Home page goes out of view.
var brand = "hyundai"
var modelName = ""
var lang = "en"
var addons = []

var controlTemplates = {
    da: "%1 Kontrol",
    de: "%1 Steuerung",
    es: "Control %1",
    fr: "Contrôle %1",
    it: "Controllo %1",
    pl: "Sterowanie %1",
    sk: "Ovládanie %1",
    sv: "%1 Kontroll",
    tr: "%1 Kontrol",
    zh: "%1 控制"
}

function controlLabel(prefix, code) {
    var tpl = controlTemplates[code] || "%1 Control"
    return tpl.replace("%1", prefix)
}

function tile(id, title, icon) {
    return {itemID: id, label: title, localIcon: icon, visible: true, visibleForEdit: true}
}

function tool(id, label, name, skin) {
    var base = "file:///rw_data/ioniqapp/ui/icon_ioniq_" + name
    if (skin === "_new2" && name === "control" && modelName === "elantra")
        skin = "_new2_elantra"
    var row = tile(id, label, base + skin + ".png")
    if (skin === "_kia_day") row.nightIcon = base + "_kia_night.png"
    return row
}

function rows(home, args) {
    if (home) {
        brand = home.ioniqHomeBrand || "hyundai"
        modelName = home.ioniqHomeModel || ""
        lang = home.ioniqHomeLang || "en"
        addons = home.ioniqAddons || []
    }
    var newTheme = args.indexOf("-gui:1") >= 0
    var skin = newTheme ? "_new2" : ""
    var prefix = newTheme ? "Hyundai" : "IONIQ"
    if (brand === "genesis" || args.indexOf("-gui:2") >= 0) {
        skin = "_genesis"
        prefix = "Genesis"
    } else if (brand === "kia_blue") {
        skin = "_kia_day"
        prefix = "Kia"
    } else if (brand === "kia") {
        skin = "_kia"
        prefix = "Kia"
    }
    var label = controlLabel(prefix, lang)

    var apps = [tool(99001, label, "control", skin), tool(99002, "Terminal", "terminal", skin)]
    // The loader numbers add-ons alphabetically. Save the folder so that
    // installing another add-on doesn't change the order in the editor.
    for (var j = 0; j < addons.length; j++) {
        var addon = addons[j]
        var dir = addon.page.split("/")
        var row = tile(99010 + j, addon.name, addon.icon)
        row.layoutKey = "addon:" + dir[dir.length - 2]
        apps.push(row)
    }
    return apps
}
