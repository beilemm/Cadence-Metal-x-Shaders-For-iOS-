cmake_minimum_required(VERSION 3.24)
project(mcmetal LANGUAGES C CXX OBJCXX)
set(CMAKE_OBJCXX_STANDARD 17)
add_library(mcmetal STATIC src/host.mm)
target_include_directories(mcmetal PUBLIC include)
target_compile_options(mcmetal PRIVATE -fobjc-arc)
target_link_libraries(mcmetal PUBLIC
  "-framework Metal" "-framework MetalFX" "-framework QuartzCore"
  "-framework UIKit" "-framework Foundation" "-framework CoreVideo")
