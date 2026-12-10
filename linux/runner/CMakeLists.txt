cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Prepend libgcc_s.so.1 as the very first DT_NEEDED entry before
# libflutter_linux_gtk.so and plugins. Flutter's Linux engine exports a partial
# set of unversioned LLVM libunwind symbols (_Unwind_RaiseException, etc.)
# without _Unwind_GetCFA, causing a fatal struct _Unwind_Context ABI mismatch
# (SIGSEGV) when libmpv / libluajit-5.1 or libstdc++ unwinds stack frames.
target_link_options(${BINARY_NAME} BEFORE PRIVATE
  "-Wl,--no-as-needed,-lgcc_s,--as-needed"
)

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
