std = "luajit"
self = false
-- Translatable strings stay whole, so translators see them in one piece.
max_line_length = false
-- Placeholders for values we don't use (_i). A bare `_` is gettext.
unused_secondaries = false
ignore = { "21[13]/_.*" }
globals = { "G_reader_settings" }
exclude_files = { "test/emulator/out/**", "test/out/**" }
