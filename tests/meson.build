# Built only for `meson test`
src = meson.project_source_root() / 'src'

plug_test = executable(
    'test-plug',
    'PlugTest.vala',
    'FakeCups.vala',
    plug_files,
    gettext_declaration,
    dependencies: [
        dependency('glib-2.0'),
        dependency('gio-2.0'),
        dependency('gio-unix-2.0'),
        dependency('gobject-2.0'),
        dependency('granite-7', version: '>=7.4.0'),
        dependency('marble-7'),
        dependency('marble-core-1'),  # for the types in Marble's vapi
        dependency('gtk4'),
        dependency('libadwaita-1', version: '>=1.4'),
        meson.get_compiler('vala').find_library('posix'),
        cups_dep,
        switchboard_dep
    ],
    build_by_default: false,
)
test('plug', plug_test, env: ['GSETTINGS_BACKEND=memory'])
