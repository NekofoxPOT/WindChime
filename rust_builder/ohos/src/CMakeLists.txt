# HarmonyOS (ohos) plugin shell for the Rust core engine.
# Builds `librust_lib_windchime.so` via cargokit (target: aarch64-unknown-linux-ohos)
# and copies the produced shared library into this module's libs directory.
cmake_minimum_required(VERSION 3.14)

set(PROJECT_NAME "rust_lib_windchime")
project(${PROJECT_NAME} LANGUAGES CXX)

include("../../cargokit/cmake/cargokit.cmake")
apply_cargokit(${PROJECT_NAME} ../../../rust rust_lib_windchime "")
