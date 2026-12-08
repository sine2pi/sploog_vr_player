cmake_minimum_required(VERSION 3.24)

project(htc_passthrough LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(GODOT_CPP_DIR
	"C:/Users/sin2pi/.copilot/session-state/297f6bda-a51e-42aa-aa5d-86e4ce3d5f2b/files/godot-cpp-latest"
	CACHE PATH "Godot C++ bindings directory"
)

add_library(htc_passthrough SHARED
	src/register_types.cpp
)

target_include_directories(htc_passthrough PRIVATE
	"${GODOT_CPP_DIR}/include"
	"${GODOT_CPP_DIR}/gen/include"
	"${GODOT_CPP_DIR}/gdextension"
)
target_link_libraries(htc_passthrough PRIVATE
	"${GODOT_CPP_DIR}/bin/libgodot-cpp.windows.template_release.x86_64.lib"
)
target_compile_definitions(htc_passthrough PRIVATE TYPED_METHOD_BIND)

if(MSVC)
	target_compile_options(htc_passthrough PRIVATE /MT /W4 /std:c++17 /Zc:__cplusplus)
	set_target_properties(htc_passthrough PROPERTIES
		MSVC_RUNTIME_LIBRARY "MultiThreaded"
	)
endif()

set_target_properties(htc_passthrough PROPERTIES
	OUTPUT_NAME "libhtc_passthrough.windows.template_release.x86_64"
	PREFIX ""
	SUFFIX ".dll"
)
