cmake_minimum_required(VERSION 3.24)
project(mcmetal LANGUAGES C CXX OBJCXX)
set(CMAKE_OBJCXX_STANDARD 17)
add_library(mcmetal SHARED src/host.mm)
set_target_properties(mcmetal PROPERTIES
  XCODE_ATTRIBUTE_INSTALL_PATH "@rpath"
  XCODE_ATTRIBUTE_DYLIB_INSTALL_NAME_BASE "@rpath"
  XCODE_ATTRIBUTE_SKIP_INSTALL NO)
target_include_directories(mcmetal PUBLIC include)
target_compile_options(mcmetal PRIVATE -fobjc-arc)
target_link_libraries(mcmetal PUBLIC
  "-framework Metal" "-framework MetalFX" "-framework QuartzCore"
  "-framework UIKit" "-framework Foundation" "-framework CoreVideo")
