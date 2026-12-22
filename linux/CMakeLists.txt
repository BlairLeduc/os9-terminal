find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk4)
pkg_check_modules(UDEV REQUIRED IMPORTED_TARGET libudev)

add_executable(os9-terminal app.c display.c tty.c)
target_compile_definitions(os9-terminal PRIVATE _DEFAULT_SOURCE)
target_link_libraries(os9-terminal PRIVATE os9terminal PkgConfig::GTK PkgConfig::UDEV m)

set(CMAKE_INSTALL_DOCDIR "share/doc/os9-terminal" CACHE PATH "Documentation directory")
include(GNUInstallDirs)
install(TARGETS os9-terminal RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES org.os9terminal.Terminal.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES ../assets/AppIcon.png
    DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/1024x1024/apps
    RENAME org.os9terminal.Terminal.png)
install(FILES help.txt ../LICENSE DESTINATION ${CMAKE_INSTALL_DOCDIR})

if(BUILD_TESTING)
    add_executable(os9-tty-tests tty_test.c tty.c)
    target_compile_definitions(os9-tty-tests PRIVATE _DEFAULT_SOURCE _XOPEN_SOURCE=700)
    target_link_libraries(os9-tty-tests PRIVATE PkgConfig::GTK PkgConfig::UDEV)
    add_test(NAME os9-tty COMMAND os9-tty-tests)
    set_tests_properties(os9-tty PROPERTIES TIMEOUT 10)
endif()
