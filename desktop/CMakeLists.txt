cmake_minimum_required(VERSION 3.21)
project(VistazoDesktop VERSION 0.1 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

find_package(Qt6 6.4 REQUIRED COMPONENTS Core Gui Widgets Test)

add_library(vistazo-core STATIC
    src/Annotation.cpp src/Annotation.h
    src/Capture.cpp src/Capture.h
    src/HotKey.cpp src/HotKey.h
    src/Overlay.cpp src/Overlay.h
    src/Pin.cpp src/Pin.h
    src/Session.cpp src/Session.h
    src/Shell.cpp src/Shell.h)
target_include_directories(vistazo-core PUBLIC src)
target_link_libraries(vistazo-core PUBLIC Qt6::Widgets)

if(WIN32)
    target_link_libraries(vistazo-core PRIVATE user32)
elseif(UNIX AND NOT APPLE)
    find_package(Qt6 REQUIRED COMPONENTS DBus)
    target_sources(vistazo-core PRIVATE src/Portal.cpp src/Portal.h)
    target_link_libraries(vistazo-core PUBLIC Qt6::DBus)
    # Lets a window stay above the others on Wayland. GNOME does not offer it.
    find_package(LayerShellQt 6.6 QUIET)
    if(LayerShellQt_FOUND)
        target_link_libraries(vistazo-core PRIVATE LayerShellQt::Interface)
        target_compile_definitions(vistazo-core PRIVATE VISTAZO_LAYER_SHELL)
    endif()
    message(STATUS "LayerShellQt: ${LayerShellQt_FOUND}")
endif()

add_executable(vistazo-desktop WIN32 src/main.cpp)
target_link_libraries(vistazo-desktop PRIVATE vistazo-core)

enable_testing()
add_executable(vistazo-tests tests/tests.cpp)
target_link_libraries(vistazo-tests PRIVATE vistazo-core Qt6::Test)
if(WIN32)
    target_link_libraries(vistazo-tests PRIVATE user32)
endif()
add_test(NAME vistazo-tests COMMAND vistazo-tests)
