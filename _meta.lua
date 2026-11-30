local _ = require("gettext")
return {
    name = "bookorbitsync",
    fullname = _("Sync for BookOrbit"),
    version = "0.1.0", -- x-release-please-version
    description = _([[Sends your reading statistics and each book's status, rating and review to BookOrbit. Reading progress goes through KOReader's own Progress sync, which this plugin can set up for BookOrbit.]]),
}
